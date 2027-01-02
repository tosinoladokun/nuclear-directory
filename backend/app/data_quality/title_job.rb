# Gives pages cited by hand their titles (#279). Queued every hour by CatchUpJob
# while any is due (TitleBackfill.due), at most PER_RUN pages a time, one after
# another through one Fetcher, so a re-seed's hundreds of new sources are read
# over hours and one site's pages keep their pause. A second job while one is
# queued or running is dropped, not kept: the next hour asks again.
#
# It writes sources, so it holds the data write lock shared (#301). During a
# deploy's data steps it does nothing, and the next hour asks again.
class DataQuality::TitleJob < ApplicationJob
  PER_RUN = 20

  queue_as :data_quality
  limits_concurrency to: 1, key: "source_titles", duration: 1.hour, on_conflict: :discard

  def perform(fetcher: DataQuality::Fetcher.new)
    stats = DataQuality::WriteLock.shared do
      DataQuality::TitleBackfill.run(sources: DataQuality::TitleBackfill.due.limit(PER_RUN), fetcher:)
    end
    Rails.logger.info("[source_titles] #{stats.to_json}")
    stats
  rescue DataQuality::WriteLock::Busy => error
    Rails.logger.info("[source_titles] skipped: #{error.message}")
  end
end
