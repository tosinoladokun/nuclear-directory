# Data Quality, 29 Dec 2026: "NextEra Energy and Dominion reach South Carolina settlement" shows on Southern California
# Edison's page. The story is about SCE&G (South Carolina Electric & Gas); the reader found Edison's short name, SCE,
# inside "SCE&G" (fixed in #1150). This takes the story off Edison's page. It stays on the others it's about, and public.
#
# Merging this PR is Tosin's approval. The admin can't take one company off a story, so it needs a step. It changes
# nothing on a rerun, or if the records aren't the ones Data Quality read.
class EdisonNotInSceAndGStory < DeployData::Migration
  BY = "human:tosin"
  NEWS_ITEM = 113
  URL = "https://www.prnewswire.com/news-releases/nextera-energy-and-dominion-energy-reach-south-carolina-agreement-and-" \
    "stipulation-of-settlement-to-end-vc-summer-surcharge-early-and-restore-sceg-302960686.html"
  TITLE = "NextEra Energy and Dominion Energy reach South Carolina Agreement and Stipulation of Settlement to end V.C. Summer " \
    "surcharge early and restore SCE&G"
  COMPANY = 164
  COMPANY_NAME = "Southern California Edison"
  WHY = "The story is about SCE&G (South Carolina Electric & Gas), not SCE"

  def up
    item = NewsItem.lock.find_by(id: NEWS_ITEM)
    company = Organization.find_by(id: COMPANY)
    mention = item&.news_mentions&.find_by(subject_type: "Organization", subject_id: COMPANY)
    # The others that keep it public (NewsItem.published): a story about no published company or plant is off the site.
    others = item ? item.news_mentions.where.not(id: mention&.id).map(&:subject).select { |subject| subject&.class&.published&.exists?(id: subject.id) } : []
    skip = if item.nil? then "news item #{NEWS_ITEM} is gone"
    elsif company&.name != COMPANY_NAME then "company #{COMPANY} is #{company&.name.inspect}, not #{COMPANY_NAME}"
    # The title may be stored with its "&" escaped.
    elsif item.url != URL || CGI.unescapeHTML(item.title) != TITLE then "news item #{NEWS_ITEM} is another story: #{item.title}"
    elsif mention.nil? then "the story isn't on #{COMPANY_NAME}'s page any more"
    elsif others.empty? then "no other published company or plant is on the story, so this would take it off the site"
    end
    return say("Left as it is: #{skip}") if skip

    mention.destroy!
    item.verification_reason = "#{WHY} (#{reason})"
    item.audited_changes = { "mentions" => [ "Organization #{COMPANY}", nil ] }
    item.log_verification_event(from_status: item.verification_status, by:)
    say "Took \"#{item.display_title}\" off #{COMPANY_NAME}'s page; still on #{others.map(&:name).sort.to_sentence}"
  end
end
