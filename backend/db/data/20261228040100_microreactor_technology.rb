# Tosin, 27 Dec 2026: microreactors get their own technology, apart from SMRs, on the EIA's line: one reactor of 20 MW
# electric or less is a microreactor; above that, to about 300 MW, a small modular reactor
# (https://www.eia.gov/todayinenergy/detail.php?id=67584; docs/DATA.md, Technology).
#
# Adds the technology under fission and says the line in smr's description. No company's tags change: Data Quality
# proposes each one for Tosin. db/seeds.rb isn't edited here, because any change to it runs the whole seed again
# (#1079 waits on a rehearsal of that); the same two rows go in with that change. The seed matches by key, so it never
# removes or doubles this one.
class MicroreactorTechnology < DeployData::Migration
  BY = "human:tosin"
  ROWS = {
    "smr" => [ "Small modular reactor", "Fission reactor of more than 20 and up to about 300 MW electric, built from factory-made modules." ],
    "microreactor" => [ "Microreactor", "Fission reactor of 20 MW electric or less." ]
  }.freeze

  def up
    fission = Technology.find_by!(key: "fission")
    ROWS.each do |key, (name, description)|
      technology = Technology.find_or_initialize_by(key:)
      technology.assign_attributes(name:, description:, parent: fission)
      next say("Technology #{key} is already as it should be") unless technology.changed?

      did = technology.new_record? ? "Added" : "Updated"
      technology.save!
      say "#{did} technology #{key}: #{description}"
    end
  end
end
