# A page or dataset we crawl. source_kind names the crawler plug-in that
# handles it (e.g. nrc_reactor_list, web_page).
class Source < ApplicationRecord
  enum :crawl_status, %w[pending ok blocked needs_human].index_by(&:itself), default: "pending", validate: true,
    prefix: :crawl

  has_many :evidence, dependent: :restrict_with_error
  has_many :candidates, dependent: :restrict_with_error

  # A bare homepage has one address, without the trailing slash
  # ("https://www.mit.edu/" is "https://www.mit.edu"), so a crawler, Enrich
  # and the seed land on one row (#670). Lookups are normalised too.
  normalizes :url, with: ->(url) { bare_homepage(url.strip) }

  def self.bare_homepage(url)
    url.match?(%r{\Ahttps?://[^/?#\s]+/\z}i) ? url.chomp("/") : url
  end

  before_validation { self.domain ||= domain_from_url }

  # Everything but the page's stored text (Infra, 1 Dec: an admin page holding every
  # waiting claim's page text was killed out of memory). Its text is read on demand.
  def self.light_columns = column_names - %w[content_text]
  # With the text's size in bytes (content_bytes) and its first 200 characters (content_head), so a caller can check a
  # quote in a large page in the database instead (DataQuality::QuoteCheck).
  scope :without_content, -> {
    select(*light_columns.map { |column| arel_table[column] },
      Arel.sql("octet_length(sources.content_text) AS content_bytes, left(ltrim(sources.content_text, E' \\t\\r\\n\\f\\013'), 200) AS content_head"))
  }

  # Sources preloaded without their text (Source.without_content, Source.preload_light).
  def self.preload_light(records, association = :source)
    ActiveRecord::Associations::Preloader.new(records: Array(records), associations: association, scope: without_content).call
    records
  end

  # Reads the text of these light-loaded sources in one query, for the ones a page will read it on.
  # Every copy of a page gets its text (claims preloaded separately hold separate copies; Copilot).
  def self.load_content(sources)
    light = Array(sources).compact.reject { |source| source.has_attribute?(:content_text) || source.instance_variable_defined?(:@content_text) }
    # Uncached: the request's query cache would otherwise keep every slice's text after it's let go (Copilot).
    texts = light.empty? ? {} : uncached { where(id: light.map(&:id).uniq).pluck(:id, :content_text).to_h }
    light.each { |source| source.instance_variable_set(:@content_text, texts[source.id]) }
    sources
  end

  # Lets go of text load_content read, so it can be freed; it's read again if asked for.
  def self.forget_content(sources)
    Array(sources).compact.each { |source| source.remove_instance_variable(:@content_text) if source.instance_variable_defined?(:@content_text) }
    sources
  end

  # The page's text: read when it's first asked for if the row was loaded without it.
  def content_text
    return super if has_attribute?(:content_text) || new_record?

    return @content_text if instance_variable_defined?(:@content_text)

    @content_text = self.class.uncached { self.class.where(id:).pick(:content_text) }
  end

  validates :url, presence: true, uniqueness: true
  validate :url_is_a_web_address
  validate :url_is_not_our_own, on: :create
  validates :source_kind, presence: true

  # Absolute http(s) URLs only. Sources are shown as links, so anything else
  # (javascript:, data:, a relative path) must never be stored (#79).
  def self.web_address?(url)
    uri = URI.parse(url.to_s)
    uri.is_a?(URI::HTTP) && uri.host.present? && !url.to_s.match?(/\s/)
  rescue URI::InvalidURIError
    false
  end

  # Our own site, any subdomain included: it repeats what other sources state, so it's never a source itself (27 Dec: Enrich's
  # web search returned our page for ARPA-E). A new row for one is refused; crawlers skip its links with this.
  OUR_DOMAIN = "nuclear-directory.org".freeze
  def self.ours?(url)
    host = URI.parse(url.to_s.strip).host.to_s.downcase.delete_suffix(".")
    host == OUR_DOMAIN || host.end_with?(".#{OUR_DOMAIN}")
  rescue URI::InvalidURIError
    false
  end

  private
    def url_is_not_our_own
      errors.add(:url, "is a page of our own site, which is never a source") if self.class.ours?(url)
    end

    def url_is_a_web_address
      return if url.blank? || self.class.web_address?(url)

      errors.add(:url, "must be an absolute http or https address")
    end

    def domain_from_url
      URI.parse(url.to_s).host&.downcase&.delete_prefix("www.")
    rescue URI::InvalidURIError
      nil
    end
end
