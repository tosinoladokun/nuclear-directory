require "test_helper"
load Rails.root.join("db/data/20261228170000_queued_post_sources.rb")

# Queued posts whose source page the live server can't open get another page; nothing else about them changes.
class QueuedPostSourcesTest < ActiveSupport::TestCase
  setup do
    @posts = QueuedPostSources::POSTS.map do |row|
      company = Organization.find_by(slug: row[:slug]) || Organization.create!(name: row[:slug].titleize, slug: row[:slug])
      SocialPost.create!(id: row[:id], platform: "x", status: "drafted", subject: company, text: "Approved words", link: "https://nuclear-directory.org/companies/#{row[:slug]}",
        source_url: row[:from], send_on: row[:send_on], approved_sha256: "a" * 64, content_payload_sha256: "b" * 64, reason: "approved by graders: GTM, Founder, DQ")
    end
  end

  def said = QueuedPostSources.new(reason: "deploy abc1234, PR #1").tap(&:up).output.join("\n")
  def sources = @posts.map { |post| post.reload.source_url }

  test "changes the source address and nothing else, and a second run changes nothing" do
    kept = ->(post) { post.reload.attributes.except("source_url", "updated_at") }
    before = @posts.map(&kept)

    assert_includes said, "Changed the source of 3 of 3"
    assert_equal QueuedPostSources::POSTS.pluck(:to), sources
    assert_equal before, @posts.map(&kept)

    again = said
    assert_includes again, "Changed the source of 0 of 3"
    assert_equal 3, again.scan("it already has the new source").size
  end

  test "a post that was sent, taken out, moved or given another source is left and said" do
    {
      { status: "queued" } => "it's queued, not waiting",
      { status: "posted" } => "it's posted, not waiting",
      { status: "cancelled", send_on: nil } => "it's cancelled, not waiting",
      { send_on: "2027-01-12" } => "its day is 2027-01-12",
      { source_url: "https://example.com/other" } => "its source isn't the one expected",
      { platform: "linkedin" } => "it isn't the X post about"
    }.each do |change, why|
      post = @posts.first
      was = post.reload.attributes.slice("status", "send_on", "source_url", "platform")
      post.update!(change)
      source = post.source_url

      output = QueuedPostSources.new(reason: "test").tap { |step| step.send(:change, **QueuedPostSources::POSTS.first) }.output.join("\n")

      assert_includes output, why
      assert_equal source, post.reload.source_url
      post.update!(was)
    end
  end

  test "a missing post, or one about another company, is skipped without stopping the others" do
    @posts.first.destroy!
    assert_includes said, "Skipped post 118: it's gone"
    assert_equal QueuedPostSources::POSTS.last(2).pluck(:to), @posts.last(2).map { |post| post.reload.source_url }

    @posts.last.update!(source_url: QueuedPostSources::POSTS.last[:from], subject: Organization.create!(name: "Someone Else Queued"))
    assert_includes said, "Skipped post 112: it isn't the X post about oak-ridge-national-laboratory"
  end
end
