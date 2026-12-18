# A company a person rejected takes its open claims with it (#1074): the ones already attached to it, which
# Data Quality can't close (its Close only reaches claims with no record yet) and which would keep reaching Today.
# Marked rejected, not deleted, with a note, so the trail stays.
#
# Closed: claims about the company, its roles and technologies, its links to other companies and to plants, those
# links' deal terms, and its licensing stages. A link to a rejected company can't be published, so a claim about
# another company's link to it closes too; the other company's own claims stay. News that mentions it also names
# others, so it is left to Today. A company an agent rejected is left too: it is a person's call that closes claims.
module DataQuality
  module ClosedCompany
    NOTE = "Closed with its company".freeze

    # The open claims attached to these companies or to what hangs off them.
    def self.open_claims(company_ids)
      links = Relationship.where(from_organization_id: company_ids).or(Relationship.where(to_organization_id: company_ids))
      facility_links = FacilityRelationship.where(organization_id: company_ids)
      terms = DealTerm.where(link_type: "Organization", link_id: company_ids)
        .or(DealTerm.where(link_type: "Relationship", link_id: links.select(:id)))
        .or(DealTerm.where(link_type: "FacilityRelationship", link_id: facility_links.select(:id)))
      about = {
        "Organization" => company_ids,
        "OrganizationRole" => OrganizationRole.where(organization_id: company_ids).select(:id),
        "OrganizationTechnology" => OrganizationTechnology.where(organization_id: company_ids).select(:id),
        "Relationship" => links.select(:id),
        "FacilityRelationship" => facility_links.select(:id),
        "DealTerm" => terms.select(:id),
        "LicensingStage" => LicensingStage.where(organization_id: company_ids).select(:id)
      }
      open = Candidate.where(status: Recommendations::OPEN)
      about.map { |type, ids| open.where(subject_type: type, subject_id: ids) }.reduce(:or)
    end

    # Closes the open claims of a company a person rejected. Returns how many. Their pages first, then the claims,
    # as a decision locks them, so one at the same moment waits and then sees the claim closed.
    def self.close(company)
      return 0 unless company.verification_status == "rejected" && company.verified_by.to_s.start_with?("human:")

      Candidate.transaction do
        claims = open_claims([ company.id ]).to_a
        Source.where(id: claims.map(&:source_id)).order(:id).lock.pluck(:id)
        Candidate.where(id: claims.map(&:id), status: Recommendations::OPEN).order(:id).lock.update_all(
          status: "rejected", notes: "#{NOTE}: #{company.name} was rejected by #{company.verified_by}.",
          reviewed_by: company.verified_by, reviewed_at: company.verified_at || Time.current, updated_at: Time.current)
      end
    end
  end
end
