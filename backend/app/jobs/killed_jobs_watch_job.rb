# Every ten minutes (config/recurring.yml, #1052): says so when a job was killed with its process, out of memory or at a hard restart.
# A job alerts from its own rescue, which a kill never reaches: on 1 Dec 2026 the monthly dataset draft died this way
# and nobody was told. Solid Queue marks such a job failed a few minutes later, once it finds the process gone; this
# reads those rows. A deploy that stops cleanly puts its jobs back in the queue instead, so it raises nothing.
#
# One alert per job class (KEY and the class's name), resolved once that class finishes a run after the kill, or the
# failed row is retried or discarded. Never retries anything itself: a job that ran out of memory would do it again.
# The text names classes and times, never a job's arguments.
class KilledJobsWatchJob < ApplicationJob
  queue_as :default

  KEY = "job-killed".freeze
  ERRORS = [ SolidQueue::Processes::ProcessPrunedError, SolidQueue::Processes::ProcessExitError, SolidQueue::Processes::ProcessMissingError ].map(&:name).freeze
  # Kills this recent are raised: long enough to outlast an outage, and under a day, because Solid Queue forgets a
  # finished run after one and a job that has worked since would look as if it hadn't.
  WINDOW = 12.hours
  # An alert opens within minutes of the failed row it is about, so rows from longer than this before it opened belong
  # to an earlier kill, already settled, whose finished run Solid Queue may have forgotten.
  LAG = 1.hour

  # nil: Autopilot::Alert; tests set a stand-in.
  class_attribute :alerts, default: nil

  def self.key(class_name) = "#{KEY}:#{class_name}"

  def perform(now: Time.current)
    helper = alerts || Autopilot::Alert
    # Oldest first, so the last of each class is its latest kill.
    killed(now - WINDOW).group_by { |row| row.job.class_name }.each do |class_name, rows|
      next if worked_since?(class_name, rows.last)

      helper.raise!(self.class.key(class_name), title: "#{class_name} was killed while it ran", body: body(class_name, rows))
    end
    settle(helper, now)
  end

  private
    def killed(since)
      SolidQueue::FailedExecution.where(created_at: since..).includes(:job).order(:created_at, :id).select { |row| killed?(row) }
    end

    def killed?(row) = row.error.is_a?(Hash) && ERRORS.include?(row.exception_class)

    def worked_since?(class_name, row) = SolidQueue::Job.where(class_name:, finished_at: died_by(row)..).exists?

    # The latest the process can have died. Solid Queue finds out about five minutes later (created_at), and the class
    # may have run again by then; its error names the last heartbeat, and a live process sends one every minute.
    def died_by(row)
      heartbeat = Time.zone.parse(row.message.to_s[/last heartbeat at: ([^)]+)/, 1].to_s)
      heartbeat ? [ heartbeat + SolidQueue.process_heartbeat_interval, row.created_at ].min : row.created_at
    rescue ArgumentError
      row.created_at
    end

    # An open alert is over when its class has worked since, or no killed run of it is left waiting for a person.
    def settle(helper, now)
      AutopilotAlert.open.where("key LIKE ?", "#{KEY}:%").find_each do |alert|
        class_name = alert.key.delete_prefix("#{KEY}:")
        last = killed([ alert.opened_at - LAG, now - WINDOW ].min).select { |row| row.job.class_name == class_name }.last
        if last.nil? then helper.resolve!(alert.key, note: "The killed run of #{class_name} was retried or discarded.")
        elsif worked_since?(class_name, last) then helper.resolve!(alert.key, note: "#{class_name} has finished a run since.")
        end
      end
    end

    def body(class_name, rows)
      times = rows.map { |row| "- queued #{pacific(row.job.created_at)}, found dead #{pacific(row.created_at)}" }
      [ "The server process running #{class_name} died, so the job stopped partway and couldn't report it. The usual cause is that the " \
        "server ran out of memory; Render's Events page for the web service says if it did.", "", *times, "",
        "The queue doesn't run a killed job again. A scheduled one runs at its next time, and the hourly catch-up picks up a daily crawl; a " \
        "monthly one may need to be started by hand." ].join("\n")
    end

    def pacific(time) = time.in_time_zone("America/Los_Angeles").strftime("%-d %b %Y, %-l:%M %P Pacific")
end
