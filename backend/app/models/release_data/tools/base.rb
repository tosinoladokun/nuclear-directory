class ReleaseData::Tools::Base
  STRING = { type: "string", maxLength: 200 }.freeze

  def self.limit_schema(default, max) = { type: "integer", minimum: 1, maximum: max, description: "How many to return (default #{default}, at most #{max}). total says how many match." }

  def self.one_of(values, description) = { type: "string", enum: values, description: }

  def self.input_schema(properties, required: [])
    { type: "object", properties:, additionalProperties: false }.merge(required.any? ? { required: } : {})
  end

  def initialize(release)
    @release = release
  end

  private
    attr_reader :release

    def capped(limit, default:, max:) = (limit || default).to_i.clamp(1, max)

    # How a linked record is named: its display name and page.
    def named(table, slug)
      record = (table == "companies" ? release.companies : release.facilities)[slug]
      { "name" => record&.fetch("name", nil), "url" => record&.fetch("url", nil) }
    end

    # The sources of the facts in an answer, up to max, and how many there are:
    # each fact lists the ids of its own (source_ids).
    def sourced(ids, max:)
      all = release.sources(ids)
      { total_sources: all.size, sources: all.first(max).map { |row| row.slice("id", "url", "title", "publisher", "document_type", "published_on") } }
    end
end
