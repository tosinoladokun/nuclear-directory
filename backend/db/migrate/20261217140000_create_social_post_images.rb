# An approved post's picture (#1062): stored by its hash and served at a stable public address, which Buffer reads once to take its own copy.
class CreateSocialPostImages < ActiveRecord::Migration[8.1]
  def change
    create_table :social_post_images do |t|
      t.string :sha256, null: false
      t.binary :data, null: false
      t.integer :byte_size, null: false
      t.integer :width, null: false
      t.integer :height, null: false
      t.timestamps
      t.index :sha256, unique: true
    end
    add_column :social_posts, :image_sha256, :string
  end
end
