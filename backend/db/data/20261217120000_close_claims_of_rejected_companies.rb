# Backend, 17 Dec 2026 (#1074): a company a person rejected took none of its open attached claims with it, so they kept
# reaching Today (#11950 on Turner Construction Company, #5375 on Lithios). Rejecting a company now closes them; this
# does the same for the companies rejected before. Each claim is marked rejected with a note, so the trail stays.
#
# Merging this PR is Tosin's approval. Only open claims attached to a company a person rejected (see
# DataQuality::ClosedCompany); a rerun finds none left, and a company decided again since is read as it stands now.
class CloseClaimsOfRejectedCompanies < DeployData::Migration
  BY = "human:tosin"

  def up
    companies = Organization.where(verification_status: "rejected").where("verified_by LIKE 'human:%'").order(:id).to_a
    total = 0
    companies.each do |company|
      closed = DataQuality::ClosedCompany.close(company)
      next if closed.zero?

      total += closed
      say "#{company.name} (#{company.id}): closed #{closed} open #{'claim'.pluralize(closed)}"
    end
    say "Closed #{total} open #{'claim'.pluralize(total)} on #{companies.size} rejected companies" if total.positive?
    say "No open claims on the #{companies.size} companies a person rejected" if total.zero?
  end
end
