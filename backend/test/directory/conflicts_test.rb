require "test_helper"

# Records that can't all be right (#277): each check with a case it flags and one it leaves alone.
class Directory::ConflictsTest < ActiveSupport::TestCase
  VERIFIED = { verification_status: "verified", verified_by: "human:tosin" }.freeze

  def ids(key, model) = Directory::Checks.find(key).ids(model)
  def company(name, **values) = Organization.create!(name:, **VERIFIED, **values)
  def site(name, **values) = Facility.create!(name:, **VERIFIED, **values)

  def quote(subject, url, text: "It says so")
    source = Source.find_or_create_by!(url:) { |new| new.source_kind = "web_page" }
    Evidence.create!(subject:, source:, quote: text, found_by: "human")
  end

  test "ineligible-source: a fact quoted only from sources we never cite" do
    led = company("Led Co")
    quote(led, "https://www.linkedin.com/company/led")
    quote(led, "https://www.ans.org/pubs/buyersguide/led")
    cited = company("Cited Co")
    quote(cited, "https://www.linkedin.com/company/cited")
    quote(cited, "https://www.ans.org/news/article-1/cited")
    bare = company("Bare Co")
    lookalike = company("Lookalike Co")
    quote(lookalike, "https://notlinkedin.com/x")

    assert_equal [ led.id ], ids("ineligible-source", Organization) & [ led, cited, bare, lookalike ].map(&:id), "no quote at all is no-quote's"
  end

  test "ineligible-source: a deal needs more than news; a supply link doesn't" do
    buyer, seller, funder = company("Buyer Co"), company("Seller Co"), company("Funder Co")
    news = "https://www.world-nuclear-news.org/articles/deal"
    deal = Relationship.create!(from_organization: buyer, to_organization: seller, relationship_type: "offtake_with", **VERIFIED)
    quote(deal, news)
    quote(deal, "https://www.linkedin.com/posts/deal")
    backed = Relationship.create!(from_organization: funder, to_organization: seller, relationship_type: "invests_in", **VERIFIED)
    quote(backed, news)
    quote(backed, "https://funder.example.com/press")
    supply = Relationship.create!(from_organization: seller, to_organization: buyer, relationship_type: "supplies", **VERIFIED)
    quote(supply, news)

    assert_equal [ deal.id ], ids("ineligible-source", Relationship) & [ deal, backed, supply ].map(&:id)
  end

  test "ownership-over-100: current owners only" do
    old, new, half = company("Old Owner"), company("New Owner"), company("Half Owner")
    sold, over = site("Sold Plant"), site("Over Plant")
    owns = ->(owner, plant, pct, **dates) { FacilityRelationship.create!(organization: owner, facility: plant, relationship_type: "owns", ownership_pct: pct, **VERIFIED, **dates) }
    owns.(old, sold, 100, ended_on: Date.current)
    owns.(new, sold, 100, started_on: Date.current)
    owns.(old, over, 60)
    owns.(half, over, 40.01)

    assert_equal [ over.id ], ids("ownership-over-100", Facility) & [ sold.id, over.id ]
  end

  test "duplicate-site: within 50 meters, live sites only" do
    a = site("Place A", latitude: 41.0, longitude: -88.0)
    b = site("Place B", latitude: 41.0003, longitude: -88.0003)
    c = site("Place C", latitude: 41.001, longitude: -88.0)
    unit = site("Place A 1", latitude: 41.0, longitude: -88.0, parent: a)
    removed = Facility.create!(name: "Place D", latitude: 41.001, longitude: -88.0, verification_status: "rejected", verified_by: "human:tosin")

    assert_equal [ a.id, b.id ], (ids("duplicate-site", Facility) & [ a, b, c, unit, removed ].map(&:id)).sort
  end

  test "duplicate-company: names EIA and NRC shorten, legal words and websites" do
    pairs = [ [ "Northern States Power Company – Minnesota", "Northern States Power Co - Minnesota" ],
      [ "Wolf Creek Nuclear Operating Corp.", "Wolf Creek Nuclear Optg Corp" ],
      [ "Seminole Electric Cooperative", "Seminole Elec Co-op - (FL)" ] ].map { |names| names.map { |name| company(name) } }
    web = [ company("Alpha Fuel", website: "https://www.alphafuel.com", domain: "alphafuel.com"), company("Beta Isotopes", website: "https://alphafuel.com/") ]
    paged = company("Alpha Division", website: "https://alphafuel.com/division")
    child = company("Alpha Child", website: "https://parent.example.com")
    parent = company("Epsilon Parent", website: "https://parent.example.com")
    Relationship.create!(from_organization: child, to_organization: parent, relationship_type: "subsidiary_of", **VERIFIED)
    apart = [ company("Northern States Power Co - Wisconsin"), company("Gamma Power"), company("Gamma Nuclear") ]
    pending = Organization.create!(name: "Gamma Power Company")

    everyone = [ *pairs.flatten, *web, *apart, paged, child, parent, pending ].map(&:id)
    assert_equal [ *pairs.flatten, *web ].map(&:id).sort, (ids("duplicate-company", Organization) & everyone).sort
  end

  test "possible-duplicate: named as part of another company, until a link says how" do
    brand = company("Delta Energy")
    entity, child, other = company("Delta Energy Progress - (NC)"), company("Delta Energy Carolinas"), company("Deltane")
    Relationship.create!(from_organization: child, to_organization: brand, relationship_type: "subsidiary_of", **VERIFIED)

    southern, edison = company("Southern Company"), company("Southern California Edison")

    assert_equal [ entity.id ], ids("possible-duplicate", Organization) & [ brand, entity, child, other, southern, edison ].map(&:id)
  end

  test "state-mismatch: a unit against its site" do
    plant = site("Border Plant", state: "NJ")
    wrong, right, blank = site("Border 1", state: "DE", parent: plant), site("Border 2", state: "NJ", parent: plant), site("Border 3", parent: plant)

    assert_equal [ wrong.id ], ids("state-mismatch", Facility) & [ plant, wrong, right, blank ].map(&:id)
  end

  test "idle-all-year: 0% on every day of the year, for a reactor marked operating" do
    year = (0...365).map { |ago| (Date.new(2026, 12, 28) - ago).strftime("%m/%d/%Y 12:00:00 AM") }
    units = {
      "Idle 1" => ->(_) { 0 }, "Harris 1" => ->(_) { 0 }, "Refuel 1" => ->(ago) { ago < 40 ? 0 : 100 },
      "Stopped 1" => ->(_) { 0 }, "Short 1" => ->(ago) { 0 if ago < 100 }, "Odd 1" => ->(ago) { ago == 5 ? "" : 0 }
    }
    lines = units.flat_map { |unit, power| year.each_with_index.filter_map { |day, ago| (value = power.(ago)) && "#{day}|#{unit}|#{value}" } }
    Source.create!(url: "https://www.nrc.gov/status.txt", source_kind: "nrc_power_status", content_text: [ "ReportDt|Unit|Power", *lines ].join("\r\n"), content_sha256: "a", fetched_at: Time.current)
    reactors = [ "Idle 1", "Shearon Harris 1", "Refuel 1", "Short 1", "Odd 1" ].each_with_index
      .map { |name, index| site(name, status: "operating", nrc_docket: "0500090#{index}") }
    stopped = site("Stopped 1", status: "not_operating", nrc_docket: "05000909")

    assert_equal reactors.first(2).map(&:id), (ids("idle-all-year", Facility) & [ *reactors, stopped ].map(&:id)).sort
  end

  test "idle-all-year: nothing when NRC's report was never read" do
    unit = site("Unread 1", status: "operating", nrc_docket: "05000910")

    assert_not_includes ids("idle-all-year", Facility), unit.id
  end
end
