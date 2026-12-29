require "test_helper"
require_relative "../support/directory_builders"

# Which names each home page card shows (#362): a new set of companies each day (#1143), plants by their links.
class HomeCategoriesTest < ActiveSupport::TestCase
  include DirectoryBuilders

  DAY = Date.new(2026, 12, 29)

  def card(key, day: DAY) = HomeCategories.cards(day:).find { |c| c.category.key == key }
  def names(key, day: DAY) = card(key, day:).records.map(&:name)
  READY = { description: "Reactor developer.", website: "https://example.com" }.freeze
  def developers(count, label = "Ready", **attributes) = Array.new(count) { |n| cite!(company("#{label} #{n}", roles: [ @vendor ], **attributes)) }

  setup do
    @vendor = role("reactor_vendor")
    @plant = cite!(plant("Plant Vogtle", facility_type: "power_reactor", status: "operating"))
  end

  test "three new companies a day, the same all day, and everyone gets a turn before anyone comes back" do
    all = developers(8, **READY).map(&:name)
    days = (0...80).map { |n| names("reactor-developers", day: DAY + n) }

    assert_equal days.first, names("reactor-developers"), "the same set all day"
    days.each_cons(3) { |run| assert_equal all.sort, run.flatten.uniq.sort, "8 companies, 3 a day: all shown within any 3 days" }
    days.each_cons(2) { |today, tomorrow| assert_empty today & tomorrow }
    assert_operator days.map(&:sort).uniq.size, :>, 8, "not the same groups of three each round"
    assert_equal 8, card("reactor-developers").count
    assert card("reactor-developers").more?
  end

  test "the day turns at midnight Pacific" do
    travel_to(Time.utc(2026, 12, 30, 7, 59)) { assert_equal Date.new(2026, 12, 29), HomeCategories.today }
    travel_to(Time.utc(2026, 12, 30, 8, 0)) { assert_equal Date.new(2026, 12, 30), HomeCategories.today }
    travel_to(Time.utc(2026, 7, 1, 7, 0)) { assert_equal Date.new(2026, 7, 1), HomeCategories.today }
  end

  test "companies with a sourced description and a website come first; the others only fill a short card" do
    ready = developers(2, **READY).map(&:name)
    developers(2, "No website", description: "Reactor developer.")
    developers(2, "No description", website: "https://example.com")
    company("Unsourced Co", roles: [ @vendor ], **READY)
    10.times do |n|
      assert_equal ready, names("reactor-developers", day: DAY + n).first(2).sort, "day #{n}"
      assert_equal 3, names("reactor-developers", day: DAY + n).size
    end

    third = cite!(company("Third Co", roles: [ @vendor ], **READY))
    (10...20).each { |n| assert_equal [ *ready, third.name ].sort, names("reactor-developers", day: DAY + n).sort, "day #{n}" }
  end

  test "a company with news in the last 90 days takes turns too, without a description or a website; older or unapproved news doesn't count" do
    developers(2, **READY)
    news = ->(name, date, approved: true) do
      item = NewsItem.create!(url: "https://example.com/#{name.parameterize}", title: "News", published_on: date, **verification(true), verified_by: approved ? "human:test" : "agent:test")
      item.news_mentions.create!(subject: cite!(company(name, roles: [ @vendor ])))
    end
    news.("In The News", DAY - 90)
    news.("Old News", DAY - 91)
    news.("Unapproved News", DAY, approved: false)
    news.("Dated Tomorrow", DAY + 1)

    assert_equal [ "In The News", "Ready 0", "Ready 1" ], names("reactor-developers").sort
  end

  test "the day's set stays when a company becomes ready at noon; one unpublished is replaced" do
    developers(6, **READY)
    morning = names("reactor-developers")
    developers(3, "Late", **READY)
    assert_equal morning, names("reactor-developers"), "approvals during the day wait for tomorrow"
    assert_empty names("reactor-developers", day: DAY + 1) & morning, "the unseen go first"

    Organization.find_by!(name: morning.first).update_columns(verification_status: "unpublished")
    after = names("reactor-developers")
    assert_equal morning.drop(1), after.first(2)
    assert_equal 3, after.uniq.size
    assert_not_includes after, morning.first
  end

  test "a replacement taken from a later card is saved under its new one, and the later card finds another" do
    fuel = role("fuel")
    both = cite!(company("Both Co", roles: [ @vendor, fuel ], **READY))
    first = developers(3, **READY)
    HomePick.insert_all([ *first.map { |c| { shown_on: DAY, category: "reactor-developers", organization_id: c.id } }, { shown_on: DAY, category: "fuel", organization_id: both.id } ])
    4.times { |n| cite!(company("Fuel #{n}", roles: [ fuel ], **READY)) }
    assert_includes names("fuel"), "Both Co"

    first.first.update_columns(verification_status: "unpublished")
    assert_includes names("reactor-developers"), "Both Co"
    assert_equal "reactor-developers", HomePick.find_by!(shown_on: DAY, organization_id: both.id).category
    developers(1, "Late", **READY)
    assert_includes names("reactor-developers"), "Both Co", "a company approved later doesn't take its spot today"
    assert_equal 3, names("fuel").uniq.size
    assert_not_includes names("fuel"), "Both Co"
  end

  test "a company shown under one category waits its turn under its others too" do
    fuel = role("fuel")
    cite!(company("Kairos Power", roles: [ @vendor, fuel ], **READY))
    developers(5, **READY)
    8.times { |n| cite!(company("Fuel #{n}", roles: [ fuel ], **READY)) }
    days = (0...30).map { |n| HomeCategories.cards(day: DAY + n).reject { |c| c.category.plants }.flat_map { |c| c.records.map(&:name) } }

    assert(days.all? { |all| all.size == 6 && all.uniq.size == 6 })
    days.each_cons(2) { |today, tomorrow| assert_not((today & tomorrow).include?("Kairos Power")) }
  end

  test "a company shows on one card only: a later card skips it and another fills the spot, counts unchanged" do
    fuel = role("fuel")
    cite!(company("Kairos Power", roles: [ @vendor, fuel ]))
    others = %w[Centrus Orano Urenco].each { |name| cite!(company(name, roles: [ fuel ])) }

    10.times do |n|
      assert_equal [ "Kairos Power" ], names("reactor-developers", day: DAY + n)
      assert_equal others, names("fuel", day: DAY + n).sort, "Kairos already shows under Developers, an earlier card"
    end
    assert_equal 4, card("fuel").count, "the count is still the category's real total"
    assert card("fuel").more?
  end

  test "no company name repeats across the cards, and a card with none left keeps its count" do
    fuel = role("fuel")
    %w[Alpha Beta].each { |name| cite!(company(name, roles: [ @vendor, fuel ])) }
    shown = HomeCategories.cards.reject { |c| c.category.plants }.flat_map { |c| c.records.map(&:id) }

    assert_equal shown.uniq, shown
    assert_empty card("fuel").records, "both fuel companies already show under Developers"
    assert_equal 2, card("fuel").count
  end

  test "Plants and sites is the last card, ranked by sourced links" do
    cite!(company("Kairos Power", roles: [ @vendor ]))
    quiet = cite!(plant("Quiet Plant"))
    busy = cite!(plant("Busy Plant"))
    2.times { |i| cite!(link(cite!(company("Owner #{i}")), "owns", busy)) }

    assert_equal "plants", HomeCategories.cards.last.category.key
    assert_equal [ "Busy Plant", "Plant Vogtle", "Quiet Plant" ], names("plants")
    assert_not_includes HomeCategories.cards.map { |c| c.category.key }, "components", "an empty bucket has no card"
    assert_equal "Quiet Plant", quiet.name
  end

  test "only records with a public page" do
    cite!(company("Pending Co", roles: [ @vendor ], verified: false))
    plant("Hidden Site", verified: false)
    cite!(company("Kairos Power", roles: [ @vendor ]))

    assert_equal [ "Kairos Power" ], names("reactor-developers")
    assert_not_includes names("plants"), "Hidden Site"
    assert_not card("reactor-developers").more?
  end

  test "browse: every category with companies, in the cards' order, Plants and sites last, with real counts (#909)" do
    cite!(company("Kairos Power", roles: [ @vendor ]))
    cite!(company("Oklo", roles: [ @vendor ]))
    cite!(company("Centrus", roles: [ role("fuel") ]))

    browse = HomeCategories.browse
    assert_equal %w[reactor-developers fuel plants], browse.map { |row| row.category.key }
    assert_equal [ 2, 1, 1 ], browse.map(&:count)
    assert_equal HomeCategories.cards.map { |card| [ card.category.key, card.count ] }, browse.map { |row| [ row.category.key, row.count ] },
      "Browse and the cards agree"
  end

  test "browse keeps Plants and sites last even with none published, as the cards do (#917 review)" do
    Facility.delete_all
    cite!(company("Oklo", roles: [ @vendor ]))

    assert_equal [ [ "reactor-developers", 1 ], [ "plants", 0 ] ], HomeCategories.browse.map { |row| [ row.category.key, row.count ] }
    assert_equal HomeCategories.cards.map { |card| card.category.key }, HomeCategories.browse.map { |row| row.category.key }
  end
end
