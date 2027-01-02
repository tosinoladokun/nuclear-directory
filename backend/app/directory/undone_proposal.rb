# Data Quality's agent undid its own proposal, so the role, technology or link
# it had proposed is rejected, but by nobody's no. Proposing the same thing
# again puts it back to pending, without the quotes of the one undone (a quote
# a person or a seed file gave stays, and the history keeps the rest). A fact
# a person ever decided, or one the checker turned down, stays closed.
#
# It's a file of its own because any edit to fact_writer.rb runs the full
# re-seed (DeployData::Fingerprint).
module Directory::UndoneProposal
  BY = Verifiable::PROPOSER
  # As DataQuality::Matching.undo words it.
  REASON = /\AData Quality undid /
  TYPES = %w[OrganizationRole OrganizationTechnology Relationship FacilityRelationship].freeze

  # Returns whether it was put back. Call it in the transaction that writes
  # the new proposal's quote, so neither is saved alone.
  def self.reopen(type:, id:, reason:)
    return false unless TYPES.include?(type)

    type.constantize.transaction do
      fact = type.constantize.lock.find_by(id:)
      next false unless fact && undone?(fact)

      old = fact.evidence.where.not(found_by: "human").includes(:source).order(:id).to_a
      removed = old.map { |row| [ row.source.url, row.quote ].compact_blank.join(": ") }
      old.each(&:destroy!)
      fact.update!(verification_status: "pending", verified_by: BY, verified_at: nil, verification_reason: reason, decided_by: BY,
        audited_changes: ({ "evidence" => [ removed.join("\n"), nil ] } if removed.any?))
      true
    end
  end

  def self.undone?(fact)
    return false unless fact.rejected? && fact.verified_by == BY

    events = fact.verification_events.order(:id).to_a
    events.last&.reason.to_s.match?(REASON) && events.none? { |event| event.by.to_s.start_with?("human:") }
  end
  private_class_method :undone?
end
