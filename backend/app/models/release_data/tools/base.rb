class ReleaseData::Tools::Base
  STRING = { type: "string", maxLength: 200 }.freeze
  RECORD_SOURCES = 20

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

    # A record cited by very many documents (ARPA-E: 170) lists the first of them
    # and how many there are; its page has them all.
    def cited(table, record)
      ids = release.source_ids(table, record["slug"])
      record.merge("source_ids" => ids.first(RECORD_SOURCES), "total_sources" => ids.size)
    end

    # The sources of the facts in an answer: each fact lists the ids of its own
    # (source_ids), and every one of them is here, so none leads nowhere (DQ).
    # An answer is kept small by showing fewer facts, never fewer of their sources.
    def sourced(ids)
      { sources: release.sources(ids).map { |row| row.slice("id", "url", "title", "publisher", "document_type", "published_on") } }
    end
end
