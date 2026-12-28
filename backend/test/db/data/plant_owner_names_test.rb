require "test_helper"
load Rails.root.join("db/data/20261228090000_plant_owner_names.rb")

# Nine plant owners take the name people know instead of EIA-860's spelling.
class PlantOwnerNamesTest < ActionDispatch::IntegrationTest
  BY = "human:tosin"

  setup do
    Organization.where(id: PlantOwnerNames::COMPANIES.map(&:first)).destroy_all
    @companies = PlantOwnerNames::COMPANIES.to_h do |id, from, *|
      [ id, Organization.create!(id:, name: from, verification_status: "verified", verified_by: BY).tap { |org| org.aliases.create!(alias: from) } ]
    end
  end

  def said = PlantOwnerNames.new(reason: "deploy abc1234, PR #1").tap(&:up).output.join("\n")

  test "renames all nine; the old spelling still finds each, and it stays published by Tosin" do
    assert_includes said, "Renamed 9 of 9"

    PlantOwnerNames::COMPANIES.each do |id, from, to, _|
      company = @companies[id].reload
      assert_equal [ to, to.parameterize, "verified", BY ], company.values_at(:name, :slug, :verification_status, :verified_by)
      [ from, to ].each { |name| assert_equal id, OrganizationAlias.find_by(normalized_alias: OrganizationAlias.normalize(name))&.organization_id, name }
    end
    assert_no_difference("VerificationEvent.count") { assert_includes said, "Renamed 0 of 9", "a rerun changes nothing" }
  end

  test "the old page address redirects to the new one" do
    old = @companies[365].slug
    said

    get company_path(old)
    assert_redirected_to company_path("santee-cooper")
  end

  test "a company that already has the new name, at another address and with no alias, is found too" do
    other = Organization.create!(name: "Santee Cooper", slug: "scpsa").tap { |org| org.aliases.destroy_all }

    assert_includes said, "Skipped 365 (South Carolina Public Service Authority): Santee Cooper (#{other.id}) already has the name"
    assert_equal "South Carolina Public Service Authority", @companies[365].reload.name
  end

  test "a company renamed since, unpublished, missing, or whose new name another has is left and said" do
    @companies[365].update_columns(name: "Santee")
    @companies[361].update_columns(verification_status: "unpublished")
    @companies[362].destroy!
    Organization.create!(name: "Piedmont Power").aliases.create!(alias: "Piedmont Municipal Power Agency")

    output = said

    assert_includes output, "Renamed 5 of 9"
    assert_includes output, "Skipped 365 (South Carolina Public Service Authority): it is now named Santee"
    assert_includes output, "Skipped 361 (Massachusetts Mun Wholes Electric Co): it is unpublished, not published"
    assert_includes output, "Skipped 362 (North Carolina El Member Corp): no company has this id"
    assert_match(/Skipped 338 .*Piedmont Power \(\d+\) already has the name/, output)
    assert_equal "Piedmont Municipal Power Agny", @companies[338].reload.name
  end
end
