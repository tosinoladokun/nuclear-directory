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

  def show
    @items = DataQuality::Review.items(finding_ids)
    # The shortcut takes what Joy recommends and nothing holds back from a
    # bulk approval (a change to a record a person decided is approved one
    # at a time, as on Checks).
    @agreed = @items.select { |item| item.ai_recommendation == "recommend_publish" && item.status != "needs_review" && item.held.nil? }.map(&:candidate_id)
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
  def self.request!(company, queue: true)
    # No website and no SEC number: the crawl looks for the site first (#1084).
    if company.website.present? && !usable_website?(company.website)
      return "Its website needs to be a full https:// address before its pages can be read. Fix it with Edit first."
    end

    failed = company.enriched_at && CrawlRun.where(source_kind: SOURCE_KIND, stage: "extract").where(started_at: company.enriched_at..)
      .order(:started_at).first&.failed?
    # A person's click reads deep (#758); the nightly gap fill doesn't set this.
    company.update_columns(failed ? { enriched_at: nil, enrich_deep: true } : { enrich_requested_at: Time.current, enrich_deep: true })
    DataQuality::RunJob.perform_later(SOURCE_KIND) if queue
    nil
  end

  # The open findings this company's latest Enrich request made.
  def self.finding_ids(company)
    domain = company.domain.presence
    # Pages read for it (#534), and older pages on its domain read for no one in particular.
    pages = Source.where(source_kind: SOURCE_KIND, enrich_organization_id: company.id)
    pages = pages.or(Source.where(source_kind: SOURCE_KIND, enrich_organization_id: nil, domain: [ domain, "www.#{domain}" ])) if domain
    # Its SEC record too (part 3), when it has a CIK.
    pages = pages.or(Source.where(source_kind: SOURCE_KIND, url: format(DataQuality::Plugins::CompanyPages::EDGAR, company.sec_cik.to_i))) if company.sec_cik.present?
    # Only what this request found (since it was asked); older findings stay in Checks.
    # A trade-press lead (#127) waits for Data Quality, never here.
    # A "no longer listed" flag (review_origin dropped) is decided in Checks, with its reason.
    scope = Candidate.where(source: pages, status: %w[new matched needs_review]).where("candidates.payload->>'lead' IS DISTINCT FROM 'true'")
      .where("candidates.review_origin IS DISTINCT FROM 'dropped'")
    # Its website claim from the search for its site (#1084): the finder's page was made for this company, whatever name it uses.
    found_site = Candidate.where(source: Source.where(source_kind: "lead_finder", enrich_organization_id: company.id), kind: "organization",
      status: %w[new matched needs_review]).where("candidates.payload->>'website' IS NOT NULL")
    scope = scope.where(created_at: company.enrich_requested_at..) if company.enrich_requested_at
    found_site = found_site.where(created_at: company.enrich_requested_at..) if company.enrich_requested_at
    # Only findings about it: a shared page may still hold another company's.
    scope = scope.where(<<~SQL.squish, name: company.name)
      :name IN (candidates.payload->>'name', candidates.payload->'organization'->>'name',
        candidates.payload->'from_organization'->>'name', candidates.payload->'to_organization'->>'name')
    SQL
    (scope.ids + found_site.ids).uniq.sort
  end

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

  def decide
    id = params[:candidate_id].to_i
    raise ActiveRecord::RecordNotFound unless finding_ids.include?(id)

    result = if params[:decision] == "approve"
      DataQuality::Review.approve([ id ], by: actor, reason: "Approved in Enrich").first
    else
      DataQuality::Review.reject([ id ], by: actor, reason: "Rejected in Enrich").first
    end
    if result&.ok? then flash[:notice] = params[:decision] == "approve" ? "Approved." : "Rejected."
    else flash[:alert] = "Not done: #{Array(result&.errors).to_sentence.presence || 'it was decided already'}."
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
        # Review.approve's order: each claim's source then the claim, in claim
        # order; then the company.
        Candidate.where(id: ids).order(:id).pluck(:id, :source_id).each do |id, source_id|
          Source.lock.find(source_id)
          Candidate.lock.find(id)
        end
        Organization.lock.find(@company.id)
        # Only the company row, locked here, is read before the batch; any
        # other record (a role, a technology) is checked live under its own lock.
        own = Candidate.where(id: ids, subject_type: "Organization", subject_id: @company.id).ids
        company_decided = @company.reload.verified_by.to_s.start_with?("human:")
        decided = own.index_with { company_decided }
        fields = []
        check = lambda do |claim|
          held = DataQuality::Review.held_reason(claim, directory:, decided: decided[claim.id])
          next held if held

          mine = claim.kind == "organization" ? claim.payload.to_h.except("name").keys.map { |key| [ claim.subject_id, key ] } : []
          next "another finding for the same field was approved just now; decide this one on its own" if mine.intersect?(fields)

          nil
        end
        # One at a time, so a field counts as taken only once its finding is in.
        ids.flat_map do |id|
          pending = []
          held = lambda do |claim|
            why = check.call(claim)
            pending.concat(claim.kind == "organization" ? claim.payload.to_h.except("name").keys.map { |key| [ claim.subject_id, key ] } : []) unless why
            why
          end
          DataQuality::Review.approve([ id ], by: actor, reason: "Approved in Enrich: Joy agrees", only_recommended: true, safe_check: held).tap do |result|
            fields.concat(pending) if result.sole.ok?
          end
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
    # A whole https address a page can be saved under (no spaces, a host).
    def load_company
      raise ActiveRecord::RecordNotFound unless params[:type] == "Organization"

      @company = Organization.where(verification_status: %w[verified pending]).find(params[:id])
    end

    # What its own pages stated, still waiting: the claims on its pages since it was asked.
    def finding_ids = @finding_ids ||= self.class.finding_ids(@company)
end
