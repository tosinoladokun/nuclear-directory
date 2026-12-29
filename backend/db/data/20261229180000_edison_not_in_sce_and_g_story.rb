# Data Quality, 29 Dec 2026: "NextEra Energy and Dominion reach South Carolina settlement" shows on Southern California
# Edison's page. The story is about SCE&G (South Carolina Electric & Gas); the reader found Edison's short name, SCE,
# inside "SCE&G" (fixed in #1150). This takes the story off Edison's page. It stays on the others it's about, and public.
#
# Merging this PR is Tosin's approval. The admin can't take one company off a story, so it needs a step. It changes
# nothing on a rerun, or if the records aren't the ones Data Quality read.
class EdisonNotInSceAndGStory < DeployData::Migration
  BY = "human:tosin"
  NEWS_ITEM = 113
  COMPANY = 164
  COMPANY_NAME = "Southern California Edison"
  WHY = "The story is about SCE&G (South Carolina Electric & Gas), not SCE"

  def up
    item = NewsItem.lock.find_by(id: NEWS_ITEM)
    company = Organization.find_by(id: COMPANY)
    mention = item&.news_mentions&.find_by(subject_type: "Organization", subject_id: COMPANY)
    skip = if item.nil? then "news item #{NEWS_ITEM} is gone"
    elsif company&.name != COMPANY_NAME then "company #{COMPANY} is #{company&.name.inspect}, not #{COMPANY_NAME}"
    elsif [ item.title, item.headline ].compact.none? { |text| text.include?("South Carolina") || text.include?("SCE&G") }
      "news item #{NEWS_ITEM} is another story: #{item.title}"
    elsif mention.nil? then "the story isn't on #{COMPANY_NAME}'s page any more"
    elsif item.news_mentions.one? then "it's the only company on the story, which would take it off the site"
    end
    return say("Left as it is: #{skip}") if skip

    mention.destroy!
    item.verification_reason = "#{WHY} (#{reason})"
    item.audited_changes = { "mentions" => [ "Organization #{COMPANY}", nil ] }
    item.log_verification_event(from_status: item.verification_status, by:)
    say "Took \"#{item.display_title}\" off #{COMPANY_NAME}'s page; still on #{item.news_mentions.reload.map { |each| each.subject.name }.sort.to_sentence}"
  end
end
