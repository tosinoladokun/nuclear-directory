# ARPA-E's nuclear fission and fusion projects: the companies, labs and
# universities ARPA-E (DOE's Advanced Research Projects Agency–Energy)
# selected, with each award's amount, program and status, from ARPA-E's
# own project index (the JSON its project search reads).
#
# Crawl asks the index once a day, through the shared Fetcher, for the
# projects in its Nuclear Fission and Nuclear Fusion research sub-areas, a
# page of PAGE_SIZE at a time, recording that day's fetch on an index
# source that's never extracted. Each project is stored as its own source,
# at its public project page, as one labelled line (project, organization,
# award, program, status, location, release date, the project's own start and
# end); only a new or changed line is written. A block stops the crawl.
#
# Extract proposes each organization and an "ARPA-E funds <organization>"
# link whose description states the award as ARPA-E does. A cancelled
# project proposes nothing, nor does one whose organization a person refused
# or took off. No model is asked; a person approves.
# New project pages are read at most NEW_PER_NIGHT a night (#541's cap).
class DataQuality::Plugins::ArpaEProjects < DataQuality::Plugin
  API_URL = "https://arpa-e.energy.gov/JSONAPI/custom/index/project"
  SITE = "https://arpa-e.energy.gov"
  INDEX_SOURCE_KIND = "arpa_e_index"
  FUNDER = "Advanced Research Projects Agency-Energy"
  # "Name (ACRONYM)": the name, with the acronym kept as an alias (DQ).
  ACRONYM = /\A(?<name>.+?)\s*\((?<acronym>[A-Z][A-Za-z0-9&.\-]{1,11})\)\z/
  # ARPA-E's research sub-area ids: Nuclear Fission, Nuclear Fusion.
  SUB_AREAS = { "74" => "nuclear fission", "81" => "nuclear fusion" }.freeze
  PAGE_SIZE = 50
  MAX_PAGES = 10
  # 10 a night (DQ, 10 Nov: real nuclear awardees; Tosin wants more companies).
  NEW_PER_NIGHT = 10
  FIELDS = [ "Project", "Organization", "Award", "Program", "Status", "Location", "Released", "Started", "Ended", "Area", "Funder", "Website" ].freeze

  # What an organization claim gives only for a company without it.
  FILLS = %w[hq_city hq_state website].freeze

  Project = Data.define(:facts) do
    def line = FIELDS.filter_map { |label| "#{label}: #{facts[label]}" if facts[label].present? }.join(" | ")
  end

  def initialize(fetcher: DataQuality::Fetcher.new, directory: DataQuality::DirectoryClient.new)
    @fetcher = fetcher
    @directory = directory
  end

  def crawl(_run)
    index = Source.find_or_create_by!(url: API_URL) do |row|
      row.source_kind = INDEX_SOURCE_KIND
      row.title = "ARPA-E project index (nuclear fission and fusion)"
    end
    stats = {}
    outcome = DataQuality::Snapshot.claim(index) do
      next :skipped_recent if index.fetched_at&.to_date == Date.current

      projects, failure = fetch_all
      # The projects and the day's fetch in one savepoint (claim commits its
      # lock even when the block raises): a failed store keeps nothing, so a
      # rerun fetches and stores them all.
      Source.transaction(requires_new: true) do
        unless failure
          stats["projects"] = projects.size
          stats["new"] = projects.count { |url, line| store(url, line) }
        end
        record(index, failure)
      end
    end
    { "index" => outcome.to_s }.merge(stats).merge(outcome == :blocked ? { "stopped" => "ARPA-E blocked us" } : {})
  end

  def extract(source, _run)
    facts = parse(source.content_text) or return []
    return [] if facts["Status"].to_s.casecmp?("cancelled")

    quote = source.content_text
    recipient = organization(facts["Organization"])
    return [] if refused?(recipient)

    link = { "from_organization" => { "name" => FUNDER }, "to_organization" => { "name" => recipient["name"] }, "relationship_type" => "funds" }
    # One link per recipient, worded the same from every project page, so
    # two projects for one lab agree; each project is its own award term.
    [
      { kind: "organization", quote:, payload: { "name" => FUNDER, "aliases" => [ "ARPA-E" ] } },
      { kind: "organization", quote:, payload: recipient.merge(location(facts["Location"], recipient)).merge(website(facts["Website"], recipient)) },
      { kind: "relationship", quote:, payload: link.merge("description" => "Research funding from ARPA-E (nuclear fission and fusion)") },
      # An award needs its amount and a start: the project's own, else the
      # day ARPA-E announced it; without them, no term is proposed.
      (if (amount = facts["Award"]&.delete("$,")) && (dates = award_dates(facts))
         { kind: "deal_term", quote:, payload: link.merge("link_type" => "Relationship", "term_type" => "award",
           "external_id" => source.url, "amount_usd" => amount, "program" => facts["Program"]).merge(dates).compact }
       end)
    ].compact
  end

  # The line, with what extract proposes from it: a new version reads every project again.
  EXTRACT_VERSION = "website-1"
  def rows_sha256(source) = (Digest::SHA256.hexdigest("#{EXTRACT_VERSION}\n#{source.content_text}") if source.content_text.present?)

  def new_sources_per_run = NEW_PER_NIGHT

  # One project per source: a change goes to a person.
  def max_dropped_share(_source) = 1.0

  # An award ARPA-E's index stops giving an amount or dates for isn't gone:
  # on 31 Dec 2026 it left both blank for every "Selected" project.
  def dropped_check_kinds = %w[organization relationship]

  # A line that changes is read whole again. What it says about the
  # organization, the link and the award mostly hasn't changed, so a claim
  # still open, or that a person said no to, isn't asked again.
  def earlier_claims(source)
    source.candidates.where(status: %w[new matched needs_review rejected]).where("candidates.review_origin IS DISTINCT FROM 'dropped'")
  end

  def waiting_claim(attrs, earlier_claims)
    earlier_claims.find do |claim|
      next false unless claim.kind == attrs[:kind].to_s && claim.status.in?(%w[new matched needs_review rejected])
      # Only a person's no, and closed as a copy isn't a no to what it says.
      next false if claim.status_rejected? && !claim.reviewed_by.to_s.start_with?("human:")
      next false if claim.status_rejected? && claim.notes.to_s.match?(DataQuality::Plugins::EiaOwners::DUPLICATE)

      # An organization's place and website are left out once it has them, so a claim that also gave them says it too.
      said = claim.payload.to_h
      said = said.except(*(FILLS - attrs[:payload].keys)) if claim.kind == "organization"
      # A refused award isn't a new one because ARPA-E's dates for it changed.
      ignored = claim.status_rejected? && claim.kind == "deal_term" ? %w[starts_on ends_on] : []
      said.except(*ignored) == attrs[:payload].to_h.except(*ignored)
    end
  end

  def quote_in_source?(source, quote) = source.content_text.to_s == quote.to_s

  def verification_context(source, _quote) = source.content_text

  def source_facts(_source)
    "This is one project from ARPA-E's project index, as ARPA-E publishes it: the project's title, the organization " \
      "ARPA-E selected for it, its award amount in US dollars, program, status, location, the date ARPA-E released it, and the dates the project " \
      "itself started and ended or will end. An award's start and end are the project's own dates; without a start, the release date is its start. ARPA-E is " \
      "part of the U.S. Department of Energy and funds the project."
  end

  private
    # The project's own start and end; ARPA-E's release date when it gives no
    # start. An end that isn't after the start is a blank (one said 1969).
    def award_dates(facts)
      started = date(facts["Started"])
      return ({ "starts_on" => started, "ends_on" => date(facts["Ended"])&.then { |ended| ended if ended > started } }) if started

      released = date(facts["Released"]) and { "starts_on" => released }
    end

    # "Jun 18 2026" => "2026-06-18"; nil when ARPA-E words it otherwise.
    def date(text)
      Date.strptime(text.to_s.squish, "%b %d %Y").iso8601
    rescue Date::Error
      nil
    end

    # ARPA-E's "City, ST" for the organization (gap fill, 29 Oct): its
    # headquarters as ARPA-E records the awardee; anything else, nothing.
    # Only for a company that has none and whose place no person cleared:
    # ARPA-E gives the place at the time of the award (Data Quality, 31 Dec).
    def location(text, recipient)
      city, state = text.to_s.split(",", 2).map(&:squish)
      return {} unless state.to_s.match?(/\A[A-Z]{2}\z/) && city.present?

      company = listed(recipient)
      company && place_settled?(company.id) ? {} : { "hq_city" => city, "hq_state" => state }
    end

    def place_settled?(id)
      stored = @directory.fact(type: "Organization", id:)&.values.to_h
      return true if stored.values_at("hq_city", "hq_state").any?(&:present?)

      @directory.verification_history(type: "Organization", id:).any? { |event| event.by.to_s.start_with?("human:") && event.changed_values.to_h.keys.intersect?(%w[hq_city hq_state]) }
    end

    # A company or lab a person said no to: its projects aren't asked about again (Data Quality, 1 Jan 2027: a change
    # to the stored lines had brought back awards to three Tosin had refused).
    def refused?(recipient)
      company = [ recipient["name"], *recipient["aliases"] ].lazy.filter_map { |name| @directory.organization(name:) }.first
      company.present? && company.closed? && company.verified_by.to_s.start_with?("human:")
    end

    # The company as match will find it: name, an alias (an acronym), else a unique brand match.
    def listed(recipient)
      name = recipient["name"]
      [ name, *recipient["aliases"] ].lazy.filter_map { |each| @directory.organization(name: each) }.first ||
        @directory.same_brand_organizations(name).then { |brand| brand.first if brand.one? }
    end

    # The website ARPA-E lists for the organization, only for a company that has none (gap fill, 2 Nov).
    def website(url, recipient)
      root = home_page(url) or return {}
      company = listed(recipient)
      company && @directory.organization_website(company.id) ? {} : { "website" => root }
    end

    # A listed address as its home page over https (DQ: never a department page or deep path).
    # Only an https link ARPA-E gives: an http one can't be confirmed to work
    # over https from the record alone (DQ, 3 Nov), so it's skipped.
    def home_page(url)
      uri = URI.parse(url.to_s.strip)
      "https://#{uri.host}" if uri.scheme == "https" && uri.host.present?
    rescue URI::InvalidURIError
      nil
    end

    def organization(name)
      match = ACRONYM.match(name) or return { "name" => name }
      { "name" => match[:name], "aliases" => [ match[:acronym] ] }
    end

    # The index fetch recorded as Snapshot records a page's: block streaks,
    # robots denials, and no HTTP status when nothing answered.
    def record(index, failure)
      attempt = { fetched_at: Time.current, http_status: failure ? failure.status : 200 }
      case failure&.kind
      when nil
        index.update!(attempt.merge(crawl_status: "ok", status_reason: nil, blocked_streak: 0))
        :ok
      when :blocked
        streak = index.blocked_streak + 1
        index.update!(attempt.merge(blocked_streak: streak, status_reason: failure.reason,
          crawl_status: streak >= DataQuality::Snapshot::BLOCKED_STREAK_LIMIT ? "needs_human" : "blocked"))
        :blocked
      when :disallowed
        index.update!(attempt.merge(crawl_status: "needs_human", status_reason: failure.reason))
        :disallowed
      else
        index.update!(attempt.merge(status_reason: failure.reason))
        :error
      end
    end

    # { project page url => stored line } for every fission and fusion
    # project, or [nil, failure response] when a request failed.
    def fetch_all
      projects = {}
      SUB_AREAS.each do |id, area|
        MAX_PAGES.times do |page|
          query = URI.encode_www_form("page[limit]" => PAGE_SIZE, "page[offset]" => page * PAGE_SIZE, "filter[field_reference_technology_sub]" => id)
          response = @fetcher.get("#{API_URL}?#{query}")
          return [ nil, response ] unless response.kind == :ok

          rows = Array(JSON.parse(response.body)["data"])
          rows.each do |row|
            url, line = project_line(row, area)
            projects[url] ||= line if url
          end
          break if rows.size < PAGE_SIZE
        end
      end
      [ projects, nil ]
    rescue JSON::ParserError
      [ nil, DataQuality::Fetcher::Response.new(url: API_URL, kind: :error, status: 200, body: nil, etag: nil, last_modified: nil,
        reason: "ARPA-E answered with something that isn't JSON", block_reference: nil, content_type: nil, truncated: false) ]
    end

    def project_line(row, area)
      fields = row.dig("attributes", "fields") || {}
      path = Array(fields["urls"]).find { |url| url.start_with?("/programs-and-initiatives/") } or return
      org = Array(fields["organization"]).first
      organization = org&.dig("attributes", "title").to_s.squish
      website = Array(org&.dig("fields", "website")).filter_map { |link| link["uri"] if link.is_a?(Hash) }.find { |uri| uri.to_s.match?(%r{\Ahttps?://[^\s/]+}) }
      return if organization.empty? || fields["title"].blank?

      award = fields["award"].to_s.delete(",")
      facts = { "Project" => fields["title"].to_s.squish, "Organization" => organization,
        "Award" => (award.match?(/\A\d+\z/) ? "$#{award.to_i.to_fs(:delimited)}" : nil),
        "Program" => Array(fields["related_programs"]).filter_map { |program| program.dig("fields", "title") }.first,
        "Status" => fields["status"], "Location" => fields["location"], "Released" => fields["release_date"],
        "Started" => fields["term_start"], "Ended" => fields["term_end"], "Area" => area,
        "Funder" => "#{FUNDER} (ARPA-E)", "Website" => website }
      [ "#{SITE}#{path}", Project.new(facts:).line ]
    end

    # Writes a project's line on its own source when new or changed; true when new.
    def store(url, line)
      source = Source.find_or_initialize_by(url:)
      fresh = source.new_record?
      read = { fetched_at: Time.current, crawl_status: "ok", status_reason: nil, http_status: 200 }
      # Unchanged: today's index still confirms it, so only the read is recorded.
      if !fresh && source.content_text == line
        # Read before this version of extract (29 Oct: awards without a start): extracted again.
        read = read.merge(extracted_sha256: nil) if source.extracted_sha256.present? && source.extracted_rows_sha256 != rows_sha256(source)
        source.update!(read)
        return false
      end

      source.update!(read.merge(source_kind:, title: "ARPA-E: #{parse(line)['Project'].truncate(200)}", content_text: line,
        content_sha256: Digest::SHA256.hexdigest(line)))
      fresh
    end

    def parse(text)
      facts = text.to_s.split(" | ").to_h { |part| part.split(": ", 2) }
      facts if facts["Project"].present? && facts["Organization"].present?
    end
end
