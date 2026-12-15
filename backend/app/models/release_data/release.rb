# One release's tables, indexed by the keys the tools look things up by. The
# rows are the export's own (frozen), with its field names.
class ReleaseData::Release
  attr_reader :version, :released_on, :doi, :companies, :facilities

  def initialize(version:, released_on:, doi:, tables:)
    @version, @released_on, @doi = version, released_on, doi
    @companies = tables.fetch("companies").index_by { |row| row["slug"] }
    @facilities = tables.fetch("facilities").index_by { |row| row["slug"] }
    relationships = tables.fetch("relationships")
    @units = tables.fetch("facilities").select { |row| row["level"] == "unit" }.group_by { |row| row["site_slug"] }
    # A link's "from" is always a company; "to" a company or a facility.
    @links_from = relationships.group_by { |row| row["from_slug"] }
    @links_to = relationships.group_by { |row| [ row["to_table"], row["to_slug"] ] }
    @sources = tables.fetch("sources").index_by { |row| row["id"] }
    @evidence = tables.fetch("evidence").group_by { |row| [ row["fact_table"], row["fact_key"] ] }.transform_values { |rows| rows.map { |row| row["source_id"] } }
  end

  def units_of(slug) = @units.fetch(slug, [])

  # A company's links, both ways.
  def company_links(slug) = @links_from.fetch(slug, []) + @links_to.fetch([ "companies", slug ], [])

  # The companies' links to these facilities.
  def facility_links(slugs) = slugs.flat_map { |slug| @links_to.fetch([ "facilities", slug ], []) }

  # The ids of the sources behind one fact.
  def source_ids(table, key) = @evidence.fetch([ table, key ], []).uniq

  def sources(ids) = ids.uniq.filter_map { |id| @sources[id] }
end
