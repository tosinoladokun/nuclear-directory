require "test_helper"

# #811: the Health page and Data Quality's endpoint.
class Admin::HealthTest < ActionDispatch::IntegrationTest
  TOKEN = "health-token"

  setup do
    sign_in_as users(:admin)
    Organization.create!(name: "No Role Co", verification_status: "pending", created_at: 2.days.ago)
  end

  test "the page lists the problems and the counts" do
    get admin_health_path
    assert_select "#health-list li", /pending companies have had no role/
    assert_select "#health-pending-without-role", PipelineHealth.new.counts["pending_without_role"].to_s
  end

  test "the data check: not run yet, then what's serious by name and each check beside the time before (#277)" do
    get admin_health_path
    assert_select "#health-audit-none", /6:30 Pacific/

    verified = { verification_status: "verified", verified_by: "human:tosin" }
    owner = Organization.create!(name: "Whole Owner", **verified)
    plant = Facility.create!(name: "Shared Plant", **verified)
    first = Organization.create!(name: "Twin Fuel Inc", **verified)
    travel_to(1.day.ago) { DataAudit.record! }
    second = Organization.create!(name: "Twin Fuel Company LLC Group", **verified)
    [ owner, first ].each { |company| FacilityRelationship.create!(organization: company, facility: plant, relationship_type: "owns", ownership_pct: 60, **verified) }
    DataAudit.record!

    get admin_health_path
    assert_select "#health-audit-serious li", text: "Twin Fuel Company LLC Group (new)"
    assert_select "#health-audit-serious li", text: "Shared Plant (new)"
    assert_select "#health-audit-serious a[href*='/#{second.id}']", minimum: 1
    assert_select "#health-audit-serious li", text: "Whole Owner owns Shared Plant (new)"
    assert_select "#health-audit-duplicate-company", "2"
    assert_select "#health-audit-duplicate-company + td", "0"
    get css_select("#health-audit-serious a").find { |link| link.text == "Whole Owner owns Shared Plant" }["href"]
    assert_response :success
  end

  test "Data Quality's endpoint returns the same, with the token" do
    ENV["DQ_AGENT_TOKEN_DIGEST"] = Digest::SHA256.hexdigest(TOKEN)
    get api_dq_health_path, headers: { "Authorization" => "Bearer #{TOKEN}" }
    assert_response :success
    assert_equal PipelineHealth.new.counts["pending_without_role"], response.parsed_body.dig("counts", "pending_without_role")
    assert(response.parsed_body["problems"].any? { |problem| problem.include?("no role") })
    assert_nil response.parsed_body.fetch("data_check"), "no check yet"

    travel_to(1.day.ago) { DataAudit.record! }
    twins = [ "Twin Fuel Inc", "Twin Fuel Holdings" ].map { |name| Organization.create!(name:, verification_status: "verified", verified_by: "human:tosin") }
    DataAudit.record!
    get api_dq_health_path, headers: { "Authorization" => "Bearer #{TOKEN}" }
    check = response.parsed_body["data_check"]
    assert_equal DataAudit.latest.updated_at.as_json, check["ran_at"]
    assert_equal DataAudit::LEVELS.values.flatten, check["checks"].pluck("key")
    twice = check["checks"].find { |row| row["key"] == "duplicate-company" }
    assert_equal({ "level" => "high", "count" => 2, "before" => 0, "records_from" => "check" }, twice.slice("level", "count", "before", "records_from"))
    assert_equal twins.map { |company| { "type" => "Organization", "id" => company.id, "name" => company.name, "new" => true } }, twice["records"]

    get api_dq_health_path
    assert_response :unauthorized
  ensure
    ENV.delete("DQ_AGENT_TOKEN_DIGEST")
  end

  test "Data Quality's pass: off shows one Turn on button with a confirmation; on shows one Turn off button, Pacific times (#998, Design)" do
    get admin_health_path
    assert_select "#health-dq-pass-state", /\AOff\.\z/
    assert_select "section[aria-labelledby=health-dq-pass] p", text: /Each night at \d{1,2}:30 [ap]\.m\. Pacific/
    assert_select "#dq-pass-on button.nd-btn--primary[data-turbo-confirm]", "Turn on"
    assert_select "#dq-pass-off", false
    assert_select "section[aria-labelledby=health-dq-pass] [aria-pressed]", false

    patch admin_health_dq_pass_path, params: { on: "1" }
    assert_redirected_to admin_health_path
    assert_match(/runs each night at \d{1,2}:30 [ap]\.m\. Pacific/, flash[:notice])
    assert DqPass.on?
    assert_equal users(:admin).actor, Switch.find_by!(key: DqPass::KEY).changed_by

    get admin_health_path
    assert_select "#health-dq-pass-state", /\AOn, since \d{1,2} \w{3} \d\d:\d\d PT\. First run tonight\./
    assert_select "#dq-pass-off button.nd-btn--outline:not([data-turbo-confirm])", "Turn off"
    assert_select "#dq-pass-on", false

    patch admin_health_dq_pass_path, params: { on: "0" }
    assert_not DqPass.on?
  end

  test "the nightly time reads in Pacific: 2:30 a.m. in winter, 3:30 a.m. in summer (#998, Design)" do
    assert_equal "2:30 a.m.", DqPass.run_time_pacific(now: Time.utc(2026, 12, 2, 12))
    assert_equal "3:30 a.m.", DqPass.run_time_pacific(now: Time.utc(2027, 7, 2, 12))
  end

  test "the switch needs a signed-in admin (#998)" do
    sign_out
    patch admin_health_dq_pass_path, params: { on: "1" }
    assert_not DqPass.on?
  end

  test "the admin layout turns off Turbo's hover prefetch, so a mouse across the nav fetches nothing (#1026)" do
    get admin_health_path
    assert_select "head meta[name='turbo-prefetch'][content='false']", 1
  end
end
