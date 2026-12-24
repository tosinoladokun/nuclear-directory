# Who asked for a company's last Enrich read: "owner" (his click in the admin), "dq" (Data Quality's batch route) or
# nil (the nightly gap fill). The owner's own clicks show their findings on the Enrich page only, not in Today.
class AddEnrichRequestedByToOrganizations < ActiveRecord::Migration[8.1]
  def change
    add_column :organizations, :enrich_requested_by, :string
  end
end
