# A company may be posted about again on a platform once its eight-week pause is over (#895). Until now
# index_social_posts_one_send allowed one post per company and platform, ever.
#
# The database keeps the pause itself, so no path can skip it. For companies an exclusion constraint takes the old index's
# place: a posted row holds its company for 56 days from the day it went out, and one not settled (sending, queued, unknown)
# holds it without end, so a send that may have gone out is never followed by another until a person settles it.
# The day is the one it was published on (posted_at, in our time zone) when that is later than the day it was claimed.
# News items, links and dataset releases stay at one post ever. And no words go out twice on a platform, however long ago:
# compared without our own link and with spaces evened out, as the link may be in the text or added when it's sent.
#
# The new rules are added before the old index goes, in one transaction, so no row is ever without protection.
class LetCompanyPostsRepeatAfterAPause < ActiveRecord::Migration[8.1]
  SENT = "status IN ('sending', 'queued', 'posted', 'unknown')".freeze
  # Written out here, as a migration keeps its own copy: SocialPost::SENT_DAY and SocialPost.words_sql.
  DAY = "COALESCE(GREATEST(sent_on, (posted_at AT TIME ZONE 'UTC' AT TIME ZONE 'America/Los_Angeles')::date), " \
    "(created_at AT TIME ZONE 'UTC' AT TIME ZONE 'America/Los_Angeles')::date)".freeze
  WORDS = "md5(NULLIF(btrim(regexp_replace(replace(text, COALESCE(link, ''), ''), '\\s+', ' ', 'g')), ''))".freeze
  SUBJECT = %i[platform subject_type subject_id].freeze

  def up
    # For = on plain columns in a GiST constraint.
    enable_extension "btree_gist"
    add_exclusion_constraint :social_posts, <<~SQL.squish, using: :gist, where: "subject_type = 'Organization' AND #{SENT}", name: "social_posts_company_pause"
      platform WITH =, subject_id WITH =,
      daterange(#{DAY}, CASE WHEN status = 'posted' THEN #{DAY} + 56 END) WITH &&
    SQL
    add_index :social_posts, SUBJECT, unique: true, where: "subject_type <> 'Organization' AND #{SENT}", name: "index_social_posts_one_send_ever"
    # Posts recorded by hand (SocialPost::BY_HAND_TEXT) all carry the same words.
    add_index :social_posts, "platform, #{WORDS}", unique: true, where: "text <> 'Posted by hand.' AND #{SENT}", name: "index_social_posts_one_send_per_text"
    remove_index :social_posts, name: "index_social_posts_one_send"
  end

  # Fails, changing nothing, once a company has been posted about twice: the old rule no longer fits the rows.
  def down
    add_index :social_posts, SUBJECT, unique: true, where: SENT, name: "index_social_posts_one_send"
    remove_index :social_posts, name: "index_social_posts_one_send_per_text"
    remove_index :social_posts, name: "index_social_posts_one_send_ever"
    remove_exclusion_constraint :social_posts, name: "social_posts_company_pause"
    disable_extension "btree_gist"
  end
end
