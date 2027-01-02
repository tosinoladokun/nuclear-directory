# One execution of one pipeline stage, so every stage is traceable and can
# be rerun. stats holds counts in / out / errors.
class CrawlRun < ApplicationRecord
  enum :stage, %w[crawl extract match verify].index_by(&:itself), validate: true, prefix: true
  enum :status, %w[running succeeded failed].index_by(&:itself), default: "running", validate: true

  has_many :evidence, dependent: :nullify
  has_many :candidates, dependent: :nullify

  attribute :started_at, default: -> { Time.current }

  # error: why a stage that ran to its end still failed (a crawl that read nothing), its stats kept.
  def finish!(stats: {}, error: nil)
    update!(status: error ? "failed" : "succeeded", error:, stats: self.stats.merge(stats), finished_at: Time.current)
  end

  def fail!(error)
    update!(status: "failed", error: error.to_s, finished_at: Time.current)
  end
end
