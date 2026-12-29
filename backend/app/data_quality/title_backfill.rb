# Gives sources without a title one (#64), so pages citing several articles
# from the same site can tell them apart. TitleJob runs it every hour on the
# pages that are due (#279); the backfill_titles task runs it on all of them. Each URL is
# fetched through the Fetcher (honest user agent, robots.txt, a pause
# between requests to one host) and only its title is kept, not the page.
# Like Snapshot, it fetches a source at most once a calendar day (its fetch
# counts as that day's) and asks conditionally (ETag / If-Modified-Since),
# so the crawler's "at most once a day" promise holds for it too.
#
# - an HTML page: its <title>
# - not modified since the stored snapshot: the title of the stored page
# - fetched but no title (e.g. a PDF): "<site>, <published date>"
# - fetched today already, blocked, disallowed or unreachable: skipped; the
#   title stays empty
#
#   DataQuality::TitleBackfill.run # => { "titled" => 51, "fallback" => 3, "skipped" => 10 }
class DataQuality::TitleBackfill
  # A title sits at the top of a page; there's no need to download more.
  MAX_BYTES = 512.kilobytes

  # A new source is left this long for whoever added it to read the page: a
  # title fetch is the page's fetch for the day, so going first would keep
  # Data Quality's proposal (ProposalPages) or the lead finder from storing it.
  SETTLE = DataQuality::ProposalPages::WAIT
  # A page fetched without giving a title (blocked, gone, down, or stored with none, as a PDF is) is asked this much later.
  RETRY_AFTER = 7.days

  # The untitled pages TitleJob may ask now, never-fetched ones first. Only
  # pages cited by hand (web_page): a crawler's own pages are its to fetch,
  # and it titles them. Never one a person has to look at (needs_human).
  def self.due(now: Time.current)
    claimed = Candidate.where(created_at: (now - SETTLE)..).select(:source_id)
    Source.where(title: [ nil, "" ], source_kind: "web_page", created_at: ...(now - SETTLE)).where.not(crawl_status: "needs_human").where.not(id: claimed)
      .where("fetched_at IS NULL OR fetched_at < ?", now - RETRY_AFTER)
      .order(Arel.sql("fetched_at ASC NULLS FIRST"), :id)
  end

  def self.run(sources: Source.where(title: [ nil, "" ]), fetcher: DataQuality::Fetcher.new, log: ->(_line) { })
    stats = Hash.new(0)

    # One row at a time (a stored page can be megabytes), and only while it's still
    # one of these: a crawler may have taken it over since the list was read.
    sources.pluck(:id).each do |id|
      source = sources.find_by(id:) or next
      outcome, detail = title_for(source, fetcher, sources:)
      stats[outcome.to_s] += 1
      log.call("#{outcome.to_s.ljust(8)} #{source.url}  #{detail}")
    end

    stats
  end

  def self.title_for(source, fetcher, sources: Source)
    return [ :skipped, "not a web URL" ] unless source.url.match?(%r{\Ahttps?://}i)

    # The same once-a-day rule as Snapshot, under the same per-source claim.
    DataQuality::Snapshot.claim(source) do
      # Asked again under the lock: a crawler may have taken it over, or a person may have to look at it now.
      next [ :skipped, "no longer one of these" ] unless sources.exists?(source.id)

      fetch_title(source, fetcher).tap { |outcome, title| source.update!(title:) if %i[titled fallback].include?(outcome) }
    end
  rescue StandardError => error
    # One page never stops the rest, and counts as asked today, so it isn't first in line again next hour.
    Rails.error.report(error, handled: true, context: { source_id: source.id })
    source.update_columns(fetched_at: Time.current)
    [ :skipped, error.class.name ]
  end

  def self.fetch_title(source, fetcher)
    return [ :skipped, "already has a title" ] if source.title.present?
    return [ :skipped, "already fetched today" ] if source.fetched_at&.to_date == Date.current

    response = begin
      fetcher.get(source.url, etag: source.etag, last_modified: source.last_modified, max_bytes: MAX_BYTES)
    rescue StandardError
      # Recorded before the lock is let go, so a fetch waiting for it doesn't ask again today.
      source.update!(fetched_at: Time.current)
      raise
    end
    # Today's fetch, whatever came back. Validators aren't stored: only part
    # of the page was read, so they mustn't stand for a stored snapshot.
    source.update!(fetched_at: Time.current, http_status: response.status)

    case response.kind
    when :ok
      title = DataQuality::PageTitle.from(response.body, content_type: response.content_type)
      title ? [ :titled, title ] : [ :fallback, fallback(source) ]
    when :not_modified
      title = DataQuality::PageTitle.from(source.content_text.to_s, content_type: "text/html") if source.content_text.present?
      title ? [ :titled, title ] : [ :fallback, fallback(source) ]
    else
      [ :skipped, response.reason ]
    end
  end

  # "energy.gov, March 4, 2024", or just the site when there's no date.
  def self.fallback(source)
    [ source.domain, source.published_on&.strftime("%B %-d, %Y") ].compact.join(", ")
  end
  private_class_method :title_for, :fetch_title, :fallback
end
