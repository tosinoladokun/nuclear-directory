# Whether a description says what the company does in nuclear (DataQuality::NuclearWork; Tosin's rule, 27 Dec):
# { "of" => digest of the description, "rule" => version, "words" => bool, "says" => bool, "reason", "at" }.
# Descriptions already waiting are marked before_rule, so none he has been shown disappears before Joy has answered.
class AddNuclearWorkToCandidates < ActiveRecord::Migration[8.1]
  def up
    add_column :candidates, :nuclear_work, :jsonb
    execute <<~SQL
      UPDATE candidates SET nuclear_work = '{"before_rule": true}'
      WHERE kind = 'organization' AND status IN ('new', 'matched', 'needs_review') AND coalesce(payload->>'description', '') <> ''
    SQL
  end

  def down = remove_column(:candidates, :nuclear_work)
end
