class ReleaseData::Tools::GetFacility < ReleaseData::Tools::Base
  NAME = "get_facility".freeze
  DESCRIPTION = "One plant, site or reactor by slug: every field, a site's units, the companies linked to it and its units (operates, owns with " \
    "ownership_pct, vendor_for, offtakes_from), and the public sources behind them (source_ids point into sources). Find slugs with list_facilities.".freeze
  MAX_LINKS = 100
  MAX_SOURCES = 100
  UNIT_FIELDS = %w[slug name status reactor_type capacity_mw url].freeze

  def self.schema = input_schema({ slug: STRING.merge(description: "The facility's slug, e.g. \"plant-vogtle\".") }, required: [ "slug" ])

  def call(slug:)
    facility = release.facilities[slug.to_s.strip] or raise ReleaseData::Tools::Refused, "No facility with slug #{slug.to_s.first(80)}. Try list_facilities."
    units = release.units_of(facility["slug"]).sort_by { |unit| unit["name"] }
    links = release.facility_links([ facility, *units ].map { |row| row["slug"] })
    shown = links.first(MAX_LINKS).map { |link| link_of(link) }
    own = release.source_ids("facilities", facility["slug"])
    rows = units.map { |unit| unit.slice(*UNIT_FIELDS).merge("source_ids" => release.source_ids("facilities", unit["slug"])) }
    {
      facility: facility.merge("source_ids" => own),
      units: rows,
      total_links: links.size,
      companies: shown,
      **sourced(own + (rows + shown).flat_map { |row| row["source_ids"] }, max: MAX_SOURCES)
    }
  end

  private
    def link_of(link)
      company = named("companies", link["from_slug"])
      link.slice("type", "ownership_pct", "description", "started_on", "ended_on")
        .merge("slug" => link["from_slug"], "name" => company["name"], "url" => company["url"], "facility_slug" => link["to_slug"],
          "source_ids" => release.source_ids("relationships", link["id"]))
    end
end
