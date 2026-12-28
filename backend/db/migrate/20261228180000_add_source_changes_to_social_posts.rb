# The source pages an approved post had before GTM replaced them, newest last: [{ from, to, by, at }] (SocialAgent::SourceChange).
class AddSourceChangesToSocialPosts < ActiveRecord::Migration[8.1]
  def change
    add_column :social_posts, :source_changes, :jsonb, default: [], null: false
  end
end
