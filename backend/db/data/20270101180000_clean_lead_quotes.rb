# Crawl, 1 Jan 2027: two open claims for new companies quote a page's styling code with its words, so the quote isn't on
# the page as a reader sees it, and can't support the record. The supplier check in this release leaves code out. Each
# claim gets a clean sentence from the same stored page, and goes back to the checker. Data Quality chose the Burns &
# McDonnell one (it is also claim 14423's); Gutor's was already inside its quote.
#
# Merging this PR is Tosin's approval of the quotes only: both companies still wait for a yes or no. A claim changes
# only while it is open, on this company and page, with this quote, and the page has the new one. Anything else is
# left as it is and named, so a rerun changes nothing.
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

  def up
    cleaned = CLAIMS.count { |row| clean(**row) }
    say "Cleaned #{cleaned} of #{CLAIMS.size} quotes"
  end

  private
    def clean(id:, company:, source:, was:, quote:)
      claim = Candidate.lock.find_by(id:)
      skip = if claim.nil? then "no claim has this id"
      elsif claim.quote == quote then "already has the clean quote"
      elsif !claim.status.in?(%w[new matched needs_review]) then "it is #{claim.status}, no longer waiting"
      elsif [ claim.subject_type, claim.subject_id, claim.source_id ] != [ "Organization", company, source ] then "it isn't on this company and page any more"
      elsif claim.quote != was then "its quote has changed"
      elsif !DataQuality::Plugins::LeadFinder.new.quote_in_source?(claim.source, quote) then "its stored page doesn't have the clean quote"
      end
      if skip
        say "Skipped claim #{id}: #{skip}"
        return false
      end

      claim.update!(quote:, status: "matched", **UNCHECKED)
      say "Claim #{id} (company #{company}): its quote is now #{quote.truncate(80).inspect}"
      true
    end
end
