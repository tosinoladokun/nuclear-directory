# Runs the pipeline (or some stages) for a source kind in the background.
#   DataQuality::RunJob.perform_later("nrc_reactor_list")
#   DataQuality::RunJob.perform_later("nrc_reactor_list", only: "extract")
#
# One job per source kind at a time: Solid Queue holds a second one back
# until the first finishes (Pipeline.run's lock also guards runs started
# outside jobs). Solid Queue's hold expires after `duration`, so it's set
# well above any real run; and if a job still finds a run in progress
# (released early, or a run started from the console), it waits and
# retries instead of being lost.
class DataQuality::RunJob < ApplicationJob
  queue_as :data_quality
  limits_concurrency to: 1, key: ->(source_kind, **) { source_kind }, duration: 6.hours
  # A deploy cuts a run off, and its job starts again on the new server while the old one still holds the lock for a
  # moment. So the first tries are a minute apart, and an Enrich click cut off by a deploy goes on in a minute or two
  # instead of eleven. After those it's a real run, which can take hours.
  QUICK_TRIES = 5
  retry_on DataQuality::Pipeline::AlreadyRunning, attempts: QUICK_TRIES + 30, wait: ->(tries) { tries <= QUICK_TRIES ? 1.minute : 10.minutes }

  def perform(source_kind, only: nil)
    DataQuality::Pipeline.run(source_kind, only: only)
  end
end
