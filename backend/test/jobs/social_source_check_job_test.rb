require "test_helper"

# Says days ahead that an approved post's source page doesn't open, while another can still be found.
class SocialSourceCheckJobTest < ActiveSupport::TestCase
  ZONE = Time.find_zone(SocialAgent::ZONE)
  MONDAY = ZONE.local(2026, 11, 16, 13, 0)

  # Stands in for Autopilot::Alert: records what it is told.
  class Recorder
    attr_reader :raised, :resolved
    def initialize = (@raised, @resolved = [], [])
    def raise!(key, title:, body:, **) = @raised << [ key, title, body ]
    def resolve!(key, note: nil) = @resolved << [ key, note ]
  end

  # Answers each address with the status given for it, 200 for any other, and remembers what was opened.
  class Pages
    attr_reader :opened
    def initialize(answers = {}) = (@answers, @opened = answers, [])

    def get(url, **)
      @opened << url
      answer = @answers.fetch(url, 200)
      raise answer if answer.is_a?(Exception)

      DataQuality::Fetcher::Response.new(url:, kind: answer == 200 ? :ok : :error, status: (answer if answer.is_a?(Integer)), body: "", etag: nil, last_modified: nil,
        reason: "secret reason", block_reference: nil, content_type: "text/html", truncated: false)
    end
  end

  setup do
    @company = Organization.create!(name: "Acme Fission", slug: "acme-fission", verification_status: "verified", verified_by: "human:tosin", verified_at: 1.year.ago)
    SocialChannel.for("x").update!(mode: "drafts")
    SocialChannel.for("linkedin").update!(mode: "drafts")
    SocialSourceCheckJob.alerts = @alerts = Recorder.new
  end

  teardown { SocialSourceCheckJob.alerts = nil }

  def post(day, **attrs)
    SocialPost.create!({ platform: "x", status: "drafted", subject: @company, text: "A secret text", send_on: day, approved_sha256: "a" * 64, source_url: "https://example.com/#{day}" }.merge(attrs))
  end

  def run_job(pages = Pages.new, now: MONDAY) = pages.tap { SocialSourceCheckJob.perform_now(now:, fetcher: pages) }

  test "a page that doesn't open raises its own alert with the row, its day and the status, never the post's words" do
    bad = post("2026-11-18", source_url: "https://example.com/gone")
    fine = post("2026-11-17")
    before = [ bad, fine ].map { |row| row.reload.attributes }
    run_job(Pages.new("https://example.com/gone" => 403))

    key, title, body = @alerts.raised.sole
    assert_equal "social-sources", key
    assert_includes title, "(row #{bad.id})"
    assert_includes body, "Row #{bad.id} (x, acme-fission), due 2026-11-18: its source page no longer answers (403)."
    assert_not_includes body, "secret"
    assert_equal 1, body.scan("Row ").size
    assert_empty @alerts.resolved
    assert_equal before, [ bad, fine ].map { |row| row.reload.attributes }, "it only reads"
  end

  test "a page refused before it answered, and one that breaks the reader, are both named and hide nothing" do
    refused = post("2026-11-17", source_url: "https://example.com/refused")
    broken = post("2026-11-18", source_url: "https://example.com/broken")
    run_job(Pages.new("https://example.com/refused" => :refused, "https://example.com/broken" => ArgumentError.new("secret")))

    _key, title, body = @alerts.raised.sole
    assert_includes title, "(rows #{refused.id}, #{broken.id})"
    assert_includes body, "Row #{refused.id} (x, acme-fission), due 2026-11-17: its source page no longer answers."
    assert_includes body, "Row #{broken.id} (x, acme-fission), due 2026-11-18: its source page couldn't be checked."
    assert_not_includes body, "secret"
  end

  test "it opens only the approved, waiting posts of the next three weekdays, on platforms that are on" do
    post("2026-11-16", source_url: "https://example.com/today")
    due = [ post("2026-11-17"), post("2026-11-19", platform: "linkedin") ]
    post("2026-11-20", source_url: "https://example.com/later")
    post("2026-11-18", status: "cancelled", source_url: "https://example.com/cancelled")
    post("2026-11-18", approved_sha256: nil, source_url: "https://example.com/not-approved")
    post("2026-11-18", source_url: nil)

    assert_equal due.map(&:source_url), run_job.opened
    assert_equal [ "social-sources" ], @alerts.resolved.map(&:first)

    SocialChannel.for("linkedin").update!(mode: "off")
    assert_equal [ due.first.source_url ], run_job.opened
  end

  test "weekends and holidays are skipped when counting ahead, and nothing runs on one" do
    assert_equal %w[2026-11-23 2026-11-24 2026-11-25], SocialSourceCheckJob.days_ahead(Date.new(2026, 11, 20)).map(&:iso8601)
    assert_equal %w[2026-11-25 2026-11-27 2026-11-30], SocialSourceCheckJob.days_ahead(Date.new(2026, 11, 24)).map(&:iso8601)

    post("2026-11-23")
    [ ZONE.local(2026, 11, 21, 13), ZONE.local(2026, 11, 26, 13) ].each { |now| assert_empty run_job(now:).opened }
    assert_empty @alerts.raised + @alerts.resolved
  end

  test "its alert is Infra's, apart from the missed-post one, and it runs on weekday afternoons" do
    assert_not_equal SocialQueueWatchJob::KEY, SocialSourceCheckJob::KEY
    assert_equal "Infra", Autopilot::Owners.for(SocialSourceCheckJob::KEY)
    schedule = YAML.load_file(Rails.root.join("config/recurring.yml")).fetch("production").fetch("social_source_check")
    assert_equal [ "SocialSourceCheckJob", "0 13 * * 1-5 America/Los_Angeles" ], schedule.values_at("class", "schedule")
  end
end
