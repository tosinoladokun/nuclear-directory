require "test_helper"

# The nightly check of the whole directory (#277).
class DataAuditTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup { DataQuality::CatchUpJob::CACHE.clear }
  teardown { DataQuality::CatchUpJob::CACHE.clear }

  VERIFIED = { verification_status: "verified", verified_by: "human:tosin" }.freeze

  def twins = [ "Twin Fuel Inc", "Twin Fuel Holdings" ].map { |name| Organization.create!(name:, **VERIFIED) }

  test "every flag and gap has one severity, or is left out on purpose" do
    tags = %w[flags gaps].flat_map { |group| Directory::Checks.in_group(group).map(&:key) }
    assert_equal tags.sort, [ *DataAudit::LEVELS.values.flatten, *DataAudit::NOT_AUDITED ].sort
  end

  test "it counts live records only, as the Live screen does" do
    before = DataAudit.look.counts["no-category"]
    Organization.create!(name: "Pending Co")
    Organization.create!(name: "Live Co", **VERIFIED)
    audit = DataAudit.look

    assert_equal before + 1, audit.counts["no-category"]
    assert_equal Directory::LiveList.new(tab: "companies", chosen: { "gaps" => [ "no-category" ] }).total, audit.counts["no-category"]
    assert_not audit.persisted?
  end

  test "one row a day, and what's new since the day before" do
    travel_to(1.day.ago) { DataAudit.record! }
    refs = twins.map { |company| [ "Organization", company.id ] }
    2.times { DataAudit.record! }

    assert_equal 2, DataAudit.count
    audit = DataAudit.latest
    assert_equal refs, audit.found["duplicate-company"]
    assert_equal refs, audit.new_since(audit.previous)["duplicate-company"]
    assert_empty audit.new_since(audit.previous).except(*DataAudit::SERIOUS), "only the serious ones are compared"
    assert_empty audit.new_since(audit)
  end

  test "the details list up to 20 records a check, new ones first, as the audit kept them" do
    old = twins
    travel_to(1.day.ago) { DataAudit.record! }
    added = Array.new(21) { |n| Organization.create!(name: "Newer Co #{n}", **VERIFIED) }
    more = [ "Other Fuel Inc", "Other Fuel Holdings" ].map { |name| Organization.create!(name:, **VERIFIED) }
    checks = DataAudit.record!.details[:checks].index_by { |check| check[:key] }

    assert_equal (more + old).map(&:id), checks["duplicate-company"][:records].pluck(:id)
    assert_equal [ true, true, false, false ], checks["duplicate-company"][:records].pluck(:new)
    counted = checks["no-category"]
    assert_operator counted[:count], :>, added.size
    assert_equal DataAudit::LISTED, counted[:records].size
    assert_not counted[:records].first.key?(:new)

    # An audit from before the first few were kept says so, rather than none.
    DataAudit.latest.tap { |audit| audit.update!(found: audit.found.slice(*DataAudit::SERIOUS)) }
    assert_nil DataAudit.latest.details[:checks].find { |check| check[:key] == "no-category" }[:records]
  end

  test "the report names the serious ones, with the count before" do
    travel_to(1.day.ago) { DataAudit.record! }
    first, second = twins
    DataAudit.record!
    text = DataQuality::StatusReport.call

    assert_match(/^ +2  Same company twice \(before: 0\)\n +Organization #{first.id}: Twin Fuel Inc\n +Organization #{second.id}: Twin Fuel Holdings$/, text)
    DataAudit.delete_all
    assert_match(/Nightly data check: hasn't run yet/, DataQuality::StatusReport.call)
  end

  test "the job waits until every source is done, then runs" do
    kinds = DataQuality::DailyCrawlJob::SOURCE_KINDS
    kinds.drop(1).each { |kind| DataQuality::CatchUpJob.daily_finished!(kind) }
    assert_enqueued_with(job: DataAuditJob, args: [ { attempt: 2 } ]) { DataAuditJob.perform_now }
    assert_equal 0, DataAudit.count, "one source was put off for later"

    DataQuality::CatchUpJob.daily_finished!(kinds.first)
    DataAuditJob.perform_now
    assert_equal 1, DataAudit.count
  end

  test "the job waits for a crawl still going, then runs anyway" do
    DataQuality::DailyCrawlJob::SOURCE_KINDS.each { |kind| DataQuality::CatchUpJob.daily_finished!(kind) }
    CrawlRun.create!(stage: "crawl", source_kind: "nrc_reactor_list", status: "running", started_at: Time.current)
    assert_enqueued_with(job: DataAuditJob, args: [ { attempt: 2 } ]) { DataAuditJob.perform_now }
    assert_equal 0, DataAudit.count

    DataAuditJob.perform_now(attempt: DataAuditJob::ATTEMPTS)
    assert_equal 1, DataAudit.count
  end
end
