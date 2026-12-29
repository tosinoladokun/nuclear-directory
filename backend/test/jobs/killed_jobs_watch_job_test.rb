require "test_helper"

# Says so when a job was killed with its process (#1052).
class KilledJobsWatchJobTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper

  NOW = Time.utc(2026, 12, 1, 14, 10)

  # Stands in for Autopilot::Alert: records what it is told.
  class Recorder
    attr_reader :raised, :resolved
    def initialize = (@raised, @resolved = [], [])
    def raise!(key, title:, body:, **) = @raised << [ key, title, body ]
    def resolve!(key, note: nil) = @resolved << [ key, note ]
  end

  setup do
    @alerts = Recorder.new
    KilledJobsWatchJob.alerts = @alerts
  end

  teardown { KilledJobsWatchJob.alerts = nil }

  def queued(class_name, at:, **attrs)
    SolidQueue::Job.insert!({ queue_name: "default", class_name:, arguments: { "arguments" => [ "a secret argument" ] }.to_json,
      active_job_id: SecureRandom.uuid, created_at: at, updated_at: at }.merge(attrs))
    SolidQueue::Job.order(:id).last
  end

  # Fails a job the way Solid Queue does: the exception itself is handed to the failed row.
  def failed(class_name, exception, queued_at: NOW - 10.minutes, at: NOW - 5.minutes)
    SolidQueue::FailedExecution.create!(job: queued(class_name, at: queued_at), exception:, created_at: at)
  end

  def pruned = SolidQueue::Processes::ProcessPrunedError.new(NOW - 10.minutes)
  def open_alert(class_name, opened_at: NOW - 1.hour) = AutopilotAlert.create!(key: "job-killed:#{class_name}", title: "x", opened_at:)
  def run_job(now: NOW) = KilledJobsWatchJob.perform_now(now:)

  test "a job whose process was found dead raises an alert with its class and times, never its arguments" do
    failed("DatasetMonthlyDraftJob", pruned)
    run_job

    key, title, body = @alerts.raised.sole
    assert_equal "job-killed:DatasetMonthlyDraftJob", key
    assert_equal "DatasetMonthlyDraftJob was killed while it ran", title
    assert_includes body, "queued 1 Dec 2026, 6:00 am Pacific, found dead 1 Dec 2026, 6:05 am Pacific"
    assert_not_includes body, "secret"
  end

  test "a job Solid Queue itself takes back from a dead process is found" do
    job = queued("DatasetMonthlyDraftJob", at: NOW - 10.minutes)
    dead = SolidQueue::Process.create!(kind: "Worker", name: "worker-1", pid: 1, hostname: "test", last_heartbeat_at: NOW - 10.minutes)
    SolidQueue::ClaimedExecution.insert!({ job_id: job.id, process_id: dead.id, created_at: NOW - 10.minutes })
    travel_to(NOW) { dead.prune }
    run_job

    assert_equal [ "job-killed:DatasetMonthlyDraftJob" ], @alerts.raised.map(&:first)
  end

  test "a process that's missing counts too; an ordinary failure, which the job reports itself, doesn't" do
    failed("PageWarmJob", SolidQueue::Processes::ProcessMissingError.new)
    failed("LeadFindJob", RuntimeError.new("the site didn't answer"))
    run_job

    assert_equal [ "job-killed:PageWarmJob" ], @alerts.raised.map(&:first)
  end

  test "two kills of one class are one alert that lists both; another class has its own" do
    failed("DqPassJob", pruned, at: NOW - 2.hours)
    failed("DqPassJob", pruned, at: NOW - 5.minutes)
    failed("DataQuality::LinkCheckJob", pruned)
    run_job

    assert_equal %w[job-killed:DataQuality::LinkCheckJob job-killed:DqPassJob], @alerts.raised.map(&:first).sort
    assert_equal 2, @alerts.raised.to_h { |key, _, body| [ key, body ] }["job-killed:DqPassJob"].scan("found dead").size
  end

  test "a class that has finished a run since the kill raises nothing; one that finished before it does" do
    failed("PageWarmJob", pruned)
    queued("PageWarmJob", at: NOW - 4.minutes, finished_at: NOW - 3.minutes)
    failed("DqPassJob", pruned)
    queued("DqPassJob", at: NOW - 1.day, finished_at: NOW - 23.hours)
    run_job

    assert_equal [ "job-killed:DqPassJob" ], @alerts.raised.map(&:first)
  end

  test "a run that finished after the kill but before Solid Queue noticed it counts; one that finished as the process died doesn't" do
    failed("PageWarmJob", pruned)
    queued("PageWarmJob", at: NOW - 8.minutes, finished_at: NOW - 7.minutes)
    failed("DqPassJob", pruned)
    queued("DqPassJob", at: NOW - 11.minutes, finished_at: NOW - 9.minutes - 30.seconds)
    run_job

    assert_equal [ "job-killed:DqPassJob" ], @alerts.raised.map(&:first)
  end

  test "a kill from before the window isn't raised, so an old one never comes back" do
    failed("DqPassJob", pruned, at: NOW - 13.hours)
    run_job

    assert_empty @alerts.raised
  end

  test "an open alert is resolved once its class finishes a run" do
    open_alert("PageWarmJob")
    failed("PageWarmJob", pruned)
    queued("PageWarmJob", at: NOW - 4.minutes, finished_at: NOW - 3.minutes)
    run_job

    assert_equal [ [ "job-killed:PageWarmJob", "PageWarmJob has finished a run since." ] ], @alerts.resolved
  end

  test "an open alert is resolved when the killed run was retried or discarded" do
    open_alert("DatasetMonthlyDraftJob")
    run_job

    assert_equal [ [ "job-killed:DatasetMonthlyDraftJob", "The killed run of DatasetMonthlyDraftJob was retried or discarded." ] ], @alerts.resolved
  end

  test "an earlier kill the class recovered from doesn't hold open an alert whose own run was discarded" do
    failed("DqPassJob", pruned, at: NOW - 3.days)
    open_alert("DqPassJob", opened_at: NOW - 1.day)
    run_job

    assert_equal [ [ "job-killed:DqPassJob", "The killed run of DqPassJob was retried or discarded." ] ], @alerts.resolved
  end

  test "an open alert stays open past the window while the class hasn't worked, and other alerts are left alone" do
    open_alert("DatasetMonthlyDraftJob", opened_at: NOW - 3.days + 5.minutes)
    AutopilotAlert.create!(key: "queue-stuck", title: "x", opened_at: NOW - 1.hour)
    failed("DatasetMonthlyDraftJob", pruned, at: NOW - 3.days)
    run_job

    assert_empty @alerts.raised
    assert_empty @alerts.resolved
  end

  test "with the real alert it emails once, however often it runs" do
    KilledJobsWatchJob.alerts = nil
    was, ENV["RESEND_API_KEY"] = ENV["RESEND_API_KEY"], "re_test"
    Autopilot::Alert.reporter = ->(*) { }
    failed("DatasetMonthlyDraftJob", pruned)

    assert_enqueued_emails(1) { 3.times { run_job } }
    assert AutopilotAlert.open.exists?(key: "job-killed:DatasetMonthlyDraftJob")
  ensure
    Autopilot::Alert.reporter = nil
    was ? ENV["RESEND_API_KEY"] = was : ENV.delete("RESEND_API_KEY")
  end

  test "it runs every ten minutes, and Infra owns the alert whatever the class" do
    task = YAML.load_file(Rails.root.join("config/recurring.yml")).fetch("production").fetch("killed_jobs_watch")
    recurring = SolidQueue::RecurringTask.from_configuration("killed_jobs_watch", **task.symbolize_keys)

    assert recurring.valid?, recurring.errors.full_messages.to_sentence
    assert_equal 10.minutes, recurring.next_time_after(NOW) - NOW
    assert_equal "Infra", Autopilot::Owners.for(KilledJobsWatchJob.key("DatasetMonthlyDraftJob"))
    assert_equal "PM", Autopilot::Owners.for("something-new")
  end
end
