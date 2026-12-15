# The newest published release of the open dataset (#950), held in memory for
# the MCP server (#1058). It reads the public export files, never the database,
# so it can only answer from what a release contains: nothing pending, no
# source page text. latest.json names the release and links its files; it is
# read again every hour, and the copy in memory stays if that fails.
module ReleaseData
  REPOSITORY = "https://raw.githubusercontent.com/#{Dataset::Export::DATA_REPO}/".freeze
  LATEST_URL = "#{REPOSITORY}main/latest.json".freeze
  TABLES = %w[companies facilities relationships sources evidence].freeze
  CHECK_EVERY = 1.hour
  # After a failed first load: not again for this long, however many calls come.
  RETRY_AFTER = 1.minute
  MAX_FILE_BYTES = 20.megabytes
  TIMEOUT = 10

  class Unavailable < StandardError; end

  @lock = Mutex.new

  class << self
    # One call at a time checks for a newer release; none waits for it, so a
    # slow GitHub can't tie up the web threads. Until the first load is done,
    # the others are asked to try again.
    def current
      if due? && @lock.try_lock
        begin
          refresh if due?
        ensure
          @lock.unlock
        end
      end
      @release or raise Unavailable, "The dataset release can't be loaded right now. Try again in a minute."
    end

    # For tests.
    def reset! = @release = @next_check = nil

    private
      def due? = @next_check.nil? || Time.current >= @next_check

      def refresh
        latest = JSON.parse(fetch(LATEST_URL))
        @release = load(latest) unless @release && @release.version == latest.fetch("version")
        @next_check = CHECK_EVERY.from_now
      rescue StandardError => error
        Rails.logger.warn("[release_data] not loaded: #{error.class}: #{error.message}")
        @next_check = (@release ? CHECK_EVERY : RETRY_AFTER).from_now
      end

      def load(latest)
        tables = TABLES.index_with do |table|
          url = latest.fetch("files").fetch(table).fetch("json")
          raise "#{table} isn't a file of the data repository" unless url.start_with?(REPOSITORY)

          rows = JSON.parse(fetch(url), freeze: true)
          expected = latest.fetch("counts").fetch(table)
          # A half-published or cut-off file is never served.
          raise "#{table} has #{rows.size} rows, latest.json says #{expected}" unless rows.size == expected

          rows
        end
        # The release's own DOI when latest.json has it, else the dataset's, which covers every release.
        doi = latest["doi"] || latest["concept_doi"] || StructuredDataHelper::DATASET_DOI
        Release.new(version: latest.fetch("version"), released_on: latest.fetch("released_on"), doi:, tables:)
      end

      def fetch(url)
        uri = URI.parse(url)
        Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: TIMEOUT, read_timeout: TIMEOUT) do |http|
          http.request(Net::HTTP::Get.new(uri, "User-Agent" => "nuclear-directory-mcp")) do |response|
            raise "#{url} answered #{response.code}" unless response.is_a?(Net::HTTPOK)

            body = +""
            response.read_body do |chunk|
              body << chunk
              raise "#{url} is too large" if body.bytesize > MAX_FILE_BYTES
            end
            return body.force_encoding(Encoding::UTF_8)
          end
        end
      end
  end
end
