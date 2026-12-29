require "test_helper"

# #893: Palisades starts making power, seen in the NRC power file the crawl stored.
class RestartWatchTest < ActiveSupport::TestCase
  NOW = Time.find_zone("America/Los_Angeles").local(2027, 1, 4, 7)

  setup do
    site = Facility.create!(name: "Palisades", facility_type: "power_reactor", status: "not_operating", verification_status: "verified", verified_by: "human:tosin", verified_at: NOW - 60.days)
    @unit = Facility.create!(name: "Palisades", parent: site, facility_type: "power_reactor", status: "not_operating", nrc_docket: "05000255", verification_status: "verified", verified_by: "human:tosin", verified_at: NOW - 60.days)
  end

  def stored(*lines)
    Source.where(source_kind: "nrc_power_status").delete_all
    Source.create!(url: "https://www.nrc.gov/power.txt", source_kind: "nrc_power_status", crawl_status: "ok", fetched_at: NOW - 5.hours, content_text: [ "ReportDt|Unit|Power", *lines ].join("\n"))
  end

  def watch = RestartWatch.new(now: NOW)

  test "0% is no restart; other units' power and a longer name that starts the same don't count" do
    stored "1/4/2027 12:00:00 AM|Palisades|0", "1/4/2027 12:00:00 AM|Perry 1|100", "1/4/2027 12:00:00 AM|Palisades Pioneer 1|40"
    assert_equal [ nil, nil ], [ watch.restarted, watch.blind ]
  end

  test "above 0% on any day is a restart, until a person changes the unit's status" do
    stored "1/4/2027 12:00:00 AM|Palisades|0", "1/3/2027 12:00:00 AM|Palisades|12", "1/2/2027 12:00:00 AM|Palisades|3"
    problem = "NRC reports Palisades at 12% power on 3 Jan 2027, but we show it as not operating. Change the status, with NRC's power file as the source"
    assert_equal problem, watch.restarted
    assert_equal problem, PipelineHealth.new(now: NOW).checks["plant-restarted"]
    assert_equal %w[DQ Crawl], %w[plant-restarted restart-unseen].map { |key| Autopilot::Owners.for(key) }

    @unit.update!(status: "operating")
    assert_equal [ nil, nil ], [ watch.restarted, watch.blind ]
  end

  test "a file that is missing, old or no longer names the plant is said, never read as no restart" do
    Source.where(source_kind: "nrc_power_status").delete_all
    assert_equal "NRC's power file can't show whether Palisades restarted: none is stored", watch.blind
    stored "12/20/2026 12:00:00 AM|Palisades|0"
    assert_equal "NRC's power file can't show whether Palisades restarted: its newest day is 20 Dec 2026", watch.blind
    stored "1/4/2027 12:00:00 AM|Perry 1|100"
    assert_equal "NRC's power file can't show whether Palisades restarted: its newest day doesn't name Palisades", watch.blind
    stored "1/4/2027 12:00:00 AM|Perry 1|100", "1/3/2027 12:00:00 AM|Palisades|0"
    assert_equal "NRC's power file can't show whether Palisades restarted: its newest day doesn't name Palisades", watch.blind
  end

  test "an open alert outlives a file that lost those days, and clears once the status is changed" do
    stored "1/3/2027 12:00:00 AM|Palisades|12"
    Autopilot::Alert.raise!(RestartWatch::KEY, title: watch.restarted.truncate(120), body: "")
    stored "1/4/2027 12:00:00 AM|Palisades|0"
    assert_match(/\ANRC reports Palisades at some power on an earlier day, but we show it as not operating/, watch.restarted)
    Source.where(source_kind: "nrc_power_status").delete_all
    Autopilot::Alert.raise!(RestartWatch::KEY, title: watch.restarted.truncate(120), body: "")
    assert watch.restarted, "still said the day after that"

    @unit.update!(status: "operating")
    assert_nil watch.restarted
  end
end
