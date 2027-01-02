require "test_helper"
require "fugit"

# Heavy jobs never start together (#1053): they share one 512 MB process, and on 1 Dec 2026 the monthly dataset draft
# and the link check, both at 6am Pacific, got it killed.
class HeavyJobScheduleTest < ActiveSupport::TestCase
  # The same list as the note at the top of config/recurring.yml.
  HEAVY = %w[lead_find daily_crawl dq_checker dq_pass dataset_monthly_draft link_check data_audit].freeze
  APART = 30.minutes

  def tasks = YAML.load_file(Rails.root.join("config/recurring.yml")).fetch("production")

  # Every start in a year, so both clock changes and each 1st of the month are in it.
  def starts(key, from: Time.utc(2027, 1, 1), to: Time.utc(2028, 1, 2))
    schedule = Fugit.parse(tasks.fetch(key).fetch("schedule"))
    times = []
    at = from - 1
    times << at while (at = schedule.next_time(at).to_t) < to
    times
  end

  test "heavy jobs start at least 30 minutes apart, all year" do
    all = HEAVY.flat_map { |key| starts(key).map { |at| [ at, key ] } }.sort
    close = all.each_cons(2).select { |(first, _), (second, _)| second - first < APART }

    assert_empty close.map { |(first, one), (second, other)| "#{one} at #{first.utc.iso8601} and #{other} at #{second.utc.iso8601}" }
  end

  test "the monthly dataset draft starts at 5:05am Pacific on the 1st, 55 minutes before the link check" do
    drafts = starts("dataset_monthly_draft")
    checks = starts("link_check")

    assert_equal 13, drafts.size
    drafts.each do |draft|
      local = draft.in_time_zone("America/Los_Angeles")
      assert_equal [ 1, 5, 5 ], [ local.day, local.hour, local.min ]
      assert_equal 55.minutes, checks.find { |check| check > draft } - draft
    end
  end

  test "Solid Queue accepts the draft's schedule" do
    task = SolidQueue::RecurringTask.from_configuration("dataset_monthly_draft", **tasks.fetch("dataset_monthly_draft").symbolize_keys)

    assert task.valid?, task.errors.full_messages.to_sentence
  end
end
