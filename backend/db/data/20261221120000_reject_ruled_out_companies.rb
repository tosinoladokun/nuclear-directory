# Backend, 21 Dec 2026: 13 pending companies Tosin ruled out ("reject all of them"). Nine are titles of NRC
# documents that the ADAMS reader saved as company names; four are outside the directory's scope. Each is rejected the
# way a person rejects one, which closes its open claims with it (#1074). Nothing is deleted.
#
# Merging this PR is Tosin's approval. A company is rejected only while it has this id, this name and is still
# pending, so a rerun, or one decided meanwhile, changes nothing.
class RejectRuledOutCompanies < DeployData::Migration
  BY = "human:tosin"
  TITLE = "NRC document title, not a company"
  SCOPE = "out of scope, owner's decision"
  MATADOR = "Fermi America LLC (dba Fermi America); Project Matador Advanced Energy and Intelligence Campus AP1000 " \
    "Units 1-4; Project Matador Nuclear Units 1-4; Draft Environmental Impact Statement"
  PORTAL = "Online Reference Portal Information Access Agreement Between Nuclear Regulatory Commission and BlueCore Energy, Inc"

  COMPANIES = [
    [ 276, "Summary Report on the Regulatory Audit of Topical Report, Oklo, Inc", TITLE ],
    [ 279, "Assignment of Project Number for AEP Nuclear Company", TITLE ],
    [ 289, "X Energy, LLC (X-energy), Presentation Materials: Xe-100 Fire Protection Program Approach, Revision 1", TITLE ],
    [ 404, PORTAL, TITLE ],
    [ 405, "Enclosure, #{PORTAL}", TITLE ],
    [ 407, "Mike McCullowugh on #{MATADOR}", TITLE ],
    [ 408, "Anonymous on #{MATADOR}", TITLE ],
    [ 409, "Robert Posert on #{MATADOR}", TITLE ],
    [ 420, "Ltr to Virginia State Corporation Commission", TITLE ],
    [ 298, "Fuceltech Inc", SCOPE ],
    [ 331, "GaNify", SCOPE ],
    [ 332, "Amphionic", SCOPE ],
    [ 354, "Jaguar Uranium Corp.", SCOPE ]
  ].freeze

  def up
    lock_claims
    rejected = COMPANIES.count { |id, name, why| reject(id, name, why) }
    say "Rejected #{rejected} of #{COMPANIES.size} companies"
  end

  private
    # Every page, then every claim, before any company: the order an approval locks them in, so one made at the same
    # moment waits for this step instead of deadlocking with it.
    def lock_claims
      claims = ClosedCompany.open_claims(COMPANIES.map(&:first)).to_a
      Source.where(id: claims.map(&:source_id)).order(:id).lock.pluck(:id)
      Candidate.where(id: claims.map(&:id)).order(:id).lock.pluck(:id)
    end

    def reject(id, name, why)
      company = Organization.lock.find_by(id:)
      skip = if company.nil? then "no company has this id"
      elsif company.name != name then "it is now named #{company.name}"
      elsif !company.pending? then "it is already #{company.verification_status}"
      end
      if skip
        say "Skipped #{id} (#{name.truncate(60)}): #{skip}"
        return false
      end

      claims = ClosedCompany.open_claims([ id ]).count
      company.reject!(by:, reason: "#{why} (#{reason})")
      # Here, not left to the after-commit hook, so a dry run does it and the step's log counts it.
      ClosedCompany.close(company)
      say "Rejected #{name.truncate(60)} (#{id}): #{why}; closed #{claims} open #{'claim'.pluralize(claims)}"
      true
    end
end
