# The nightly check of the whole directory (#277): every audited check in docs/DATA.md section 6, run on the records
# visitors see, one row a night (DataAuditJob). The checks are Directory::Checks' own tags, so a count here is the
# count the Live screen's filters show. It only looks: nothing is changed or taken off.
#
#   DataAudit.look       # => tonight's, unsaved: counts and found
#   DataAudit.record!    # keeps it as today's row
#   DataAudit.latest.new_since(DataAudit.latest.previous) # => { "duplicate-company" => [["Organization", 86]] }
class DataAudit < ApplicationRecord
  ZONE = "America/Los_Angeles"

  # DATA.md's severities. A tag that isn't a check of the data is on NOT_AUDITED; a test fails for one on neither list.
  LEVELS = {
    "highest" => %w[no-quote ineligible-source],
    "high" => %w[source-disagrees dropped-by-source idle-all-year ownership-over-100 duplicate-site duplicate-company state-mismatch],
    "medium" => %w[stale possible-duplicate no-operator no-capacity no-location no-site],
    "low" => %w[single-source unquoted-docket-place unquoted-hq unquoted-legal-name quote-on-role-only no-owner no-share no-category no-links]
  }.freeze
  NOT_AUDITED = %w[in-review low-confidence].freeze
  # Each serious finding is a mistake to fix, so its records are kept by name; the rest are counts.
  SERIOUS = LEVELS.values_at("highest", "high").flatten.freeze
  # Records named per check in a printed report.
  NAMED = 5
  # And per check for Data Quality's morning read.
  LISTED = 20

  validates :on, presence: true, uniqueness: true

  class << self
    def look(now: Time.current)
      found = LEVELS.values.flatten.index_with { |key| live_refs(Directory::Checks.find(key)) }
      new(on: now.in_time_zone(ZONE).to_date, counts: found.transform_values(&:size), found: found.slice(*SERIOUS).compact_blank)
    end

    # A second run the same day replaces the first.
    def record!(now: Time.current)
      seen = look(now:)
      find_or_initialize_by(on: seen.on).tap { |row| row.update!(counts: seen.counts, found: seen.found) }
    end

    def latest = order(on: :desc).first

    def label(key) = Directory::Checks.find(key)&.label || key

    # Up to this many [type, id] a check finds now, in the order an audit keeps them.
    def sample(key, limit: LISTED)
      tag = Directory::Checks.find(key) or return []
      Directory::Checks::FACT_MODELS.select { |model| tag.applies_to?(model) }.lazy.flat_map do |model|
        tag.queries.fetch(model.name).call.where(id: model.published.select(:id)).order(:id).limit(limit).ids.map { |id| [ model.name, id ] }
      end.first(limit)
    end

    # The last night's, as bin/rails data_quality:status prints it.
    def report = latest&.lines || [ "Nightly data check: hasn't run yet" ]

    private
      # [type, id] of every live record with the tag.
      def live_refs(tag)
        Directory::Checks::FACT_MODELS.select { |model| tag.applies_to?(model) }.flat_map do |model|
          tag.queries.fetch(model.name).call.where(id: model.published.select(:id)).order(:id).ids.map { |id| [ model.name, id ] }
        end
      end
  end

  def previous = self.class.where(on: ...on).order(on: :desc).first

  def serious? = found.any?

  # Serious findings that weren't there in an earlier audit.
  def new_since(earlier)
    found.to_h { |key, refs| [ key, refs - earlier.found.fetch(key, []) ] }.compact_blank
  end

  # Every check for Data Quality: its level, count, the count before, and up to LISTED records, new ones first. A
  # serious check's records are the ones this audit kept; the others keep only a count, so theirs are looked up now
  # (records_from says which) and can differ a little from it.
  def details
    earlier = previous
    added = earlier ? new_since(earlier) : {}
    checks = LEVELS.flat_map do |level, keys|
      keys.map do |key|
        serious = SERIOUS.include?(key)
        fresh = added.fetch(key, [])
        refs = serious ? (fresh + (found.fetch(key, []) - fresh)).first(LISTED) : self.class.sample(key)
        records = self.class.records(refs).map do |record|
          row = { type: record.class.name, id: record.id, name: self.class.name_of(record) }
          serious && earlier ? row.merge(new: fresh.include?([ record.class.name, record.id ])) : row
        end
        { key:, label: self.class.label(key), level:, count: counts[key], before: earlier&.counts&.fetch(key, nil),
          records_from: serious ? "check" : "now", records: }
      end
    end
    { on:, ran_at: updated_at, before_on: earlier&.on, checks: }
  end

  # Plain text: each check's count, the earlier night's beside it, and the first few records of the serious ones.
  def lines
    earlier = previous
    [ "Nightly data check, #{on.iso8601}#{" (before: #{earlier.on.iso8601})" if earlier}" ] + LEVELS.flat_map do |level, keys|
      [ "  #{level.capitalize}", *keys.flat_map { |key| check_lines(key, earlier) } ]
    end
  end

  # The records behind these [type, id] pairs, in their order; one deleted since is left out.
  def self.records(refs)
    loaded = refs.group_by(&:first).to_h do |type, pairs|
      model = Directory::Checks::FACT_MODELS.find { |each| each.name == type } or next [ type, {} ]
      ends = %i[from_organization to_organization organization facility].select { |name| model.reflect_on_association(name)&.belongs_to? }
      rows = model.where(id: pairs.map(&:last))
      [ type, (ends.any? ? rows.includes(*ends) : rows).index_by(&:id) ]
    end
    refs.filter_map { |type, id| loaded.dig(type, id) }
  end

  # "Buyer Co offtakes from Seller Co" for a link, a company's or plant's name otherwise.
  def self.name_of(record)
    from, to = case record
    when Relationship then [ record.from_organization, record.to_organization ]
    when FacilityRelationship then [ record.organization, record.facility ]
    else return record.name
    end
    "#{from.name} #{DataQuality::Claim::RELATIONSHIP_VERBS.fetch(record.relationship_type, record.relationship_type.humanize(capitalize: false))} #{to.name}"
  end

  private
    def check_lines(key, earlier)
      before = " (before: #{earlier.counts[key]})" if earlier&.counts&.key?(key)
      refs = found.fetch(key, [])
      names = self.class.records(refs.first(NAMED)).map { |record| "           #{record.class.name} #{record.id}: #{self.class.name_of(record)}" }
      names << "           and #{refs.size - NAMED} more" if refs.size > NAMED
      [ "    #{counts.fetch(key, 0).to_s.rjust(5)}  #{self.class.label(key)}#{before}", *names ]
    end
end
