# Fetches the plug-in's sources and stores a snapshot of each (sources
# table). Fetching rules (robots.txt, rate limits) live in the plug-in.
#
# A crawl that read nothing is failed, with why, though the plug-in finished:
# ARPA-E's index didn't answer for 23 nights from 6 Dec 2026 and every run
# said succeeded. The later stages still run, on what's already stored.
class DataQuality::Stages::Crawl < DataQuality::Stage
  private
    def perform(run)
      plugin.crawl(run)
    end

    # No read worked and at least one didn't, or the file that holds the data
    # ("snapshot", EIA's) wasn't read. A rerun that only skipped sources
    # already read today isn't a failure, nor is one page of several failing
    # (Today shows that).
    def failure(stats, run)
      outcomes = stats.to_h.flat_map { |key, value| outcomes_of(key, value) }
      unread = outcomes & Today::FAILED_READS.keys
      return if unread.empty? || (outcomes.intersect?(Today::READ) && Today::FAILED_READS.exclude?(stats["snapshot"]))

      kinds = [ plugin.source_kind, *SourceCoverage::COMPANIONS.fetch(plugin.source_kind, []) ]
      why = Source.where(source_kind: kinds, fetched_at: run.started_at..).where.not(status_reason: nil).order(fetched_at: :desc).pick(:status_reason)
      "Couldn't read the source: #{why || Today::FAILED_READS.fetch(unread.first)}"
    end

    # "index" => "error", "pages" => { "error" => 2 } or "error" => 2.
    def outcomes_of(key, value)
      case value
      when Hash then value.select { |_, count| count.to_i.positive? }.keys
      when Integer then value.positive? ? [ key ] : []
      else [ value ]
      end
    end
end
