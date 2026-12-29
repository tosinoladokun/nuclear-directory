# The database itself refuses to change or delete the record of who approved what (#99); see AppendOnlyEvents.
# Adds a trigger only: no row is read or written.
class MakeVerificationEventsAppendOnly < ActiveRecord::Migration[8.1]
  def up
    AppendOnlyEvents.install!(connection:)
  end

  def down
    AppendOnlyEvents.remove!(connection:)
  end
end
