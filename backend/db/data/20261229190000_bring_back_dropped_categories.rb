# Data Quality, 29 Dec 2026: three categories it had approved were turned down by a Create in Today. The card started
# them as left out because the checker had disagreed, though Data Quality had read that and said yes with a reason; the
# card no longer does (CompanyCard#doubt). Each role goes back to pending and its claim back to Today with Data Quality's
# yes kept, so Tosin decides each one. Nothing is published here.
#
# Merging this PR is Tosin's approval of asking again. A claim is reopened only while it's as that Create left it, so a
# rerun, or one decided since, changes nothing.
class BringBackDroppedCategories < DeployData::Migration
  BY = "human:tosin"
  ROLE = "reactor_services"
  # claim => company
  CLAIMS = {
    13357 => [ 436, "Element Materials Technology" ],
    13358 => [ 437, "Mistras Services" ],
    13359 => [ 439, "Southwest Research Institute" ]
  }.freeze
  WHY = "The new company card left it out by default, though Data Quality had approved it"

  def up
    # Each source before its claims, the order a decision locks them in.
    Source.where(id: Candidate.where(id: CLAIMS.keys).select(:source_id)).order(:id).lock.pluck(:id)
    claims = Candidate.where(id: CLAIMS.keys).order(:id).lock.index_by(&:id)
    back = CLAIMS.count { |id, (company_id, name)| reopen(id, claims[id], company_id, name) }
    say "Reopened #{back} of #{CLAIMS.size} categories for a decision in Today"
    list_others
  end

  private
    def reopen(id, claim, company_id, name)
      role = OrganizationRole.lock.find_by(id: claim.subject_id) if claim&.subject_type == "OrganizationRole"
      skip = if claim.nil? then "it's gone"
      elsif role.nil? then "its role is gone"
      elsif role.organization_id != company_id || role.role.key != ROLE then "it isn't #{name}'s #{ROLE}"
      elsif role.organization.closed? then "the company is #{role.organization.verification_status}"
      elsif !claim.status_rejected? || claim.notes != CompanyCard::LEFT_OUT then "it was decided since (#{claim.status})"
      elsif !role.rejected? then "the role is #{role.verification_status}"
      elsif claim.dq_recommendation != "approve" || !DataQuality::Recommendations.current?(claim) then "Data Quality's yes isn't current"
      end
      if skip
        say "Skipped claim #{id} (#{name}): #{skip}"
        return false
      end

      result = Directory::FactWriter.write(:organization_role, { id: role.id }, verification: { status: "pending", by:, reason: "#{WHY} (#{reason})" })
      raise "role #{role.id}: #{result.errors.to_sentence}" unless result.ok?

      reopening = { "by" => by, "at" => Time.current.iso8601(6), "reason" => WHY, "rejected_by" => claim.reviewed_by, "rejection" => claim.notes }
      # needs_review, not matched: the checker reads every matched claim again, and could close it before Tosin decides (Database).
      claim.update!(status: "needs_review", notes: "Reopened: #{WHY}", reviewed_by: nil, reviewed_at: nil, reopenings: claim.reopenings + [ reopening ])
      # A reopening asks Data Quality for a fresh call. It asked for this one, and its yes was current just above, so the
      # yes is stamped again as it stands: same words, same date.
      claim.reload.update!(dq_payload_sha256: DataQuality::Recommendations.digest(claim))
      say "Reopened claim #{id}: #{name}, #{ROLE} (role #{role.id})"
      true
    end

    # Any other role or technology a Create left out over Data Quality's yes: named for Data Quality, not changed.
    def list_others
      Candidate.where(kind: %w[organization_role organization_technology], status: "rejected", notes: CompanyCard::LEFT_OUT, dq_recommendation: "approve")
        .where.not(id: CLAIMS.keys).order(:id).each do |claim|
        say "Also left out over Data Quality's yes, not changed: claim #{claim.id}, #{claim.payload.dig('organization', 'name')}, #{claim.payload.values_at('role', 'technology').compact.first}"
      end
    end
end
