# Enrich (#479): the admin asks for one company's own pages to be read
# against the fixed field list (DataQuality::Plugins::CompanyPages), then
# decides what they found here, where they clicked (Tosin, 21 Oct): Approve
# or Reject each, or "Approve all Joy agrees with" for this company's
# findings. Same approval path and checks as Checks; the same items show in
# Today and Checks too.
class Admin::RecordEnrichController < Admin::BaseController
  SOURCE_KIND = "company_pages".freeze

  before_action :load_company

  REFRESH_FOR = 1.hour
  GONE = "it was decided already, or its page was read again, since you opened this list. Check the list and try again".freeze
  QUESTIONED = "Joy or Data Quality questions one of its pages now, so decide it on its own".freeze

  def show
    # { finding => why } for those Data Quality said no to, as Today reads it: also when the claim changed since.
    @said_no = Candidate.where(id: finding_ids, dq_recommendation: "reject").pluck(:id, :dq_reason).to_h
    @facts = EnrichFindings.facts(DataQuality::Review.items(finding_ids), @company, said_no: @said_no)
    # The shortcut takes what Joy recommends and nothing holds back from a
    # bulk approval (a change to a record a person decided is approved one
    # at a time, as on Checks). Every page's copy of the fact has to pass, and none may have Data Quality's no.
    @agreed = @facts.select { |fact| fact.items.all? { |item| EnrichFindings.joy_accepts?(item) && item.held.nil? && !@said_no.key?(item.candidate_id) } }
    @runs = CrawlRun.where(source_kind: SOURCE_KIND).order(started_at: :desc).limit(4)
    # Reading what its pages say, after they were fetched: still going, or
    # stopped. The first extraction after its read (runs go one at a time),
    # so a later company's read never stands in for this one's.
    @extract = CrawlRun.where(source_kind: SOURCE_KIND, stage: "extract").where(started_at: @company.enriched_at..).order(:started_at).first if @company.enriched_at
    @progress = self.class.progress(@company)
    @step = (@progress if %i[reading pulling checking].include?(@progress))
    # A request held for over an hour (a daily limit) stops refreshing the page by itself.
    @refreshing = @step && @company.enrich_requested_at > REFRESH_FOR.ago
    # Its home page, when the last read couldn't use it (blocked, an error): said, with Read again.
    @home = Source.find_by(url: @company.website.to_s.strip) if @company.website.present?
    # Its SEC record (part 3), read too when it has a CIK: its own status.
    @sec = Source.find_by(url: format(DataQuality::Plugins::CompanyPages::EDGAR, @company.sec_cik.to_i)) if @company.sec_cik.present?
  end

  def create
    if (refusal = self.class.request!(@company))
      flash[:alert] = refusal
    else
      flash[:notice] = if @company.website.blank? && @company.sec_cik.blank?
        "Looking for its website. It comes back here to approve, with what its pages state, usually within a few minutes."
      else
        "Reading its pages. What they state comes back here to decide, usually within a few minutes."
      end
    end
    redirect_after admin_record_enrich_path(type: "Organization", id: @company.id)
  end

  # Asks for a company's pages to be read (also from Leads, #484): nil once
  # queued, or why it can't be. A retry after a read whose extraction failed
  # resumes that request, so findings already made from its pages stay.
  def self.request!(company, queue: true, by: "owner")
    # No website and no SEC number: the crawl looks for the site first (#1084).
    if company.website.present? && !usable_website?(company.website)
      return "Its website needs to be a full https:// address before its pages can be read. Fix it with Edit first."
    end

    # A different asker (his retry of Data Quality's request, say) starts a request of its own, with a fresh time,
    # so findings made earlier keep showing where they were meant to (Today, for the other asker).
    failed = company.enriched_at && company.enrich_requested_by == by && CrawlRun.where(source_kind: SOURCE_KIND, stage: "extract").where(started_at: company.enriched_at..)
      .order(:started_at).first&.failed?
    # A person's click reads deep (#758); the nightly gap fill doesn't set this.
    # Who asked decides where its findings show: the owner's own click, only here; Data Quality's batch, in Today too.
    company.update_columns((failed ? { enriched_at: nil, enrich_deep: true } : { enrich_requested_at: Time.current, enrich_deep: true }).merge(enrich_requested_by: by))
    DataQuality::RunJob.perform_later(SOURCE_KIND) if queue
    nil
  end

  # The open findings this company's latest Enrich request made (the same rule keeps them off Today for his own clicks).
  def self.finding_ids(company) = EnrichFindings.ids(company)

  # Where the latest Enrich request is (#758), for the company's admin page: nil when never asked; else
  # :queued, :looking (its pages are being read), :stopped (the read failed) or :done with its findings.
  def self.status(company)
    return if company.enrich_requested_at.nil?

    # The latest crawl since the request failed: nothing more is coming for it until it's asked again.
    crawl_failed = CrawlRun.where(source_kind: SOURCE_KIND, stage: "crawl").where(started_at: company.enrich_requested_at..).order(:started_at).last&.failed?
    return (crawl_failed ? :stopped : :queued) if company.enriched_at.nil? || company.enriched_at < company.enrich_requested_at

    extract = CrawlRun.where(source_kind: SOURCE_KIND, stage: "extract").where(started_at: company.enriched_at..).order(:started_at).first
    return (crawl_failed ? :stopped : :looking) if extract.nil?
    return :looking if extract.running?
    return :stopped if extract.failed?

    :done
  end

  # Where the request is, for the Enrich page's progress (#1082): :reading (queued, its pages being fetched),
  # :pulling (what they state is being worked out), :checking (each finding is checked), :stopped (a stage
  # failed), :done (every stage ended well), or nil when never asked.
  def self.progress(company)
    case status(company)
    when :queued then :reading
    when :looking then :pulling
    when :stopped then :stopped
    when :done
      extract = CrawlRun.where(source_kind: SOURCE_KIND, stage: "extract").where(started_at: company.enriched_at..).order(:started_at).first
      later = CrawlRun.where(source_kind: SOURCE_KIND, started_at: extract.started_at..)
      if later.where(stage: %w[match verify], status: "failed").exists? then :stopped
      elsif later.where(stage: "verify", status: "succeeded").exists? then :done
      else :checking
      end
    end
  end

  # The step still running, or nil (never asked, finished or stopped): the page refreshes only while there is one.
  def self.step(company) = progress(company).then { |step| %i[reading pulling checking].include?(step) ? step : nil }

  # The address's form only: its page may be a saved source already.
  def self.usable_website?(url) = Organization.readable_website?(url)

  # One yes or no on a fact, with its copies from the other pages the card listed, all of it or none. The first is the
  # one the card led with, which he read: a yes publishes that one, or nothing.
  def decide
    lead = params[:candidate_id].to_i
    ids = [ lead, *Array(params[:ids]).map(&:to_i) ].uniq & finding_ids
    # An open claim that isn't this company's finding is never decided here.
    raise ActiveRecord::RecordNotFound if ids.first != lead && Candidate.find_by(id: lead)&.then { |claim| open?(claim) }
    # Only copies of one fact, whatever the form says.
    raise ActiveRecord::RecordNotFound if Candidate.where(id: ids).map { |claim| EnrichFindings.same_fact(claim) }.uniq.many?

    errors = []
    begin
      ActiveRecord::Base.transaction(requires_new: true) do
        claims = lock_findings(ids)
        led = claims[lead]
        # Decided, or read again from a changed page, since the card was shown.
        next errors = [ GONE ] unless led && open?(led)

        copies = claims.values.select { |claim| claim != led && open?(claim) && EnrichFindings.same_fact(claim) == EnrichFindings.same_fact(led) }
        if params[:decision] == "reject"
          errors = DataQuality::Review.reject([ lead, *copies.map(&:id) ], by: actor, reason: "Rejected in Enrich").flat_map(&:errors)
        else
          errors = DataQuality::Review.approve([ lead ], by: actor, reason: "Approved in Enrich").sole.errors
          settle(led, copies) { |ids| DataQuality::Review.approve(ids, by: actor, reason: "Approved in Enrich") } if errors.empty?
        end
        # Review's own rollback is lost inside this transaction, so any refusal takes back the whole of it here.
        raise ActiveRecord::Rollback if errors.any?
      end
    rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout
      errors = [ DataQuality::Review::BUSY ]
    end
    if errors.empty? then flash[:notice] = params[:decision] == "approve" ? "Approved." : "Rejected."
    else flash[:alert] = "Not done: #{errors.uniq.to_sentence}."
    end
    redirect_after admin_record_enrich_path(type: "Organization", id: @company.id)
  end

  # Exactly the findings the page offered (their fingerprint), each checked
  # again as it's approved; only those Joy recommends.
  def agreed
    ids = Array(params[:ids]).map(&:to_i).sort
    if params[:shown] != Admin::CandidatesController.fingerprint(ids) || !(ids - finding_ids).empty?
      flash[:alert] = "The list changed since you opened it, so nothing was approved. Check it and try again."
      return redirect_after(admin_record_enrich_path(type: "Organization", id: @company.id))
    end

    # One batch under the company's lock: whether a person had decided each
    # record is read before any of these writes (the first approval mustn't
    # hold back the rest), and two findings for one field never both land.
    directory = DataQuality::DirectoryClient.new
    results = begin
      ActiveRecord::Base.transaction do
        claims = lock_findings(ids)
        # Only the company row, locked here, is read before the batch; any
        # other record (a role, a technology) is checked live under its own lock.
        own = Candidate.where(id: ids, subject_type: "Organization", subject_id: @company.id).ids
        company_decided = @company.reload.verified_by.to_s.start_with?("human:")
        decided = own.index_with { company_decided }
        fields = []
        own_fields = []
        check = lambda do |claim|
          held = DataQuality::Review.held_reason(claim, directory:, decided: decided[claim.id])
          next held if held

          mine = claim.kind == "organization" ? claim.payload.to_h.except("name").keys.map { |key| [ claim.subject_id, key ] } : []
          # Another page's copy of the same fact isn't a second finding: it only adds its page.
          next "another finding for the same field was approved just now; decide this one on its own" if mine.intersect?(fields - own_fields)

          nil
        end
        # One at a time, so a field counts as taken only once its finding is in; a fact's copies together.
        approve_one = lambda do |id|
          pending = []
          held = lambda do |claim|
            why = check.call(claim)
            pending.concat(claim.kind == "organization" ? claim.payload.to_h.except("name").keys.map { |key| [ claim.subject_id, key ] } : []) unless why
            why
          end
          DataQuality::Review.approve([ id ], by: actor, reason: "Approved in Enrich: Joy agrees", only_recommended: true, safe_check: held).sole.tap do |result|
            [ fields, own_fields ].each { |taken| taken.concat(pending) } if result.ok?
          end
        end
        # As they are now, under the locks: a fact with any copy decided since, or questioned by Joy or Data Quality
        # (one that came after the page was shown included), waits for a decision of its own.
        now = Candidate.where(id: finding_ids).order(:id).group_by { |claim| EnrichFindings.same_fact(claim) }
        gone = ids - claims.keys
        gone.map { |id| DataQuality::Review::Result.new(candidate_id: id, ref: nil, errors: [ GONE ]) } +
          claims.values.group_by { |claim| EnrichFindings.same_fact(claim) }.map do |fact, copies|
            stop = if !copies.all? { |claim| open?(claim) } then GONE
            elsif !(copies | now.fetch(fact, [])).all? { |claim| EnrichFindings.passes?(claim) } then QUESTIONED
            end
            next DataQuality::Review::Result.new(candidate_id: copies.first.id, ref: nil, errors: [ stop ]) if stop

            own_fields.clear
            first, *rest = copies
            approve_one.call(first.id).tap { |result| settle(first, rest) { |ids| ids.each { |id| approve_one.call(id) } } if result.ok? }
          end
      end
    rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout
      # Rolled back whole: each stays waiting, saying why.
      ids.map { |id| DataQuality::Review::Result.new(candidate_id: id, ref: nil, errors: [ DataQuality::Review::BUSY ]) }
    end
    done, stopped = results.partition(&:ok?)
    flash[:notice] = "Approved #{helpers.pluralize(done.size, 'finding')}." if done.any?
    flash[:alert] = stopped.map { |r| "##{r.candidate_id}: #{Array(r.errors).to_sentence}" }.join("; ") if stopped.any?
    redirect_after admin_record_enrich_path(type: "Organization", id: @company.id)
  end

  private
    # The findings, locked as Review.approve locks them (each claim's source then the claim, in claim order), then the
    # company, so nothing about it changes between a fact's copies. { id => claim }, without any deleted since.
    def lock_findings(ids)
      claims = Candidate.where(id: ids).order(:id).pluck(:id, :source_id).filter_map do |id, source_id|
        Source.lock.find(source_id)
        Candidate.lock.find_by(id:)
      end
      Organization.lock.find(@company.id)
      claims.index_by(&:id)
    end

    def open?(claim) = claim.status.in?(%w[new matched needs_review])

    # The other copies of a fact just approved: those Joy accepts and Data Quality hasn't said no to add their pages
    # (the block approves them); the rest are closed without being published, so one yes settles them all.
    def settle(approved, copies)
      yield copies.select { |claim| EnrichFindings.passes?(claim) }.map(&:id)
      DataQuality::Review.settle_copies(copies.map(&:id), approved_id: approved.id, by: actor)
    end

    # A whole https address a page can be saved under (no spaces, a host).
    def load_company
      raise ActiveRecord::RecordNotFound unless params[:type] == "Organization"

      @company = Organization.where(verification_status: %w[verified pending]).find(params[:id])
    end

    # What its own pages stated, still waiting: the claims on its pages since it was asked.
    def finding_ids = @finding_ids ||= self.class.finding_ids(@company)
end
