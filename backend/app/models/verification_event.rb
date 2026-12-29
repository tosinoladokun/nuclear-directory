# One change of a fact's verification: who changed it from what to what,
# when, and why. Append-only; written by Directory::FactWriter. Read through
# Directory::Lookup.verification_history.
class VerificationEvent < ApplicationRecord
  belongs_to :subject, polymorphic: true

  validates :to_status, inclusion: { in: Verifiable::VERIFICATION_STATUSES }
  validates :by, presence: true
  validates :from_status, inclusion: { in: Verifiable::VERIFICATION_STATUSES }, allow_nil: true

  before_update { raise ActiveRecord::ReadOnlyRecord, "verification events can't be changed" }
  # Kept even when its fact is deleted, so the history outlives the fact.
  before_destroy { raise ActiveRecord::ReadOnlyRecord, "verification events can't be deleted" }

  # Postgres refuses to change or delete events too (AppendOnlyEvents). This lets the block past that, for a one-off
  # that must correct history and says who ran it; nothing in the app's normal work calls it.
  def self.correct_history
    transaction(requires_new: true) do
      set = ->(value) { connection.execute("SELECT set_config('#{AppendOnlyEvents::SETTING}', '#{value}', true)") }
      set.("on")
      yield.tap { set.("off") }
    end
  end
end
