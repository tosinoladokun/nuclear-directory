# Where the SEC says each ticker trades today: its own list of companies, tickers and exchanges, read once a day by
# the Form D plug-in. A company's page can state a listing long out of date (an old press release said Luna traded on
# NASDAQ), so Enrich proposes a US listing only when this list has it too (Tosin, 27 Dec).
module DataQuality::SecListings
  URL = "https://www.sec.gov/files/company_tickers_exchange.json".freeze
  # The directory's exchange => the list's. The list has NYSE American companies under NYSE, so it can't tell the two apart.
  EXCHANGES = { "NASDAQ" => "Nasdaq", "NYSE" => "NYSE", "NYSE American" => "NYSE", "OTC" => "OTC" }.freeze
  # An older copy no longer says what is so today.
  FRESH_FOR = 7.days

  # Whether the listing is a US one, which this list can answer for.
  def self.covers?(exchange) = EXCHANGES.key?(exchange)

  # Whether the list has this ticker on this exchange for this company: by its SEC number when we have it, else by a
  # shared first word of the name, since a ticker can pass to another company. No usable list is a no.
  def self.current?(company, exchange:, ticker:)
    rows.any? do |cik, name, listed, on|
      same_ticker?(listed, ticker) && on == EXCHANGES.fetch(exchange) &&
        (company.sec_cik.present? ? cik.to_i == company.sec_cik.to_i : first_word(name) == first_word(company.name))
    end
  end

  class << self
    private
      # [cik, name, ticker, exchange] rows, whatever order the file's columns are in.
      def rows
        list = Source.find_by(url: URL)
        return [] unless list&.crawl_ok? && list.status_reason.blank? && list.content_text.present? && list.fetched_at&.>(FRESH_FOR.ago)

        data = JSON.parse(list.content_text)
        # A file in another shape confirms nothing, and never stops the reading of a company's page.
        return [] unless data.is_a?(Hash) && data["fields"].is_a?(Array) && data["data"].is_a?(Array)

        columns = %w[cik name ticker exchange].map { |column| data["fields"].index(column) }
        columns.any?(&:nil?) ? [] : data["data"].grep(Array).map { |row| row.values_at(*columns) }
      rescue JSON::ParserError
        []
      end

      # The SEC writes a share class with a hyphen (BRK-B); a page may write a point.
      def same_ticker?(listed, ticker) = listed.to_s.upcase.tr(".", "-") == ticker.to_s.upcase.tr(".", "-")
      def first_word(name) = name.to_s.downcase[/[a-z0-9]+/]
  end
end
