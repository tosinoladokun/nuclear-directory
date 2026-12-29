require "test_helper"
require_relative "support/dummy_plugin"

# #243: a claim that would change a published reactor's type, capacity or place shows both values, and goes to
# review as a disagreement only when the change is big enough to matter.
class DataQuality::ReactorValuesTest < ActiveSupport::TestCase
  include ReviewHelpers
  QUOTE = "Alder 1 row"

  setup do
    @unit = Facility.create!(name: "Alder 1", nrc_docket: "05099001", facility_type: "power_reactor", state: "GA", reactor_type: "PWR",
      capacity_mw: 1150, latitude: BigDecimal("33.142011"), longitude: BigDecimal("-81.762"), verification_status: "verified", verified_by: "human:tosin", verified_at: 1.day.ago)
    @source = Source.create!(url: "https://example.gov/alder", source_kind: "dummy", crawl_status: "ok", content_sha256: "s", content_text: QUOTE)
  end

  def claim(**values) = Candidate.create!(source: @source, kind: "facility", status: "matched", quote: QUOTE, subject: @unit,
    payload: { "name" => "Alder 1", "nrc_docket" => "05099001" }.merge(values.stringify_keys))

  def differences(candidate)
    directory = DataQuality::DirectoryClient.new
    DataQuality::Differences.with_human_verified(candidate, directory.attached_record(candidate), directory:)
  end

  def verify!(candidate)
    DataQuality::Pipeline.run("dummy", plugin: DummyPlugin.new, only: %w[verify], verifier: PublishEverything.new)
    candidate.reload
  end

  test "each value is shown beside the published one, however small the change; coordinates as a pair" do
    assert_equal({ "capacity_mw" => [ "1150", "1150.4" ] }, differences(claim(capacity_mw: "1150.4")))
    assert_equal({ "reactor_type" => [ "PWR", "BWR" ] }, differences(claim(reactor_type: "BWR")))
    assert_equal({ "latitude" => [ "33.142011", "33.143" ], "longitude" => [ "-81.762", "-81.762" ] },
      differences(claim(latitude: "33.143", longitude: "-81.762000")))
  end

  test "the same value written another way, or to fewer decimals, is no difference; nor is a blank to fill" do
    assert_empty differences(claim(capacity_mw: "1150.0", latitude: "33.142", longitude: "-81.762000", reactor_type: " PWR "))
    @unit.update!(capacity_mw: nil, reactor_type: nil, latitude: nil, longitude: nil)
    assert_empty differences(claim(capacity_mw: "1200", latitude: "33.5", longitude: "-81.7", reactor_type: "BWR"))
  end

  test "precision is the claim's own: 33.000000 isn't 33.142011 rounded, nor is a bare 33 close enough; capacity compares as stored" do
    [ "33.000000", "33" ].each do |latitude|
      assert_equal [ "33.142011", "33" ], differences(claim(latitude:, longitude: "-81.762"))["latitude"], latitude
    end
    @unit.update!(capacity_mw: BigDecimal("1150.25"))
    assert_empty differences(claim(capacity_mw: "1150.254"))
  end

  test "a value that isn't a number goes to review instead of stopping the run" do
    odd = verify!(claim(capacity_mw: "N/A", latitude: "north", longitude: "-81.762"))
    assert odd.status_needs_review?
    assert_match "capacity is 1150; this source says N/A", odd.notes
  end

  test "a source moving a coordinate it wrote itself stays a recommendation, though a person set the other one" do
    directory = DataQuality::DirectoryClient.new
    first = claim(latitude: "33.2")
    first.update!(status: "needs_review")
    assert DataQuality::Review.approve([ first.id ], by: "human:tosin").sole.ok?
    moved = claim(latitude: "33.3", longitude: "-81.762")
    record = directory.attached_record(moved)
    pair = DataQuality::Differences.with_human_verified(moved, record, directory:)
    assert_equal %w[latitude longitude], pair.keys
    assert_empty DataQuality::Differences.written_by_person(pair, moved, record, directory:)

    both = claim(latitude: "33.3", longitude: "-81.7")
    pair = DataQuality::Differences.with_human_verified(both, record, directory:)
    assert_equal pair, DataQuality::Differences.written_by_person(pair, both, record, directory:), "the longitude is a person's"
  end

  test "a small change is recommended, with both values still shown" do
    small = verify!(claim(capacity_mw: "1150.9", latitude: "33.151", longitude: "-81.7535"))
    assert_equal "recommend_publish", small.ai_recommendation, small.notes
    assert_equal %w[capacity_mw latitude longitude], DataQuality::Review.waiting_for(type: "Facility", id: @unit.id).sole.differences.keys
  end

  test "1 MW, 0.01 degrees either way, or any other reactor type goes to review with both values" do
    { { capacity_mw: "1151" } => "human-verified capacity is 1150; this source says 1151",
      { reactor_type: "BWR" } => "human-verified reactor type is PWR; this source says BWR",
      { latitude: "33.142", longitude: "-81.752" } => "human-verified latitude is 33.142011; this source says 33.142; human-verified longitude is -81.762; this source says -81.752",
      # Only what matters is named: the capacity moved too little.
      { capacity_mw: "1150.4", reactor_type: "BWR" } => "human-verified reactor type is PWR; this source says BWR"
    }.each do |values, note|
      candidate = verify!(claim(**values))
      assert candidate.status_needs_review?, values.inspect
      assert_equal note, candidate.notes
    end
  end

  test "small steps add up: each is measured from the published value, not the last file's" do
    assert_equal "recommend_publish", verify!(claim(capacity_mw: "1150.6")).ai_recommendation
    assert verify!(claim(capacity_mw: "1151.2")).status_needs_review?
  end
end
