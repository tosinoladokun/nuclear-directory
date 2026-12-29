# One night's check of the whole directory (#277): how many live records each check found, and which ones for the
# serious checks, so the next night can say what's new (DataAudit).
class CreateDataAudits < ActiveRecord::Migration[8.1]
  def change
    create_table :data_audits do |t|
      t.date :on, null: false, index: { unique: true }
      t.jsonb :counts, null: false, default: {}
      t.jsonb :found, null: false, default: {}
      t.timestamps
    end
  end
end
