require "test_helper"
load Rails.root.join("db/data/20261228080000_close_mistaken_no_longer_listed.rb")

# The four St. Lucie owners flagged as "No longer in EIA-860" while EIA's stored file still had their rows.
class CloseMistakenNoLongerListedTest < ActiveSupport::TestCase
  ROWS = %w[one two three four].map { |name| "6045,St Lucie,FL,2,J,#{name}" }.freeze

  setup do
    @source = Source.create!(url: "https://www.eia.gov/electricity/data/eia860/xls/eia8602025.zip#owners", source_kind: "eia_owners",
      crawl_status: "ok", content_text: "header\n#{ROWS.join("\n")}")
    @link = FacilityRelationship.create!(organization: Organization.create!(name: "Mistaken Flag Owner"),
      facility: Facility.create!(name: "Mistaken Flag Plant 2", facility_type: "power_reactor"), relationship_type: "owns",
      verification_status: "verified", verified_by: "human:tosin")
    @flags = CloseMistakenNoLongerListed::FLAGS.zip(ROWS).map do |id, quote|
      @source.candidates.create!(id:, kind: "facility_relationship", payload: { "organization" => { "name" => quote.split(",").last } }, quote:,
        status: "needs_review", review_origin: "dropped", subject: @link)
    end
  end

  def said = CloseMistakenNoLongerListed.new(reason: "deploy abc1234, PR #1").tap(&:up).output.join("\n")

  test "closes the four with a note, and leaves the approved link as it is" do
    before = @link.reload.attributes

    assert_no_difference "VerificationEvent.count" do
      assert_includes said, "Closed 4 of 4"
    end

    assert_equal [ "rejected" ], @flags.map { |flag| flag.reload.status }.uniq
    assert_equal "Flagged by mistake: EIA's file still lists this owner (deploy abc1234, PR #1)", @flags.first.notes
    assert_equal before, @link.reload.attributes
    assert_includes said, "Closed 0 of 4", "a rerun changes nothing"
  end

  test "one already decided, one whose row has gone, one that is another claim and one missing are left and said" do
    decided, gone, other, missing = @flags
    decided.update!(status: "merged", notes: "Kept")
    gone.update!(quote: "6045,St Lucie,FL,2,J,nobody")
    other.update!(review_origin: "match")
    missing.destroy!

    output = said

    assert_includes output, "Closed 0 of 4"
    assert_equal %w[merged needs_review needs_review], [ decided, gone, other ].map { |flag| flag.reload.status }
    assert_equal 4, output.scan("Skipped claim").size
  end
end
