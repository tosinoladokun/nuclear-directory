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

  def cite(subject, url)
    source = Source.find_or_create_by!(url:) { |new| new.source_kind = "web_page" }
    Evidence.create!(subject:, source:, quote: "It says so", found_by: "human")
  end

  test "ineligible-source: a fact quoted only from sources we never cite" do
    led = company("Led Co")
    cite(led, "https://www.linkedin.com/company/led")
    cite(led, "https://www.ans.org/pubs/buyersguide/led")
    cited = company("Cited Co")
    cite(cited, "https://www.linkedin.com/company/cited")
    cite(cited, "https://www.ans.org/news/article-1/cited")
    bare = company("Bare Co")
    guide = company("Guide Co")
    cite(guide, "https://supplier.example.com/buyersguide")
    lookalike = company("Lookalike Co")
    cite(lookalike, "https://notlinkedin.com/x")

    assert_equal [ led.id ], ids("ineligible-source", Organization) & [ led, cited, bare, guide, lookalike ].map(&:id), "no quote at all is no-quote's"
  end

  test "ineligible-source: a deal needs more than news; a supply link doesn't" do
    buyer, seller, funder = company("Buyer Co"), company("Seller Co"), company("Funder Co")
    news = "https://www.world-nuclear-news.org/articles/deal"
    deal = Relationship.create!(from_organization: buyer, to_organization: seller, relationship_type: "offtake_with", **VERIFIED)
    cite(deal, news)
    cite(deal, "https://www.linkedin.com/posts/deal")
    backed = Relationship.create!(from_organization: funder, to_organization: seller, relationship_type: "invests_in", **VERIFIED)
    cite(backed, news)
    cite(backed, "https://funder.example.com/press")
    supply = Relationship.create!(from_organization: seller, to_organization: buyer, relationship_type: "supplies", **VERIFIED)
    cite(supply, news)

    assert_equal [ deal.id ], ids("ineligible-source", Relationship) & [ deal, backed, supply ].map(&:id)
  end

  test "a role, a funding round and a deal term count on the company or link they belong to" do
    seller, buyer = company("Seller Co"), company("Buyer Co")
    [ seller, buyer ].each { |each| quote(each) }
    round = DealTerm.create!(link: seller, term_type: "funding_round", amount_usd: 5, **VERIFIED)
    deal = Relationship.create!(from_organization: buyer, to_organization: seller, relationship_type: "offtake_with", **VERIFIED)
    quote(deal)
    term = DealTerm.create!(link: deal, term_type: "offtake", capacity_mw: 5, **VERIFIED)

    assert_equal [ seller.id ], ids("no-quote") & [ seller.id, buyer.id ]
    assert_includes ids("no-quote", Relationship), deal.id

    [ round, term ].each { |each| cite(each, "https://www.world-nuclear-news.org/articles/round") }
    cite(role(buyer, quoted: false), "https://www.linkedin.com/company/buyer")
    assert_empty ids("no-quote") & [ seller.id, buyer.id ]
    assert_not_includes ids("no-quote", Relationship), deal.id
    assert_equal [ buyer.id, seller.id ].sort, (ids("ineligible-source") & [ seller.id, buyer.id ]).sort
    assert_includes ids("ineligible-source", Relationship), deal.id
  end

  test "a company with a quoted link and an unquoted role is only in the serious check" do
    mixed, other = company("Mixed Co"), company("Other Co")
    quote(Relationship.create!(from_organization: mixed, to_organization: other, relationship_type: "supplies", **VERIFIED))
    role(mixed, quoted: false)

    assert_includes ids("no-quote"), mixed.id
    assert_not_includes ids("quote-on-role-only"), mixed.id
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
