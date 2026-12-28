# Weekday afternoons (config/recurring.yml): opens the source page of every approved post due in the next three weekdays, the way the 8:30
# run will on its day. A page that doesn't open would stop the post that morning, so it's said now, while there's time to find another page.
# Its own alert (KEY), so "back to normal" here never closes the watch's alert about a post that was missed, or the other way round.
# Reads only: nothing is sent or changed, and the text names ids, slugs and a status, never a post's words or an error message.
class SocialSourceCheckJob < ApplicationJob
  queue_as :default

  KEY = "social-sources".freeze
  DAYS_AHEAD = 3

  # nil: Autopilot::Alert; tests set a stand-in.
  class_attribute :alerts, default: nil

  # A new fetcher each run: one kept between runs would remember a robots.txt it once couldn't read.
  def perform(now: Time.current, fetcher: DataQuality::Fetcher.new)
    today = now.in_time_zone(SocialAgent::ZONE).to_date
    return unless self.class.posting_day?(today)

    days = self.class.days_ahead(today)
    failing = self.class.due(days).filter_map { |post| (why = problem(post, fetcher)) && [ post, why ] }
    helper = alerts || Autopilot::Alert
    if failing.any?
      # The rows are in the title too, because the title is what the server log keeps.
      helper.raise!(KEY, title: "Source pages that don't open for coming social posts (#{'row'.pluralize(failing.size)} #{failing.map { |post, _| post.id }.join(', ')})",
        body: "#{failing.map { |post, why| line(post, why) }.join("\n")}\n\nEach post needs another source page before its day, or it won't go out.")
    else
      helper.resolve!(KEY, note: "The source pages of the approved posts due by #{days.last} all open.")
    end
  end

  def self.posting_day?(day) = !day.on_weekend? && !SocialAgent::Rules.holiday?(day)

  # The next three days posts go out, after today: a Friday looks at Monday to Wednesday.
  def self.days_ahead(today) = (1..).lazy.map { |ahead| today + ahead }.select { |day| posting_day?(day) }.first(DAYS_AHEAD)

  def self.due(days)
    live = SocialChannel.where.not(mode: "off").pluck(:platform)
    SocialPost.waiting.where(platform: live, send_on: days).where.not(approved_sha256: nil).includes(:subject).order(:send_on, :id)
  end

  private
    # One page that breaks the fetcher never hides the others.
    def problem(post, fetcher)
      SocialAgent.source_problem(post, fetcher)
    rescue StandardError => error
      Rails.error.report(error, context: { social_post: post.id, step: "source check" })
      "its source page couldn't be checked"
    end

    def line(post, why)
      safe = why == "its source page couldn't be checked" ? why : SocialQueueWatchJob.safe(why)
      "Row #{post.id} (#{post.platform}, #{SocialQueueWatchJob.slug(post)}), due #{post.send_on}: #{safe}."
    end
end
