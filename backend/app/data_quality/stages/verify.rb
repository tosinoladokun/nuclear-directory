# Checks each candidate and RECOMMENDS: it never publishes. A human approves
# in the admin (DataQuality::Review.approve). Shared by all plug-ins.
#
# For each new or matched candidate, in order:
# 1. Its record, or a unit's site, was rejected or unpublished by a human
#    after match attached it: review, naming that decision.
# 2. It disagrees with a value a human verified on its record: review,
#    showing both values ("human-verified state is NJ; this source says DE").
#    Unless every value it would change was last written from this kind of
#    source, approved unedited (Differences.written_by_person): then the
#    source is updating its own value, and the verifier checks it.
# 3. Its quote isn't in the source's stored content (plug-in's
#    quote_in_source?): review, without asking any model.
# 4. Its plug-in holds it for a person (hold_for_review), with the reason.
# 5. The verifier decides. The default is the verifier agent, a second model
#    that re-reads the source (Verifiers::Agent). A verifier answers in batches
#    (#verdicts) or one candidate at a time (#call).
#    - publish → ai_recommendation "recommend_publish"; the candidate stays
#      new/matched and nothing is written to the directory
#    - review → needs_review, with the reason
#    - reject → rejected (only test verifiers reject; the agent never does)
# A company's description is also checked for the nuclear work it states
# (DataQuality::NuclearWork), whatever its status while it's open.
#
# The recommendation (ai_*, verify_run) is stored on the candidate, so the
# admin can list it by run and by reason. A candidate already recommended
# isn't sent to the model again; later runs only repeat the code checks
# (1-4), in case a human decided on its record meanwhile.
class DataQuality::Stages::Verify < DataQuality::Stage
  def initialize(verifier: DataQuality::Verifiers::Agent.new, **)
    super(**)
    @verifier = verifier
  end

  private
    def perform(run)
      stats = { "candidates" => 0, "recommended" => 0, "needs_review" => 0, "rejected" => 0,
        "quote_missing" => 0, "held" => 0, "human_decision" => 0, "conflicts" => 0, "already_recommended" => 0, "decided_meanwhile" => 0 }
      pending = candidates.where(status: %w[new matched]).includes(:source).order(:id).to_a
      # Enrichment still waiting for its NRC unit: nothing to verify yet.
      pending.reject! { |candidate| candidate.status_new? && directory.enrichment?(candidate) }
      # A proposal whose page is still being stored (#934): verified after its job.
      awaiting = DataQuality::ProposalPages.awaiting(pending)
      pending -= awaiting
      stats["candidates"] = pending.size
      stats["awaiting_page"] = awaiting.size if awaiting.any?

      # Code checks first; only what passes goes to the model.
      held = pending.to_h { |candidate| [ candidate.id, hold_reason(candidate) ] }.compact
      checkable = pending.reject { |candidate| held.key?(candidate.id) || recommended?(candidate) }

      # Every model call happens here, before anything is written, so a
      # failed call leaves every candidate as it was.
      verdicts = verdicts_for(checkable, run)
      nuclear_work = nuclear_work_for(run, stats)

      pending.each do |candidate|
        # A human may approve or reject in the admin while the model is
        # asked; lock and re-check so their decision is never overwritten.
        candidate.with_lock do
          next stats["decided_meanwhile"] += 1 unless candidate.status_new? || candidate.status_matched?

          apply(candidate, held[candidate.id], verdicts[candidate.id], run, stats)
        end
      end

      keep_nuclear_work(nuclear_work, stats)
      stats
    end

    # { claim => what to keep on it } for the open descriptions not yet checked under this rule.
    # A failed question (or a spent budget) never costs the run its verdicts, already paid for: those descriptions
    # stay held and are asked about next run (Infra).
    def nuclear_work_for(run, stats)
      open = candidates.where(status: DataQuality::Recommendations::OPEN, kind: "organization")
        .where("coalesce(candidates.payload->>'description', '') <> ''").order(:id).reject { |claim| DataQuality::NuclearWork.answered?(claim) }
      return {} if open.empty?

      worded, wordless = open.partition do |claim|
        names = [ claim.payload["name"], *(directory.organization_names(claim.subject_id) if claim.subject_type == "Organization" && claim.subject_id) ]
        DataQuality::NuclearWork.words?(claim.payload["description"], names)
      end
      answers = ask_nuclear_work(worded, run, stats)
      kept = wordless.to_h { |claim| [ claim, DataQuality::NuclearWork.result(claim, words: false) ] }
      worded.each do |claim|
        says, reason = answers[claim.id]
        kept[claim] = DataQuality::NuclearWork.result(claim, words: true, says:, reason:) unless says.nil?
      end
      kept
    end

    def ask_nuclear_work(claims, run, stats)
      return {} unless claims.any? && @verifier.respond_to?(:nuclear_work)

      @verifier.nuclear_work(claims, run:)
    rescue StandardError => error
      Rails.logger.error("[verify] descriptions not checked: #{error.class}: #{error.message.truncate(300)}")
      stats["descriptions_failed"] = claims.size
      {}
    end

    # Without a new updated_at: nothing about the claim itself changed. One whose description was edited while the model
    # was asked keeps an answer about the old text, which doesn't count (NuclearWork.answered?).
    def keep_nuclear_work(kept, stats)
      return if kept.empty?

      kept.each { |claim, check| Candidate.where(id: claim.id).update_all(nuclear_work: check) }
      stats["descriptions_checked"] = kept.size
      stats["descriptions_not_nuclear"] = kept.count { |_, check| !check["says"] }
    end

    def apply(candidate, hold, verdict, run, stats)
      # Asked again now the model has answered: a human may have closed or
      # verified the record (or closed a unit's site) meanwhile.
      hold ||= hold_reason(candidate)
      if hold
        stat, reason = hold
        stats[stat] += 1
        return send_to_review(candidate, reason, run, stats, model: nil)
      end
      return stats["already_recommended"] += 1 if recommended?(candidate)
      # Recommended when the run began, but its source changed during the run,
      # so no model was asked: the next run asks.
      return stats["source_changed"] = stats.fetch("source_changed", 0) + 1 unless verdict

      # A verdict a code check produced (e.g. nothing stored) names no model.
      model = verdict.by_code ? nil : run.model
      case verdict.outcome
      when :publish then recommend(candidate, verdict, run, stats, model:)
      when :review then send_to_review(candidate, verdict.reason, run, stats, confidence: verdict.confidence, model:)
      when :reject
        # Rejected only while the fact is still open, under its lock.
        closed = directory.unless_closed(candidate) do
          candidate.update!(status: "rejected", notes: verdict.reason)
          stats["rejected"] += 1
          retire_proposal(candidate, run)
        end
        apply(candidate, closed_hold(closed), verdict, run, stats) if closed
      end
    end

    # [stats key, reason] when a candidate must go to review before any model
    # is asked, or nil.
    def hold_reason(candidate)
      record = directory.attached_record(candidate)
      closed = closed_hold(record)
      return closed if closed

      differences = DataQuality::Differences.worth_review(DataQuality::Differences.with_human_verified(candidate, record, directory:), candidate)
      differences = DataQuality::Differences.written_by_person(differences, candidate, record, directory:)
      return [ "conflicts", DataQuality::Differences.describe(differences) ] if differences.any?

      unless quote_found?(candidate)
        return [ "quote_missing", "The cited quote isn't in the source as stored, so it can't be checked: " \
          "#{candidate.quote.to_s.truncate(120).inspect}" ]
      end

      reason = plugin.hold_for_review(candidate)
      return [ "held", reason ] if reason

      nil
    end

    # ["human_decision", reason] when a human rejected or unpublished the
    # record match attached, or a unit's site, or nil.
    def closed_hold(record)
      if record&.closed?
        return [ "human_decision", "#{record.name.upcase_first} was #{record.decision} after this was matched to it. " \
          "The same thing again, or a new record?" ]
      end
      # A unit under a site a human closed: approving would publish it there.
      if record&.parent_id && (site = directory.facility(id: record.parent_id))&.closed?
        [ "human_decision", "Its site #{site.name} was #{site.decision}. Publish a unit under it anyway, or a new record?" ]
      end
    end

    def verdicts_for(candidates, run)
      return {} if candidates.empty?
      return @verifier.verdicts(candidates, run:, plugin:) if @verifier.respond_to?(:verdicts)

      candidates.to_h { |candidate| [ candidate.id, @verifier.call(candidate) ] }
    end

    # With no stored content there's nothing to check the quote against
    # (e.g. hand-made candidates); the verifier still decides.
    def quote_found?(candidate)
      candidate.source.content_text.blank? || plugin.quote_in_source?(candidate.source, candidate.quote)
    end

    def recommend(candidate, verdict, run, stats, model: run.model)
      candidate.update!(ai_fields("recommend_publish", verdict.reason, verdict.confidence, run, model:)
        .merge(ai_source_sha256: candidate.source.content_sha256))
      stats["recommended"] += 1
    end

    # A rejected candidate whose record match created (a proposal) retires
    # that record, unless another live candidate is attached to it too.
    def retire_proposal(candidate, run)
      return unless candidate.subject_id

      attached = Candidate.where(subject_type: candidate.subject_type, subject_id: candidate.subject_id)
      return unless attached.where(proposed_subject: true).exists?
      return if attached.where.not(id: candidate.id).where(status: %w[new matched merged needs_review]).exists?

      directory.retire(candidate, crawl_run: run)
    end

    # Recommended against the source as stored now; a changed source is asked again.
    def recommended?(candidate)
      candidate.ai_recommendation == "recommend_publish" && candidate.ai_source_sha256 == candidate.source.content_sha256
    end

    # model: nil for a code check, which asked no model.
    def send_to_review(candidate, reason, run, stats, confidence: nil, model: run.model)
      # A person's Same as… (#391) stays in the note, as Match keeps it.
      settled = candidate.notes.to_s[DataQuality::Stages::Match::SETTLED]&.strip
      notes = settled && !reason.to_s.include?(settled) ? "#{reason}. #{settled}" : reason
      candidate.update!(ai_fields("needs_review", reason, confidence, run, model:).merge(status: "needs_review", notes:))
      stats["needs_review"] += 1
    end

    def ai_fields(recommendation, reason, confidence, run, model: run.model)
      { ai_recommendation: recommendation, ai_reason: reason, ai_confidence: confidence,
        ai_model: model, ai_checked_at: Time.current, verify_run: run,
        ai_source_sha256: nil }
    end
end
