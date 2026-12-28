require "test_helper"

class DataQuality::RunJobTest < ActiveJob::TestCase
  class Busy < DataQuality::RunJob
    def perform(*, **) = raise(DataQuality::Pipeline::AlreadyRunning, "in progress")
  end

  test "a run found in progress is tried again a minute later at first (a deploy's old server letting go), then every ten" do
    job = Busy.new("company_pages")
    waits = freeze_time do
      Array.new(7) do
        job.perform_now
        (Time.at(enqueued_jobs.last[:at]) - Time.current).round
      end
    end
    assert_equal [ 60 ] * 5 + [ 600 ] * 2, waits
  end
end
