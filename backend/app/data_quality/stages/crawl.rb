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

    # A rerun that only skipped sources already read today isn't a failure, nor is
    # one page of several failing (Today shows that): see CrawlOutcome.
    def failure(stats, run)
      return unless DataQuality::CrawlOutcome.of(stats) == :failed

      kinds = [ plugin.source_kind, *SourceCoverage::COMPANIONS.fetch(plugin.source_kind, []) ]
      why = Source.where(source_kind: kinds, fetched_at: run.started_at..).where.not(status_reason: nil).order(fetched_at: :desc).pick(:status_reason)
      "Couldn't read the source: #{why || Today::FAILED_READS.fetch(DataQuality::CrawlOutcome.failure(stats))}"
    end
end
