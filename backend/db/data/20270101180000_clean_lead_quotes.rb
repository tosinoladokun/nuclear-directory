# Crawl, 1 Jan 2027: two open claims for new companies quote a page's styling code with its words, so the quote isn't on
# the page as a reader sees it, and can't support the record. The supplier check in this release leaves code out. Each
# claim gets a clean sentence from the same stored page, and goes back to the checker. Data Quality chose the Burns &
# McDonnell one (it is also claim 14423's); Gutor's was already inside its quote.
#
# Merging this PR is Tosin's approval of the quotes only: both companies still wait for a yes or no. A claim changes
# only while it is open, on this company and page, with this quote, and the page has the new one. Anything else is
# left as it is and named, so a rerun changes nothing. The old quote also comes off the pending company (Database).
class CleanLeadQuotes < DeployData::Migration
  BY = "human:tosin"
  CLAIMS = [
    { id: 13868, company: 470, source: 4362,
      was: "News Missouri Governor Appoints Burns & McDonnell Leader Scott Strawn to Advanced Nuclear Energ… .buttonArrowTertiarySvg { stroke-width: 0px; } .buttonArrowTertiarySvg-2 { fill: none; stroke-linecap: round; stroke-linejoin: round; stroke-width: 1.5px; }",
      quote: "Why Burns & McDonnell? Our team has a history of successful upgrades to operating nuclear facilities, whether the goal is improving plant performance and reliability, replacing obsolete parts or systems, or supporting regulatory compliance." },
    { id: 8251, company: 388, source: 3147,
      was: "Markets .uuid-41f0ca99-37a0-41ac-adda-f01813618e60{stroke-width:0px;} Markets Gutor powers critical infrastructure across the globe - from offshore platforms and renewable energy sites to nuclear plants, data centres, and transport networks.",
      quote: "Gutor powers critical infrastructure across the globe - from offshore platforms and renewable energy sites to nuclear plants, data centres, and transport networks." }
  ].freeze
  # The checker read the old quote.
  UNCHECKED = { ai_recommendation: nil, ai_reason: nil, ai_confidence: nil, ai_model: nil, ai_checked_at: nil, ai_source_sha256: nil }.freeze

  # Why the checker sent a claim to a person, when its quote was the only reason (Stages::Verify).
  UNQUOTED = "The cited quote isn't in the source"
  NOTE = "Its quote had the page's code in it, so it was replaced with a clean sentence from the same page"

  def up
    # Each source before its claims, in id order: the order a decision locks them in.
    sources = Source.where(id: CLAIMS.pluck(:source)).order(:id).lock.index_by(&:id)
    claims = Candidate.where(id: CLAIMS.pluck(:id)).order(:id).lock.index_by(&:id)
    cleaned = CLAIMS.count { |row| clean(claims[row[:id]], sources[row[:source]], **row) }
    say "Cleaned #{cleaned} of #{CLAIMS.size} quotes"
  end

  private
    def clean(claim, page, id:, company:, source:, was:, quote:)
      record = Organization.lock.find_by(id: company)
      skip = if claim.nil? then "no claim has this id"
      elsif claim.quote == quote then "already has the clean quote"
      elsif !claim.status.in?(%w[matched needs_review]) then "it is #{claim.status}, no longer waiting"
      elsif [ claim.subject_type, claim.subject_id, claim.source_id ] != [ "Organization", company, source ] then "it isn't on this company and page any more"
      elsif claim.quote != was then "its quote has changed"
      elsif claim.status_needs_review? && !claim.notes.to_s.start_with?(UNQUOTED) then "it waits for another reason: #{claim.notes.to_s.truncate(120)}"
      elsif !record&.pending? then "company #{company} is #{record&.verification_status || 'gone'}, no longer pending"
      elsif !DataQuality::Plugins::LeadFinder.new.quote_in_source?(page, quote) then "its stored page doesn't have the clean quote"
      end
      if skip
        say "Skipped claim #{id}: #{skip}"
        return false
      end

      taken = take_off(record, page, was)
      # What a person already settled about this claim stays in its note.
      settled = claim.notes.to_s[DataQuality::Stages::Match::SETTLED]&.strip
      claim.update!(quote:, status: "matched", notes: [ NOTE, settled ].compact.join(". "), **UNCHECKED)
      say "Claim #{id} (#{record.name}, company #{company}): its quote is now #{quote.truncate(80).inspect}; took #{taken} old quote(s) off the company"
      true
    end

    # Matching had already saved the old quote on the pending company. Approving the claim adds the clean one.
    def take_off(record, page, was)
      Evidence.where(subject: record, source: page, quote: was).order(:id).each do |row|
        result = Directory::FactWriter.remove_evidence(type: "Organization", id: record.id, evidence_id: row.id, source_id: page.id, quote: was,
          by: BY, reason: "The quote had the page's code in it (#{reason})")
        raise "taking the old quote off company #{record.id} failed: #{result.errors.to_sentence}" unless result.ok?
      end.size
    end
end
