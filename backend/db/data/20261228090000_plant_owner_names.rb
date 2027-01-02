# Backend, 27 Dec 2026: nine published plant owners take the name people know, in place of the EIA-860 file's spelling
# (Tosin asked why a page said "City of San Antonio", not CPS Energy). Data Quality chose each name from the company's
# own site; the claim that holds the quote is listed with it. The old spelling stays as an alias, so EIA's file still
# finds the company, and the old page address redirects to the new one.
#
# Merging this PR is Tosin's approval. A company is renamed only while it has this id and this name, is published, and
# no other company has the new name or address. Anything else is skipped and named.
class PlantOwnerNames < DeployData::Migration
  BY = "human:tosin"
  # [ id, name now, new name, claim with the quote ]
  COMPANIES = [
    [ 365, "South Carolina Public Service Authority", "Santee Cooper", 7669 ],
    [ 361, "Massachusetts Mun Wholes Electric Co", "Massachusetts Municipal Wholesale Electric Company", 12655 ],
    [ 362, "North Carolina El Member Corp", "North Carolina Electric Membership Corporation", 7662 ],
    [ 338, "Piedmont Municipal Power Agny", "Piedmont Municipal Power Agency", 7735 ],
    [ 339, "Orlando Utilities Comm", "Orlando Utilities Commission", 11943 ],
    [ 357, "Florida Municipal Power Agency (FL)", "Florida Municipal Power Agency", 7648 ],
    [ 358, "Kansas Electric Power Coop Inc", "Kansas Electric Power Cooperative", 7651 ],
    [ 326, "El Paso Electric Co", "El Paso Electric", 7731 ],
    [ 324, "MidAmerican Energy Co", "MidAmerican Energy", 7728 ]
  ].freeze

  def up
    renamed = COMPANIES.count { |id, from, to, claim| rename(id, from, to, claim) }
    say "Renamed #{renamed} of #{COMPANIES.size} plant owners"
  end

  private
    def rename(id, from, to, claim)
      company = Organization.lock.find_by(id:)
      slug = to.parameterize
      skip = if company.nil? then "no company has this id"
      elsif company.name != from then "it is now named #{company.name}"
      elsif !company.verified? then "it is #{company.verification_status}, not published"
      elsif (other = holder(company, to, slug)) then "#{other.name} (#{other.id}) already has the name #{to}"
      end
      if skip
        say "Skipped #{id} (#{from}): #{skip}"
        return false
      end

      old_slug = company.slug
      result = Directory::FactWriter.write("organization", { id:, name: to, slug:, aliases: [ from ] },
        verification: { status: "verified", by:, reason: "The name the company uses on its own site (claim #{claim}); #{reason}" },
        protect_human_verified: false)
      raise "company #{id}: #{result.errors.to_sentence}" unless result.ok?

      say "Renamed #{id}: #{from} is now #{to} (/#{old_slug} redirects to /#{slug})"
      true
    end

    # Another company with the new name (its own or an alias) or its address, now or before.
    def holder(company, name, slug)
      others = Organization.where.not(id: company.id)
      others.find_by("LOWER(name) = ?", name.downcase) || others.find_by(slug:) ||
        others.joins(:aliases).find_by(organization_aliases: { normalized_alias: OrganizationAlias.normalize(name) }) ||
        others.joins(:former_slugs).find_by(former_slugs: { slug: })
    end
end
