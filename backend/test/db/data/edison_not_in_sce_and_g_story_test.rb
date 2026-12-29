require "test_helper"
load Rails.root.join("db/data/20261229180000_edison_not_in_sce_and_g_story.rb")

# The SCE&G story that was put on Southern California Edison's page.
class EdisonNotInSceAndGStoryTest < ActiveSupport::TestCase
  Step = EdisonNotInSceAndGStory

  setup do
    @edison = Organization.create!(id: Step::COMPANY, name: "Southern California Edison", verification_status: "verified", verified_by: "human:tosin")
    @dominion = Organization.create!(name: "Dominion Energy", verification_status: "verified", verified_by: "human:tosin")
    @item = NewsItem.create!(id: Step::NEWS_ITEM, url: "https://www.prnewswire.com/news-releases/settlement.html", published_on: Date.new(2026, 12, 8),
      title: "NextEra Energy and Dominion reach South Carolina settlement", verification_status: "verified", verified_by: "human:tosin")
    [ @edison, @dominion ].each { |company| @item.news_mentions.create!(subject: company) }
  end

  def said = Step.new(reason: "deploy abc1234, PR #1").tap(&:up).output.join("\n")

  test "takes the story off Edison's page only, keeps it public, and records why" do
    assert_includes NewsItem.latest_for(@edison), @item

    assert_equal "Took \"#{@item.title}\" off Southern California Edison's page; still on Dominion Energy", said

    assert_empty NewsItem.latest_for(@edison)
    assert_equal [ @item ], NewsItem.latest_for(@dominion).to_a
    event = @item.verification_events.order(:id).last
    assert_equal [ "human:tosin", "verified", "verified" ], [ event.by, event.from_status, event.to_status ]
    assert_includes event.reason, "SCE&G (South Carolina Electric & Gas), not SCE (deploy abc1234, PR #1)"

    assert_no_difference("VerificationEvent.count") { assert_includes said, "isn't on Southern California Edison's page any more" }
  end

  test "leaves it, and says so, when a record isn't the one it expects" do
    @edison.update!(name: "Another Company")
    assert_includes said, "company 164 is \"Another Company\""
    @edison.update!(name: "Southern California Edison")

    @item.update!(title: "Edison moves spent fuel")
    assert_includes said, "is another story"
    @item.update!(title: "South Carolina settlement")

    @item.news_mentions.where(subject: @dominion).delete_all
    assert_includes said, "the only company on the story"
    assert_equal 1, @item.news_mentions.count

    @item.destroy!
    assert_includes said, "news item 113 is gone"
  end
end
