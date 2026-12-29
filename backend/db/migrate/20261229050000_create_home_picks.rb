# Which companies the home page's cards named on each day (HomePick, #1143). A new, empty table.
class CreateHomePicks < ActiveRecord::Migration[8.1]
  def change
    create_table :home_picks do |t|
      t.date :shown_on, null: false
      t.string :category, null: false
      t.references :organization, null: false, foreign_key: { on_delete: :cascade }
      t.index %i[shown_on organization_id], unique: true
    end
  end
end
