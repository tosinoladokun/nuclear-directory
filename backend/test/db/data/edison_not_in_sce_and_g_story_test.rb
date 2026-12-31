require "test_helper"
load Rails.root.join("db/data/20261229180000_edison_not_in_sce_and_g_story.rb")

# The SCE&G story that was put on Southern California Edison's page.
class EdisonNotInSceAndGStoryTest < ActiveSupport::TestCase
  Step = EdisonNotInSceAndGStory

  setup do
    @edison = Organization.create!(id: Step::COMPANY, name: "Southern California Edison", verification_status: "verified", verified_by: "human:tosin")
    @dominion = Organization.create!(name: "Dominion Energy", verification_status: "verified", verified_by: "human:tosin")
    @item = NewsItem.create!(id: Step::NEWS_ITEM, url: Step::URL, published_on: Date.new(2026, 12, 8), title: Step::TITLE,
      headline: "NextEra Energy and Dominion reach South Carolina settlement", verification_status: "verified", verified_by: "human:tosin")
    [ @edison, @dominion ].each { |company| @item.news_mentions.create!(subject: company) }
  end

  def said = Step.new(reason: "deploy abc1234, PR #1").tap(&:up).output.join("\n")

  test "takes the story off Edison's page only, keeps it public, and records why" do
    assert_includes NewsItem.latest_for(@edison), @item

    assert_equal "Took \"#{@item.headline}\" off Southern California Edison's page; still on Dominion Energy", said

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

    # Another story, even one about South Carolina.
    @item.update!(title: "South Carolina and Edison agree on spent fuel")
    assert_includes said, "is another story"
    @item.update!(title: Step::TITLE, url: "https://www.prnewswire.com/news-releases/another.html")
    assert_includes said, "is another story"
    @item.update!(url: Step::URL)
    assert_equal 2, @item.news_mentions.count

    @item.destroy!
    assert_includes said, "news item 113 is gone"
  end

  test "leaves it when that would take the story off the site: only a published company or plant keeps it there" do
    @item.news_mentions.where(subject: @dominion).delete_all
    hidden = Organization.create!(name: "Hidden Company")
    @item.news_mentions.create!(subject: hidden)
    assert_includes said, "no other published company or plant"
    assert_equal 2, @item.news_mentions.count

    plant = Facility.create!(name: "V C Summer", facility_type: "power_reactor", verification_status: "verified", verified_by: "human:tosin")
    @item.news_mentions.create!(subject: plant)
    assert_includes said, "still on V C Summer"
    assert_includes NewsItem.published, @item
  end

  test "knows the story when its title is stored with the & escaped" do
    @item.update!(title: Step::TITLE.sub("&", "&amp;"))
    assert_includes said, "off Southern California Edison's page"
  end
end
