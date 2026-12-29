# One post the social agent (#769) drafted for a platform: posted (with its permalink), drafted (drafts mode),
# blocked by a check (with why) or failed to send (with the error). Every one is kept as the log.
class SocialPost < ApplicationRecord
  # sending: written before the API call; unknown: the call timed out or the platform errored, so it may have
  # gone out: a person checks, it's never sent again (Infra).
  # queued: handed to the publisher, going out at posted_at; cancelled: taken back by the switch before then.
  STATUSES = %w[drafted sending queued posted unknown cancelled blocked failed].freeze
  SENT = %w[sending queued posted unknown].freeze
  # A post's subject: a news item (a deal or fact), a newly added company, or a monthly dataset release (#950).
  SUBJECT_TYPES = %w[NewsItem Organization Relationship DatasetRelease].freeze
  # No fact or company again within this, on any platform (the cross-platform cooldown).
  COOLDOWN = 14.days
  # A company can be posted about again on a platform this long after its last post there went out (#895). News items, links and dataset
  # releases never are. The database holds the same rule (social_posts_company_pause, with these 56 days written in): change both.
  COMPANY_PAUSE = 8.weeks
  # The day a sent post went out, as that constraint reads it: the day it was published (Buffer's due time, maybe past midnight) or
  # claimed, whichever is later; the day it was made for rows from before either was kept.
  LOCAL_DAY = ->(column) { "(social_posts.#{column} AT TIME ZONE 'UTC' AT TIME ZONE 'America/Los_Angeles')::date" }
  PUBLISHED_DAY = "GREATEST(social_posts.sent_on, #{LOCAL_DAY.('posted_at')})".freeze
  SENT_DAY = "COALESCE(#{PUBLISHED_DAY}, #{LOCAL_DAY.('created_at')})".freeze
  # A post's words: its text without our own link, spaces evened out. The link may stand in the text or be added when it's sent, so the
  # same words count as the same post either way (index_social_posts_one_send_per_text compares the same).
  def self.words_sql(text, link) = "NULLIF(btrim(regexp_replace(replace(#{text}, COALESCE(#{link}, ''), ''), '\\s+', ' ', 'g')), '')"

  # What a reviewer's verdict quotes, so it is checkable that the text hasn't changed since (DQ, #880).
  def text_hash = Digest::SHA256.hexdigest(text.to_s).first(12)

  # A post Tosin made by hand and recorded in Admin > Posts (#877): the agent's checks never ran on it. Its reason says so, and the
  # DQ API reports it as manually recorded, not as having passed them.
  BY_HAND = "posted by hand".freeze
  # The words of every such row, left out of the rule that no text goes out twice (index_social_posts_one_send_per_text).
  BY_HAND_TEXT = "Posted by hand.".freeze
  def by_hand? = reason == BY_HAND

  # A draft the graders approved and handed over through POST /api/social/approved_drafts (#896): the hash they signed is the control, so the
  # send-time content recheck doesn't run on it (every send guard still does).
  GRADED = "approved by graders:".freeze
  # Graders' approval is its own fact (approved_sha256), not the mutable outcome reason: a Buffer timeout or a taken-back queued post rewrites the
  # reason, and the row must still be known as graders-approved (the DQ API, the send path).
  def graded? = approved_sha256.present?

  # The posts claimed for sending on a Los Angeles day / in a month / the last 30 days, by the day they were SENT (sent_on, set when claimed), falling
  # back to created_at for older rows: a draft created Friday and sent Monday counts on Monday, and a November draft sent in December counts in
  # December's caps (Copilot).
  scope :on_day, ->(day) { where("sent_on = :day OR (sent_on IS NULL AND created_at BETWEEN :from AND :to)", day: day.to_date, from: day.beginning_of_day, to: day.end_of_day) }
  scope :in_month, ->(time) { where("sent_on BETWEEN :s AND :e OR (sent_on IS NULL AND created_at BETWEEN :cs AND :ce)", s: time.beginning_of_month.to_date, e: time.end_of_month.to_date, cs: time.beginning_of_month, ce: time.end_of_month) }
  scope :since, ->(time) { where("COALESCE(sent_on::timestamp, created_at) >= ?", time) }

  # A send takes seconds: one still "sending" after this was cut off part-way (a deploy, a restart). It may have gone out, so a person
  # checks the account and settles it in Admin > Posts, as for "unknown". It's never sent again.
  STUCK_AFTER = 15.minutes
  scope :stuck, ->(now = Time.current) { where(status: "sending", updated_at: ..(now - STUCK_AFTER)) }
  def stuck?(now = Time.current) = status == "sending" && updated_at <= now - STUCK_AFTER

  # Not known to have gone out or not: on its way, or uncertain.
  scope :unsettled, -> { where(status: SENT - %w[posted]) }

  # The posts that keep this platform from sending one about the subject on that day: for a company, one that went out less than
  # COMPANY_PAUSE before, or one of any age still unsettled; for anything else, any it ever sent.
  def self.holding(subject:, platform:, day:)
    sent = where(subject:, platform:, status: SENT)
    return sent unless subject.is_a?(Organization)

    sent.unsettled.or(sent.where("#{SENT_DAY} > ?", day.to_date - COMPANY_PAUSE))
  end

  # The posts on this platform with the same words, whenever they were made.
  def self.same_words(platform:, text:, link:)
    return none if text.blank? || text == BY_HAND_TEXT

    where(platform:).where("#{words_sql('social_posts.text', 'social_posts.link')} = #{words_sql(':text', ':link')}", text:, link: link.to_s)
  end

  # The first day its company may be posted about again on its platform; nil while that isn't known.
  def repeat_from
    return unless status == "posted" && subject_type == "Organization"

    ([ sent_on, posted_at&.in_time_zone(SocialAgent::ZONE)&.to_date ].compact.max || created_at.in_time_zone(SocialAgent::ZONE).to_date) + COMPANY_PAUSE
  end

  belongs_to :subject, polymorphic: true
  validates :platform, inclusion: { in: SocialChannel::PLATFORMS }
  validates :status, inclusion: { in: STATUSES }
  validates :subject_type, inclusion: { in: SUBJECT_TYPES }

  # Posts that count as used: sent, or drafted in drafts mode (so a trial run behaves as the real one).
  # Used: sent, queued, drafted, or failed after the call started (it may have gone out; Infra, DQ).
  # A graders-approved row waiting for its day (drafted with a send_on) hasn't used anything yet: it must not hold today's slot or a cooldown.
  scope :waiting, -> { where(status: "drafted").where.not(send_on: nil) }
  scope :not_waiting, -> { where.not(id: waiting.select(:id)) }
  scope :used, -> { where(status: [ *SENT, "drafted", "failed" ]).not_waiting }
end
