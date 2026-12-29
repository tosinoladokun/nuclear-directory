# Base class for one pipeline stage. Every execution is recorded as a
# crawl_runs row (status, stats, error), so each stage can be traced and
# rerun on its own. Subclasses implement #perform and return a stats hash.
class DataQuality::Stage
  def self.call(**) = new(**).call

  def self.stage_name = name.demodulize.underscore

  attr_reader :plugin, :directory

  def initialize(plugin:, directory: DataQuality::DirectoryClient.new)
    @plugin = plugin
    @directory = directory
  end

  def call
    run = CrawlRun.create!(stage: self.class.stage_name, source_kind: plugin.source_kind)
    stats = perform(run)
    run.finish!(stats:, error: failure(stats, run))
    run
  rescue DataQuality::Pipeline::AlreadyRunning
    # Not a run: another one held the lock, and the job tries again later (no failed row in the history).
    run&.destroy
    raise
  rescue => error
    run&.fail!("#{error.class}: #{error.message}")
    raise
  end

  private
    def perform(run)
      raise NotImplementedError, "#{self.class} must implement #perform"
    end

    # Why a stage that finished still counts as failed, or nil.
    def failure(_stats, _run) = nil

    def sources
      Source.where(source_kind: plugin.source_kind)
    end

    # Its own sources' claims, plus claims cited to the index it reads through (SourceCoverage::COMPANIONS), such
    # as Data Quality's CIK claims on the SEC filing lists: an index is never extracted, so nothing else matches them.
    def candidates
      Candidate.where(source: Source.where(source_kind: [ plugin.source_kind, *SourceCoverage::COMPANIONS.fetch(plugin.source_kind, []) ]))
    end
end
