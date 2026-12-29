# Nightly (config/recurring.yml): checks the whole directory and keeps the counts (#277, DataAudit).
class DataAuditJob < ApplicationJob
  RETRY_WAIT = 30.minutes
  ATTEMPTS = 6

  queue_as :data_quality
  limits_concurrency to: 1, key: "data_audit"

  # A crawl not finished yet is waited for, so the check sees the whole night's work and the two don't share the memory.
  # After ATTEMPTS it runs anyway: a day with no check is worse.
  def perform(attempt: 1)
    if attempt < ATTEMPTS && crawling?
      return self.class.set(wait: RETRY_WAIT).perform_later(attempt: attempt + 1)
    end

    DataAudit.record!
  end

  private
    # Until every source has its mark for the day: the crawl can put its last sources off for later, with nothing running meanwhile.
    def crawling?
      today = DataQuality::CatchUpJob.today(Time.current)
      CrawlRun.running.exists?(source_kind: DataQuality::DailyCrawlJob::SOURCE_KINDS) ||
        DataQuality::DailyCrawlJob::SOURCE_KINDS.any? { |kind| !DataQuality::CatchUpJob.marked?(:finished, kind, today) }
    end
end
