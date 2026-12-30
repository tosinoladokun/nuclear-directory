require "test_helper"

# Data Quality reads claims, companies, plants and links through its API, not Metabase.
class Api::DqReadsTest < ActionDispatch::IntegrationTest
  TOKEN = "dq-reads-token".freeze

  setup do
    ENV["DQ_AGENT_TOKEN_DIGEST"] = Digest::SHA256.hexdigest(TOKEN)
    Api::DqAgent::RATE_LIMIT_STORE.clear
    @page = Source.create!(url: "https://exodys.example/about", source_kind: "web_page", crawl_status: "ok", content_sha256: "s", content_text: "x" * 5_000)
    @company = Organization.create!(name: "Exodys Test Energy", website: "https://exodys.example")
    @company.aliases.create!(alias: "Moltech Recycling")
    @role = OrganizationRole.create!(organization: @company, role: role("project_developer"), verification_status: "rejected", verified_by: "human:tosin")
    Evidence.create!(subject: @role, source: @page, quote: "Exodys develops projects.", found_by: "crawler")
  end
  teardown do
    ENV.delete("DQ_AGENT_TOKEN_DIGEST")
    Api::DqAgent::RATE_LIMIT_STORE.clear
  end

  test "every address needs the token" do
    [ api_dq_claims_path(ids: 1), api_dq_companies_path(name: "x"), api_dq_company_path(@company), api_dq_plants_path(name: "x"),
      api_dq_plant_path(1), api_dq_links_path(type: "category") ].each do |path|
      get path
      assert_response :unauthorized, path
    end
  end

  test "claims by number, with the checker's answer and Data Quality's, and never the page's text" do
    claim = claim_for(@role, status: "rejected", ai_recommendation: "needs_review", ai_reason: "no quote", ai_confidence: 0.4,
      ai_checked_at: Time.utc(2026, 12, 29, 8), dq_recommendation: "approve", dq_reason: "the page says so")
    CheckerVerdict.create!(candidate: claim, field: "role", verdict: "unsure", reason: "older", prompt_version: "v1")
    CheckerVerdict.create!(candidate: claim, field: "role", verdict: "approve", reason: "newer", prompt_version: "v2")
    row = read(api_dq_claims_path(ids: claim.id))["claims"].sole
    assert_equal [ claim.id, "rejected", "OrganizationRole", @role.id, "needs_review", "no quote", 0.4, "2026-12-29T08:00:00Z", "approve", "the page says so" ],
      row.values_at("id", "status", "subject_type", "subject_id", "ai_recommendation", "ai_reason", "ai_confidence", "ai_checked_at", "dq_recommendation", "dq_reason")
    assert_equal({ "id" => @page.id, "url" => @page.url }, row["source"])
    assert_equal [ "approve", "newer" ], row["checker"].values_at("verdict", "reason")
    assert_not_includes response.body, "x" * 100
  end

  test "a company's claims, decided or not, include those on its categories and links; filters add up" do
    other = Organization.create!(name: "Other Test Co")
    link = Relationship.create!(from_organization: other, to_organization: @company, relationship_type: "supplies")
    own, category, linked = claim_for(@company, kind: "organization"), claim_for(@role, status: "rejected"), claim_for(link, kind: "relationship")
    elsewhere = claim_for(other, kind: "organization")
    assert_equal [ own, category, linked ].map(&:id), claim_ids(company: @company.id)
    assert_equal [ category.id ], claim_ids(company: @company.id, status: "rejected")
    assert_equal [ own.id, linked.id ], claim_ids(company: @company.id, kind: "organization,relationship")
    assert_equal [ elsewhere.id ], claim_ids(subject_type: "Organization", subject_id: other.id)
    own.update_columns(created_at: Time.utc(2020, 1, 1))
    assert_not_includes claim_ids(company: @company.id, since: "2020-01-02"), own.id
    assert_includes claim_ids(company: @company.id, since: "2019-12-31T23:00:00-01:00"), own.id
  end

  test "a filter that is missing, unknown or unreadable is refused, not ignored" do
    [ {}, { after: 3 }, { compnay: 4 }, { ids: "" }, { ids: "1,x" }, { ids: "," }, { ids: "1," }, { status: "matched," }, { ids: "0" }, { ids: "9" * 30 }, { ids: [ 1 ] }, { status: "open" }, { kind: "," },
      { since: "yesterday" }, { since: "2026-12-29T08:00:00" }, { since: "2026-13-40" }, { since: "2026-02-30T08:00:00Z" }, { subject_id: 3 }, { subject_type: "User" } ].each do |filters|
      get api_dq_claims_path(filters), headers: auth
      assert_response :unprocessable_content, filters.inspect
      assert_predicate response.parsed_body["error"], :present?
    end
    [ { type: "nope" }, {}, { type: "category,tag" }, { type: "category", key: "nope" }, { type: "category", plant: 1 } ].each do |filters|
      get api_dq_links_path(filters), headers: auth
      assert_response :unprocessable_content, filters.inspect
    end
  end

  test "a company by number, slug or old slug, with its categories, tags, links and quotes" do
    plant = Facility.create!(name: "Exodys Test Site")
    OrganizationTechnology.create!(organization: @company, technology: Technology.find_or_create_by!(key: "fission") { |t| t.name = "Fission" })
    FacilityRelationship.create!(organization: @company, facility: plant, relationship_type: "owns", ownership_pct: 12.5)
    FormerSlug.create!(sluggable: @company, slug: "old-exodys-test")
    @company.unpublish!(by: "human:tosin", reason: "a duplicate", context: { "merged_into" => { "type" => "Organization", "id" => 5 } })
    [ @company.id, @company.slug, "old-exodys-test" ].each { |id| assert_equal @company.id, read(api_dq_company_path(id))["company"]["id"] }
    body = read(api_dq_company_path(@company))["company"]
    assert_equal [ "Exodys Test Energy", "https://exodys.example", "unpublished", [ "Moltech Recycling" ] ],
      body.values_at("name", "website", "verification_status", "other_names")
    assert_equal [ "a duplicate", 5 ], [ body["last_decision"]["reason"], body.dig("last_decision", "context", "merged_into", "id") ]
    category = body["categories"].sole
    assert_equal [ @role.id, "project_developer", "rejected", "human:tosin" ], category.values_at("id", "key", "status", "verified_by")
    assert_equal [ "Exodys develops projects.", @page.url ], category["quotes"].sole.values_at("quote", "url")
    assert_equal "fission", body["tags"].sole["key"]
    assert_equal [ "owns", 12.5, "Exodys Test Site" ], body["plant_links"].sole.then { |link| [ link["key"], link["ownership_pct"], link["plant"]["name"] ] }
    assert_equal({ "categories" => 1, "tags" => 1, "company_links" => 0, "plant_links" => 1 }, body["totals"])

    get api_dq_company_path("no-such-company"), headers: auth
    assert_response :not_found
  end

  test "companies and plants by part of a name, or another name; wildcards are plain text" do
    assert_equal [ @company.id ], read(api_dq_companies_path(name: "energy exodys"))["companies"].map { |row| row["id"] }
    assert_equal [ @company.id ], read(api_dq_companies_path(name: "moltech"))["companies"].map { |row| row["id"] }
    assert_empty read(api_dq_companies_path(name: "exodys%energy"))["companies"]
    plant = Facility.create!(name: "Exodys Test Site")
    assert_equal [ plant.id ], read(api_dq_plants_path(name: "exodys"))["plants"].map { |row| row["id"] }
  end

  test "a plant with its units and its owners' shares" do
    site = Facility.create!(name: "Exodys Test Site")
    unit = Facility.create!(name: "Exodys Test Site Unit 1", parent: site)
    owner = FacilityRelationship.create!(organization: @company, facility: site, relationship_type: "owns", ownership_pct: 40)
    body = read(api_dq_plant_path(site))["plant"]
    assert_equal [ unit.id ], body["units"].map { |row| row["id"] }
    assert_equal [ owner.id, "owns", 40.0, @company.id ], body["company_links"].sole.then { |link| [ *link.values_at("id", "key", "ownership_pct"), link["company"]["id"] ] }
    assert_equal site.id, read(api_dq_plant_path(unit))["plant"]["part_of"]["id"]
  end

  test "everyone in a category, by status, a page at a time" do
    others = 3.times.map { |n| OrganizationRole.create!(organization: Organization.create!(name: "Developer Test #{n}"), role: @role.role) }
    all = OrganizationRole.where(role: @role.role).order(:id).ids
    get_links = ->(**filters) { read(api_dq_links_path(type: "category", key: "project_developer", **filters)) }
    assert_equal all, get_links.call["links"].map { |row| row["id"] }
    assert_equal [ @role.id ], get_links.call(status: "rejected", company: @company.id)["links"].map { |row| row["id"] }
    with_page(2) do
      first = get_links.call(company: others.first.organization_id)
      assert_nil first["next_after"]
      seen, after = [], nil
      loop do
        body = get_links.call(**{ after: }.compact)
        seen += body["links"].map { |row| row["id"] }
        after = body["next_after"] or break
      end
      assert_equal all, seen
    end
  end

  test "links between companies show both ends, whichever one is asked for" do
    other = Organization.create!(name: "Other Test Co")
    link = Relationship.create!(from_organization: other, to_organization: @company, relationship_type: "supplies")
    [ other, @company ].each do |company|
      row = read(api_dq_links_path(type: "company_link", key: "supplies", company: company.id))["links"].sole
      assert_equal [ link.id, other.id, @company.id ], [ row["id"], row["from"]["id"], row["to"]["id"] ]
    end
  end

  test "a list costs the same few queries however long it is" do
    count = -> { count_queries { read(api_dq_links_path(type: "category", key: "project_developer")) } }
    one = count.call
    5.times { |n| OrganizationRole.create!(organization: Organization.create!(name: "Developer Test #{n}"), role: @role.role) }
    assert_equal one, count.call
  end

  private
    def auth = { "Authorization" => "Bearer #{TOKEN}" }

    def read(path)
      get path, headers: auth
      assert_response :success
      response.parsed_body
    end

    def claim_ids(**filters) = read(api_dq_claims_path(**filters))["claims"].map { |row| row["id"] }

    def role(key) = Role.find_or_create_by!(key:) { |role| role.name = key.humanize }

    def claim_for(subject, kind: "organization_role", status: "matched", **more)
      Candidate.create!(source: @page, kind:, payload: { "name" => "Exodys" }, quote: "q", status:, subject:, **more)
    end

    def with_page(size)
      was = Api::DqReads::PAGE
      Api::DqReads.send(:remove_const, :PAGE)
      Api::DqReads.const_set(:PAGE, size)
      yield
    ensure
      Api::DqReads.send(:remove_const, :PAGE)
      Api::DqReads.const_set(:PAGE, was)
    end

    def count_queries(&)
      count = 0
      ActiveSupport::Notifications.subscribed(->(*, payload) { count += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) }, "sql.active_record", &)
      count
    end
end
