# A company the home page's cards named on a day (#1143), under one category.
# Two jobs: the day's set stays put once picked, even when a fact changes at
# noon, and a company that was on lately waits until the others have had a turn.
#
#   HomePick.for(Category.find("fuel"), day: Date.current, skip: [12]) # => [40, 7, 31], organization ids
#
# Who takes turns (Tosin, 28 Dec): a sourced description and a website, or an
# approved news item from the last NEWS_DAYS days. Longest unseen first, new
# ones before them, ties shuffled. The category's other companies only fill
# a card that would be short.
class HomePick < ApplicationRecord
  belongs_to :organization

  NEWS_DAYS = 90

  # One build of the cards at a time: two at once would each read no picks yet, and save different sets for the day.
  def self.one_at_a_time
    transaction do
      connection.execute("SELECT pg_advisory_xact_lock(hashtext('home_picks'))")
      yield
    end
  end

  # skip: ids an earlier card shows today.
  def self.for(category, day:, limit: HomeCategories::SHOWN, skip: [])
    picked = where(shown_on: day, category: category.key).order(:id).pluck(:organization_id)
    companies = Organization.published.where(id: Bucket.organization_ids(category)).where.not(id: skip)
    ids = picked & companies.where(id: picked).ids
    return ids.first(limit) if ids.size >= limit

    added = in_turn(companies.where.not(id: ids), day).limit(limit - ids.size).ids
    # One a later card had today moves here, and that card finds another.
    upsert_all(added.map { |id| { shown_on: day, category: category.key, organization_id: id } }, unique_by: %i[shown_on organization_id]) if added.any?
    ids + added
  end

  def self.in_turn(companies, day)
    ready = Organization.where(id: described).or(Organization.where(id: in_the_news(day))).select(:id)
    last_on = where("home_picks.organization_id = organizations.id").select("MAX(home_picks.shown_on)")
    companies.order(Arel.sql("organizations.id IN (#{ready.to_sql}) DESC"), Arel.sql("(#{last_on.to_sql}) ASC NULLS FIRST"),
      Arel.sql("md5(organizations.id || ' #{day.iso8601}')"), :id)
  end

  # As the company page shows them: the record's own evidence backs both.
  def self.described
    Organization.where.not(description: [ nil, "" ]).where.not(website: [ nil, "" ])
      .where(id: Evidence.where(subject_type: "Organization").select(:subject_id)).select(:id)
  end

  # What "Latest" on the company page shows, if recent.
  def self.in_the_news(day)
    NewsMention.where(subject_type: "Organization", news_item_id: NewsItem.published.where(published_on: (day - NEWS_DAYS)..day).select(:id)).select(:subject_id)
  end
  private_class_method :in_turn, :described, :in_the_news
end
