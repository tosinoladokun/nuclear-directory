# Crawl, 2 Jan 2027: Burns & McDonnell was approved before 20270101180000 ran, so that step left its claim alone and the
# listed company kept the quote with the page's styling code in it (Data Quality). Its record gets the clean sentence
# from the same stored page first, with what the old quote backed, and then the old one comes off: a listed company is
# never without a source. Nothing else about the company changes.
#
# Merging this PR is Tosin's approval of the correction. It is made only while that exact quote is on the company, so a
# rerun changes nothing; the approved claim keeps its old quote, as the history of what was approved.
class CleanBurnsMcdonnellQuote < DeployData::Migration
  BY = "human:tosin"
  COMPANY = 470
  SOURCE = 4362
  EVIDENCE = 6789
  WAS = "News Missouri Governor Appoints Burns & McDonnell Leader Scott Strawn to Advanced Nuclear Energ… .buttonArrowTertiarySvg { stroke-width: 0px; } .buttonArrowTertiarySvg-2 { fill: none; stroke-linecap: round; stroke-linejoin: round; stroke-width: 1.5px; }"
  QUOTE = "Why Burns & McDonnell? Our team has a history of successful upgrades to operating nuclear facilities, whether the goal is improving plant performance and reliability, replacing obsolete parts or systems, or supporting regulatory compliance."

  def up
    page = Source.lock.find_by(id: SOURCE)
    company = Organization.lock.find_by(id: COMPANY)
    old = Evidence.find_by(id: EVIDENCE)
    skip = if company.nil? then "there is no company #{COMPANY}"
    elsif company.closed? then "#{company.name} is #{company.verification_status}"
    elsif old.nil? then "quote #{EVIDENCE} is already gone"
    elsif old.subject != company || old.source_id != SOURCE || old.quote != WAS then "quote #{EVIDENCE} isn't the one this corrects"
    elsif !DataQuality::Plugins::LeadFinder.new.quote_in_source?(page, QUOTE) then "the stored page doesn't have the clean quote"
    end
    return say("Skipped: #{skip}") if skip

    added = Directory::FactWriter.write(:organization, { id: COMPANY }, protect_human_verified: true,
      evidence: [ { source_id: SOURCE, quote: QUOTE, **old.slice(:found_by, :confidence, :crawl_run_id, :fields).symbolize_keys } ])
    raise "adding the clean quote failed: #{added.errors.to_sentence}" unless added.ok?

    removed = Directory::FactWriter.remove_evidence(type: "Organization", id: COMPANY, evidence_id: EVIDENCE, source_id: SOURCE, quote: WAS,
      by: BY, reason: "The quote had the page's code in it; the clean sentence from the same page replaced it (#{reason})")
    raise "taking the old quote off failed: #{removed.errors.to_sentence}" unless removed.ok?

    say "#{company.name} (company #{COMPANY}): its quote is now #{QUOTE.truncate(80).inspect}; quote #{EVIDENCE} came off"
  end
end
