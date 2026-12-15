class ReleaseData::Tools::GetSummary < ReleaseData::Tools::Base
  NAME = "get_summary".freeze
  TITLE = "Get counts".freeze
  DESCRIPTION = "Counts by one grouping. bucket counts companies per industry group (a company can be in several). state, status and " \
    "facility_type count sites of every kind (power plants, research reactors, fuel sites, mines); reactor_type counts reactors of every status. operating_capacity_mw is net summer MW (EIA-860M) of operating reactors " \
    "and one-record plants; it is left out where none is stated. Counts are those of the release named in the answer: give them with its version and date.".freeze
  GROUPS = %w[state status reactor_type facility_type bucket].freeze
  NOT_STATED = "not stated".freeze

  def self.schema = input_schema({ group_by: one_of(GROUPS, "What to count by.") }, required: [ "group_by" ])

  def call(group_by:)
    raise ReleaseData::Tools::Refused, "group_by is one of #{GROUPS.join(', ')}." unless GROUPS.include?(group_by)

    { group_by:, groups: group_by == "bucket" ? buckets : facilities(group_by) }
  end

  private
    def buckets
      release.companies.values.flat_map { |company| Array(company["buckets"]) }.tally.sort_by { |key, count| [ -count, key ] }
        .map { |key, count| { key:, companies: count } }
    end

    # Capacity is summed over the records that hold their own: units, and sites
    # with no units (a site with units repeats their total).
    def facilities(field)
      all = release.facilities.values
      leaves = all.select { |row| row["level"] == "unit" || release.units_of(row["slug"]).empty? }
      counted = field == "reactor_type" ? leaves.select { |row| row["facility_type"].to_s.end_with?("_reactor") } : all.select { |row| row["level"] == "site" }
      counts = counted.group_by { |row| row[field] || NOT_STATED }.transform_values(&:size)
      capacity = leaves.select { |row| row["status"] == "operating" && row["capacity_mw"] }.group_by { |row| row[field] || NOT_STATED }
        .transform_values { |rows| rows.sum { |row| BigDecimal(row["capacity_mw"].to_s) }.round(1).to_f }
      noun = field == "reactor_type" ? :reactors : :sites
      (counts.keys | capacity.keys).sort_by { |key| [ -counts.fetch(key, 0), key ] }
        .map { |key| { key:, noun => counts.fetch(key, 0), operating_capacity_mw: capacity[key] }.compact }
    end
end
