# An approved post's picture (#1062): stored by its hash and served at a stable public address, which Buffer reads once to take its own copy.
# The bytes are kept only while a post can still use them (the 1 GB database is shared): then cleared, and the row keeps its hash and size.
class CreateSocialPostImages < ActiveRecord::Migration[8.1]
  def change
    create_table :social_post_images do |t|
      t.string :sha256, null: false
      t.binary :data
      t.datetime :cleared_at
      t.integer :byte_size, null: false
      t.integer :width, null: false
      t.integer :height, null: false
      t.timestamps
      t.index :sha256, unique: true
    end
    add_column :social_posts, :image_sha256, :string
    add_column :social_posts, :image_asset_id, :string
    # The format GTM tagged the post with (utm_content on its link), to see which work.
    add_column :social_posts, :utm_format, :string
  end
end
