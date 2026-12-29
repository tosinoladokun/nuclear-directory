require "test_helper"

# What the database itself refuses (#895), with the app's own checks left out.
class SocialPostTest < ActiveSupport::TestCase
  DAY = Date.new(2027, 1, 11)

  setup do
    @company = Organization.create!(name: "Acme Fission", slug: "acme-fission", verification_status: "verified", verified_by: "human:tosin", verified_at: 1.year.ago)
    @number = 0
  end

  def sent(subject = @company, status: "posted", platform: "x", **values)
    SocialPost.create!({ platform:, status:, subject:, text: "Words #{@number += 1}.", sent_on: DAY }.merge(values))
  end

  def refused(error = ActiveRecord::ExclusionViolation, &) = assert_raises(error) { SocialPost.transaction(requires_new: true, &) }

  test "a company's posts on a platform are at least the pause apart, in either order; the other platform is its own" do
    sent
    refused { sent(status: "sending", sent_on: DAY + 55) }
    refused { sent(sent_on: DAY - 55) }
    assert sent(platform: "linkedin")
    assert sent(status: "sending", sent_on: DAY + 56)
    assert_equal 56.days, SocialPost::COMPANY_PAUSE, "the constraint has the days written in"
  end

  test "a send that isn't settled holds its company however old it is, until a person says what happened" do
    %w[sending queued unknown].each do |status|
      earlier = sent(status:, sent_on: DAY - 400)
      refused { sent(status: "sending") }
      earlier.update!(status: "cancelled")
    end
    earlier = sent(status: "unknown", sent_on: DAY - 400)
    earlier.update!(status: "posted")
    assert sent(status: "sending")
  end

  test "two claims for one company at once: only one is taken" do
    first, second = Array.new(2) { sent(status: "drafted", sent_on: nil) }
    first.update!(status: "sending", sent_on: DAY)
    refused { second.update!(status: "sending", sent_on: DAY + 1) }
  end

  test "rows from before sent_on count from the day they went out, else the day they were made" do
    sent(sent_on: nil, posted_at: DAY.noon, created_at: DAY.noon - 30.days)
    refused { sent(status: "sending", sent_on: DAY + 55) }
    sent(sent_on: nil, created_at: DAY.noon, platform: "linkedin")
    refused { sent(status: "sending", sent_on: DAY + 55, platform: "linkedin") }
  end

  test "a news item is still sent once ever" do
    news = NewsItem.create!(url: "https://www.energy.gov/a", title: "A", published_on: DAY, verification_status: "verified", verified_by: "human:tosin", verified_at: 1.day.ago)
    sent(news, sent_on: DAY - 400)
    refused(ActiveRecord::RecordNotUnique) { sent(news, status: "sending") }
  end

  test "the same words never go out twice on a platform, whoever they're about; rows recorded by hand share theirs" do
    other = Organization.create!(name: "Other Co", slug: "other-co")
    sent(text: "Same words.", sent_on: DAY - 400)
    refused(ActiveRecord::RecordNotUnique) { sent(text: "Same words.") }
    refused(ActiveRecord::RecordNotUnique) { sent(other, text: "Same words.") }
    assert sent(other, text: "Same words.", platform: "linkedin")
    sent(text: SocialPost::BY_HAND_TEXT)
    assert sent(other, text: SocialPost::BY_HAND_TEXT, sent_on: DAY + 1)
  end

  test "holding agrees with the database, day by day" do
    post = sent
    held = ->(day) { SocialPost.holding(subject: @company, platform: "x", day:).exists? }
    assert held.(DAY + 55)
    assert_not held.(DAY + 56)
    assert_equal DAY + 56, post.repeat_from
    post.update!(status: "unknown")
    assert held.(DAY + 400)
    assert_nil post.repeat_from
  end
end
