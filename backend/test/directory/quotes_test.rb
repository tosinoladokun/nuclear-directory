require "test_helper"

# Which companies have no quote behind them (Data Quality, 28 Dec, #277).
class Directory::QuotesTest < ActiveSupport::TestCase
  VERIFIED = { verification_status: "verified", verified_by: "human:tosin" }.freeze

  setup { @source = Source.create!(url: "https://www.example.com/a", source_kind: "web_page") }

  def ids(key, model = Organization) = Directory::Checks.find(key).ids(model)
  def company(name, **values) = Organization.create!(name:, **VERIFIED, **values)
  def quote(subject, text = "It says so") = Evidence.create!(subject:, source: @source, quote: text, found_by: "human")

  def role(company, quoted: true, **values)
    kind = Role.find_or_create_by!(key: "components") { |new| new.name = "Components" }
    OrganizationRole.create!(organization: company, role: kind, **VERIFIED, **values).tap { |fact| quote(fact) if quoted }
  end

  test "a quoted role, technology or link and no description is the lower check" do
    by_role, by_technology, by_link, by_plant = %w[Role Technology Link Plant].map { |name| company("By #{name}") }
    role(by_role)
    fission = Technology.find_or_create_by!(key: "fission") { |new| new.name = "Fission" }
    quote(OrganizationTechnology.create!(organization: by_technology, technology: fission, **VERIFIED))
    quote(Relationship.create!(from_organization: by_role, to_organization: by_link, relationship_type: "supplies", **VERIFIED))
    plant = Facility.create!(name: "A Plant", **VERIFIED)
    quote(FacilityRelationship.create!(organization: by_plant, facility: plant, relationship_type: "operates", **VERIFIED))
    companies = [ by_role, by_technology, by_link, by_plant ].map(&:id)

    assert_equal companies.sort, (ids("quote-on-role-only") & companies).sort
    assert_empty ids("no-quote") & companies
  end

  test "nothing quoted, a description with no quote, or an unquoted role stays the most serious" do
    bare = company("Bare Co")
    described = company("Described Co", description: "Makes valves for reactors.")
    role(described)
    pending = company("Pending Role Co")
    role(pending, verification_status: "pending", verified_by: nil)
    unquoted_role = company("Unquoted Role Co", description: "Makes pumps for reactors.")
    quote(unquoted_role)
    role(unquoted_role, quoted: false)
    fine = company("Fine Co", description: "Makes seals for reactors.")
    quote(fine)
    role(fine)
    serious = [ bare, described, pending, unquoted_role ].map(&:id)

    assert_equal serious, (ids("no-quote") & [ *serious, fine.id ]).sort
    assert_empty ids("quote-on-role-only") & [ *serious, fine.id ]
  end

  test "a link needs its own quote, whatever its companies have" do
    a, b = company("A Co"), company("B Co")
    [ a, b ].each { |each| quote(each) }
    link = Relationship.create!(from_organization: a, to_organization: b, relationship_type: "supplies", **VERIFIED)

    assert_includes ids("no-quote", Relationship), link.id
  end
end
