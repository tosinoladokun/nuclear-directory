class ReleaseData::Tools::GetCompany < ReleaseData::Tools::Base
  NAME = "get_company".freeze
  DESCRIPTION = "One company by slug: every field, its links to other companies and to plants (who owns, operates, supplies, funds, buys power), " \
    "and the public sources behind them (source_ids point into sources). A link reads from_slug -> type -> to_slug. A company with many " \
    "links shows the first 60: narrow them with link_type. Find slugs with search_companies.".freeze
  LINK_TYPES = %w[operates owns vendor_for offtakes_from supplies invests_in funds offtake_with subsidiary_of].freeze
  MAX_LINKS = 60
  MAX_SOURCES = 80

  def self.schema
    input_schema({
      slug: STRING.merge(description: "The company's slug, e.g. \"terrapower\"."),
      link_type: one_of(LINK_TYPES, "Show only links of this type, e.g. offtake_with for power deals with a whole fleet.")
    }, required: [ "slug" ])
  end

  def call(slug:, link_type: nil)
    company = release.companies[slug.to_s.strip] or raise ReleaseData::Tools::Refused, "No company with slug #{slug.to_s.first(80)}. Try search_companies."
    links = release.company_links(company["slug"]).select { |link| link_type.blank? || link["type"] == link_type }
    shown = links.first(MAX_LINKS).map { |link| link_of(link) }
    own = release.source_ids("companies", company["slug"])
    { company: company.merge("source_ids" => own), total_links: links.size, links: shown, **sourced(own + shown.flat_map { |link| link["source_ids"] }, max: MAX_SOURCES) }
  end

  private
    def link_of(link)
      from = named("companies", link["from_slug"])
      to = named(link["to_table"], link["to_slug"])
      link.slice("type", "from_slug", "to_table", "to_slug", "ownership_pct", "description", "started_on", "ended_on")
        .merge("from_name" => from["name"], "from_url" => from["url"], "to_name" => to["name"], "to_url" => to["url"],
          "source_ids" => release.source_ids("relationships", link["id"]))
    end
end
