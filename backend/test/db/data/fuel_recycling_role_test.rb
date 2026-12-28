require "test_helper"
load Rails.root.join("db/data/20261228050000_fuel_recycling_role.rb")

# Tosin, 27 Dec 2026: Recycling is the sixth fuel tag.
class FuelRecyclingRoleTest < ActiveSupport::TestCase
  def run_it = FuelRecyclingRole.new(reason: "deploy abc1234, PR #1").tap(&:up)

  setup { @fuel = Role.find_or_create_by!(key: "fuel") { |role| role.name = "Fuel" } }

  test "adds the role under fuel and changes no company; a rerun changes nothing" do
    assert_no_difference("OrganizationRole.count") { run_it }
    role = Role.find_by!(key: "fuel_recycling")
    assert_equal [ "Fuel recycling", @fuel ], [ role.name, role.parent ]
    assert_no_changes -> { Role.order(:id).map(&:attributes) } do
      assert(run_it.output.all? { |line| line.include?("already") })
    end
  end

  test "a company with it is on the tag's list and under Fuel and materials" do
    run_it
    company = Organization.create!(name: "Exodys Energy", verification_status: "verified", verified_by: "human:tosin")
    held = OrganizationRole.create!(organization: company, role: Role.find_by!(key: "fuel_recycling"), verification_status: "verified", verified_by: "human:tosin")
    page = Source.create!(url: "https://recycler.example/", source_kind: "web_page", crawl_status: "ok")
    Evidence.create!(subject: held, source: page, quote: "Exodys Energy recycles used nuclear fuel.", found_by: "human")

    assert_equal "fuel-recycling", Tag.for_role("fuel_recycling").key
    assert_includes Organization.where(id: Tag.find("fuel-recycling").organization_ids), company
    assert_includes DirectoryListing.new(category: "fuel").company_scope, company
  end
end
