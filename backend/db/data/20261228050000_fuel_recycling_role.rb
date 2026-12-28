# Tosin, 27 Dec 2026: Recycling is the sixth fuel tag, for companies that recycle used nuclear fuel (docs/DATA.md,
# "Buckets and tags"). Exodys Energy is the first; Data Quality proposes it for Tosin once this is in.
#
# Adds the role under fuel. No company's tags change. db/seeds.rb isn't edited here, because any change to it runs the
# whole seed again (#1079); the same row goes in with that change. The seed matches by key, so it never removes or
# doubles this one.
class FuelRecyclingRole < DeployData::Migration
  BY = "human:tosin"
  KEY = "fuel_recycling"
  NAME = "Fuel recycling"
  DESCRIPTION = "Separates reusable material from used nuclear fuel to make new fuel, or develops plants that do."

  def up
    role = Role.find_or_initialize_by(key: KEY)
    role.assign_attributes(name: NAME, description: DESCRIPTION, parent: Role.find_by!(key: "fuel"))
    return say("Role #{KEY} is already as it should be") unless role.changed?

    did = role.new_record? ? "Added" : "Updated"
    role.save!
    say "#{did} role #{KEY}: #{DESCRIPTION}"
  end
end
