# The home page's category cards (#362): each bucket, then Plants and sites,
# with its count and the three names it shows.
#
#   HomeCategories.cards # => [HomeCategories::Card, ...]
#
# Which three: a new set of companies each day (#1143; Tosin, 28 Dec), the
# same for every visitor that day; HomePick says who and whose turn it is.
# The day turns at midnight Pacific. Plants and sites doesn't take turns: it
# names the three with the most published, sourced links, ties by name. Only
# records with a public page. Never paid placement.
#
# A company shows on one card only (Tosin, 18 Oct): cards fill in display
# order, and each skips the companies an earlier card shows, so another takes
# the spot. The count stays the category's real total.
class HomeCategories
  SHOWN = 3
  ZONE = "America/Los_Angeles"

  # records: Organizations or Facilities (sites), in order.
  Card = Data.define(:category, :count, :records) do
    def more? = count > records.size
  end

  def self.cards(day: today) = new(day:).cards

  # The day the companies are picked for; part of the cards' cache key.
  def self.today = Time.current.in_time_zone(ZONE).to_date

  def initialize(day: self.class.today) = @day = day

  # The search box's Browse list (#909): the same list as the cards, each
  # category with companies, then Plants and sites always last, with its
  # count. Built once per data version, as the cards are.
  Browse = Data.define(:category, :count)
  # Longer names than this drop to 13px on phones, and to their short name under 360px (Design's measures, #917).
  BROWSE_NAME_FITS = 25
  def self.browse
    counts = Rails.cache.fetch([ "home-browse/v1", DataVersion.current ]) { DirectoryListing.category_counts.transform_values(&:to_i) }
    buckets = Category.buckets.select { |category| counts[category.key].to_i.positive? }
    (buckets + [ Category.find("plants") ]).map { |category| Browse.new(category:, count: counts[category.key].to_i) }
  end

  def cards = HomePick.one_at_a_time { build }

  # skip: ids of companies an earlier card already shows.
  def top(category, skip: [])
    category.plants ? top_plants : top_companies(category, skip)
  end

  private
    def build
      counts = DirectoryListing.category_counts
      buckets = Category.buckets.select { |category| counts[category.key].to_i.positive? }
      shown = []
      (buckets + [ Category.find("plants") ]).map do |category|
        records = top(category, skip: shown)
        shown.concat(records.map(&:id)) unless category.plants
        Card.new(category:, count: counts[category.key].to_i, records:)
      end
    end

    def top_companies(category, skip)
      ids = HomePick.for(category, day: @day, skip:)
      Organization.where(id: ids).in_order_of(:id, ids).to_a
    end

    def top_plants
      DirectoryListing.new.public_sites.select("facilities.*", "(#{plant_links_sql}) AS home_score")
        .order(Arel.sql("home_score DESC"), :name).limit(SHOWN).to_a
    end

    def sourced_ids(facts) = facts.where(id: Evidence.where(subject_type: facts.model.name).select(:subject_id)).select(:id).to_sql

    # Links to the site or any of its units.
    def plant_links_sql
      <<~SQL.squish
        SELECT COUNT(*) FROM facility_relationships fr WHERE fr.id IN (#{sourced_ids(FacilityRelationship.published)})
          AND fr.facility_id IN (SELECT u.id FROM facilities u WHERE u.id = facilities.id OR u.parent_id = facilities.id)
      SQL
    end
end
