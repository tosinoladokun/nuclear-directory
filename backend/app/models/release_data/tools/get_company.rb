class ReleaseData::Tools::GetCompany < ReleaseData::Tools::Base
  NAME = "get_company".freeze
  TITLE = "Get a company".freeze
  DESCRIPTION = "One company by slug: every field, its links to other companies and to plants (who owns, operates, supplies, funds, buys power), " \
    "and the public sources behind them (source_ids point into sources). A link reads from_slug -> type -> to_slug. Links come 20 at a " \
    "time: when there are more, next_offset says where to go on, and link_type narrows them. Find slugs with search_companies.".freeze
  LINK_TYPES = %w[operates owns vendor_for offtakes_from supplies invests_in funds offtake_with subsidiary_of co_owns].freeze
  PAGE = 20

  def self.schema
    input_schema({
      slug: STRING.merge(description: "The company's slug, e.g. \"terrapower\"."),
      link_type: one_of(LINK_TYPES, "Show only links of this type, e.g. offtake_with for power deals with a whole fleet."),
      offset: { type: "integer", minimum: 0, description: "Links to skip, from next_offset of the last answer (default 0)." }
    }, required: [ "slug" ])
  end

  def call(slug:, link_type: nil, offset: nil)
    company = release.companies[slug.to_s.strip] or raise ReleaseData::Tools::Refused, "No company with slug #{slug.to_s.first(80)}. Try search_companies."
    links = release.company_links(company["slug"]).select { |link| link_type.blank? || link["type"] == link_type }
    from = offset.to_i.clamp(0..)
    shown = links.drop(from).first(PAGE).map { |link| link_of(link) }
    record = cited("companies", company)
    more = from + shown.size
    { company: record, total_links: links.size, next_offset: (more if more < links.size), links: shown,
      **sourced(record["source_ids"] + shown.flat_map { |link| link["source_ids"] }) }.compact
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
