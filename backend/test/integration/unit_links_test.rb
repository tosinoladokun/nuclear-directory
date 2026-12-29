require "test_helper"
require_relative "../support/directory_builders"

# A link that means one reactor unit opens its plant's page at that unit's row (#136): a company page's plant rows, and
# the search results (/search and the full results page). The browser's own index is covered in instant_index_test.
class UnitLinksTest < ActionDispatch::IntegrationTest
  include DirectoryBuilders

  setup do
    @site = cite!(plant("Browns Ferry", facility_type: "power_reactor", status: "operating", city: "Athens", state: "AL"))
    @one = cite!(plant("Browns Ferry 1", parent: @site, status: "operating"))
    @two = cite!(plant("Browns Ferry 2", parent: @site, status: "operating"))
    @company = cite!(company("Unit Fuel Company"))
  end

  def row = "/plants/#{@site.slug}#unit-#{@two.slug}"

  test "a company's link to a unit goes to its row, which the plant page has; a link to the plant goes to the top" do
    cite!(link(@company, "operates", @two))
    cite!(link(@company, "owns", @site))
    get company_path(slug: @company.slug)
    assert_select "#plants a[href='#{row}'][data-turbo=false]", text: "Browns Ferry, Browns Ferry 2"
    assert_select "#plants a[href='/plants/#{@site.slug}']:not([data-turbo])", text: "Browns Ferry"
    get plant_path(slug: @site.slug)
    assert_select "tr#unit-#{@two.slug}", 1
  end

  test "a unit with no source isn't on the plant page, so its link goes to the top" do
    @two.evidence.destroy_all
    cite!(link(@company, "operates", @two))
    get company_path(slug: @company.slug)
    assert_select "#plants a[href='/plants/#{@site.slug}']", text: "Browns Ferry, Browns Ferry 2"
  end

  test "a search for one unit, by name or alias, opens its row in instant and full results" do
    @two.aliases.create!(alias: "BFN-2")
    [ "browns ferry 2", "BFN-2" ].each do |q|
      get search_path(q:)
      assert_select "a.nd-instant__row[href='#{row}'][data-turbo=false]", 1, "instant: #{q}"
      get companies_path(q:)
      assert_select ".nd-lines a[href='#{row}'][data-turbo=false]", 1, "full results: #{q}"
    end
    get companies_path(category: "plants", q: "browns ferry 2")
    assert_select ".nd-lines a[href='#{row}'][data-turbo=false]", 1
  end

  test "the word unit before the number changes nothing, and a plant name covering several units doesn't hide one of them" do
    vogtle = cite!(plant("Plant Vogtle", facility_type: "power_reactor", status: "operating"))
    vogtle.aliases.create!(alias: "Plant Vogtle Units 3 & 4")
    three, _ = %w[3 4].map { |n| cite!(plant("Vogtle #{n}", parent: vogtle, status: "operating")) }
    cases = { "browns ferry unit 2" => row, "Browns Ferry Unit-2" => row, "vogtle 3" => "/plants/#{vogtle.slug}#unit-#{three.slug}",
      "vogtle unit 3" => "/plants/#{vogtle.slug}#unit-#{three.slug}", "vogtle units 3" => "/plants/#{vogtle.slug}#unit-#{three.slug}",
      "vogtle units 3 & 4" => "/plants/#{vogtle.slug}" }
    cases.each do |q, href|
      [ search_path(q:), companies_path(q:) ].each do |path|
        get path
        assert_select "a[href='#{href}']", 1, path
        assert_no_match(/No exact match/, response.body, path)
      end
    end
  end

  test "a search for the plant, or one that fits several units, goes to the top of the page" do
    [ "browns ferry", "browns" ].each do |q|
      get search_path(q:)
      assert_select "a.nd-instant__row[href='/plants/#{@site.slug}']:not([data-turbo])", 1, q
    end
    @site.update!(name: "Tennessee River Station")
    get search_path(q: "browns ferry")
    assert_select "a.nd-instant__row[href='/plants/#{@site.slug}']", 1, "both units match, so neither is picked"
  end

  test "a number in the search matches whole: 1 is Unit 1, never Unit 10" do
    ten = cite!(plant("Browns Ferry 10", parent: @site, status: "operating"))
    ten.aliases.create!(alias: "BFN-10")
    @one.aliases.create!(alias: "BFN-1")
    [ "browns ferry 1", "BFN-1" ].each do |q|
      [ search_path(q:), companies_path(q:) ].each do |path|
        get path
        assert_select "a[href='/plants/#{@site.slug}#unit-#{@one.slug}']", 1, path
      end
    end
    @one.evidence.destroy_all
    get search_path(q: "browns ferry 1")
    assert_select "a[href='/plants/#{@site.slug}']", 1, "Unit 1 isn't on the page, so the top, not Unit 10"
  end

  test "a name the plant itself goes by opens the top, even when a unit has it too" do
    @site.aliases.create!(alias: "Wheeler Unit 2")
    @two.update!(name: "Wheeler Unit 2")
    get search_path(q: "wheeler unit 2")
    assert_select "a[href='/plants/#{@site.slug}']", 1
  end

  test "each unit's source mark has the date it was last checked" do
    @two.update_columns(verified_at: Time.zone.local(2026, 11, 3, 12))
    get plant_path(slug: @site.slug)
    assert_select "tr#unit-#{@two.slug} .nd-mark[data-checked]", 1 do |(mark)|
      assert_match(/2026/, mark["data-checked"])
    end
  end
end
