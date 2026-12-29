# Which live records have no quote behind them (Data Quality, 28 Dec, #277), for Directory::Checks' tags. A plant or
# a link needs a quote of its own. A company is on the site through its roles, technologies and links too, so:
# - no quote (Highest): nothing about it is quoted; or its page has a description, which a role's quote doesn't
#   support, and the company itself has none; or a live role or technology of its own has none
# - quote on role only (Low): no description, no quote on the company, but a quoted live role, technology or link
module Directory::Checks::Quotes
  class << self
    def missing(model)
      unquoted = model.published.where.not(id: quoted(model))
      return unquoted unless model == Organization

      unquoted.where.not(id: on_role_only.select(:id))
        .or(model.published.where(id: unquoted_parts(OrganizationRole)))
        .or(model.published.where(id: unquoted_parts(OrganizationTechnology)))
    end

    def on_role_only
      companies = Organization.published.where.not(id: quoted(Organization)).where("organizations.description IS NULL OR organizations.description !~ '[^[:space:]]'")
      quoted_parts.map { |ids| companies.where(id: ids) }.reduce(:or)
    end

    private
      # A quote of only spaces or newlines is no quote.
      def quoted(model) = Evidence.where(subject_type: model.name).where("evidence.quote ~ '[^[:space:]]'").select(:subject_id)

      def unquoted_parts(model) = model.published.where.not(id: quoted(model)).select(:organization_id)

      # Company ids, one query per kind of fact that can carry the quote.
      def quoted_parts
        live = ->(model) { model.published.where(id: quoted(model)) }
        [ *[ OrganizationRole, OrganizationTechnology, FacilityRelationship ].map { |model| live.call(model).select(:organization_id) },
          live.call(Relationship).select(:from_organization_id), live.call(Relationship).select(:to_organization_id) ]
      end
  end
end
