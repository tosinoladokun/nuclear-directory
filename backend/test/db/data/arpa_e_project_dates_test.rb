require "test_helper"
load Rails.root.join("db/data/20261231233000_arpa_e_project_dates.rb")

# Three awards and a waiting claim as they are in production, from the pinned lists.
class ArpaEProjectDatesTest < ActiveSupport::TestCase
  Step = ArpaEProjectDates

  setup do
    funder = Organization.create!(name: "Advanced Research Projects Agency-Energy")
    company = Organization.create!(name: "ARPA-E awardee")
    @link = Relationship.create!(from_organization: funder, to_organization: company, relationship_type: "funds", verification_status: "verified",
      verified_by: "human:tosin", verified_at: Time.current)
    @later, @edited, @rejected = Step::AWARDS.first(3).map { |id, page, from| award(id, page, from) }
    @renamed = award(255, Step::RENAMED[1], "2026-10-29")
    @claim = claim(*Step::WAITING.first.first(3))
  end

  def award(id, page, starts_on)
    DealTerm.create!(id:, link: @link, term_type: "award", external_id: Step::PAGES + page, amount_usd: 1_000_000, starts_on:,
      verification_status: "verified", verified_by: "human:tosin", verified_at: Time.current)
  end

  def claim(id, page, starts_on)
    source = Source.create!(url: Step::PAGES + page, source_kind: "arpa_e_projects", crawl_status: "ok")
    Candidate.create!(id:, source:, kind: "deal_term", status: "needs_review", quote: "Project: X",
      payload: { "external_id" => source.url, "starts_on" => starts_on, "amount_usd" => "5" })
  end

  def run_it = Step.new(reason: "deploy abc1234, PR #1").tap(&:up).output

  test "the lists: 105 awards and 4 claims, each once, every end after its start" do
    assert_equal [ 105, 4 ], [ Step::AWARDS.size, Step::WAITING.size ]
    rows = Step::AWARDS + Step::WAITING
    assert_equal [ 109, 109 ], [ rows.map(&:first).uniq.size, rows.map(&:second).uniq.size ]
    assert rows.all? { |_, _, from, starts, ends| from != starts && Date.iso8601(ends) > Date.iso8601(starts) }
  end

  test "an award takes the project's dates as Tosin's decision, with its history; a rerun changes nothing" do
    _, _, from, starts, ends = Step::AWARDS.first
    output = run_it
    assert_equal [ starts, ends, "verified" ], [ @later.reload.starts_on.to_s, @later.ends_on.to_s, @later.verification_status ]
    event = VerificationEvent.where(subject: @later).order(:id).last
    assert_equal [ "human:tosin", [ from, starts ], [ nil, ends ] ], [ event.by, *event.changed_values.values_at("starts_on", "ends_on") ]
    assert_includes output, "Gave 3 of 105 ARPA-E awards their project's own start and end dates"

    assert_no_difference("VerificationEvent.count") { assert_includes run_it, "Gave 0 of 105 ARPA-E awards their project's own start and end dates" }
  end

  test "an award a person changed, took off or moved since is left as it is and named" do
    @edited.update_columns(starts_on: "2020-02-02")
    @rejected.update_columns(verification_status: "unpublished")
    output = run_it.join("\n")
    assert_equal [ Date.new(2020, 2, 2), nil ], [ @edited.reload.starts_on, @edited.ends_on ]
    assert_nil @rejected.reload.ends_on
    assert_match "Skipped award #{@edited.id} (#{Step::AWARDS[1][1]}): its dates are now 2020-02-02 to no end", output
    assert_match "Skipped award #{@rejected.id} (#{Step::AWARDS[2][1]}): it is unpublished, not published", output
  end

  test "a waiting claim takes the dates and still waits; a decided one is left" do
    _, _, from, starts, ends = Step::WAITING.first
    run_it
    assert_equal [ starts, ends, "needs_review" ], [ *@claim.reload.payload.values_at("starts_on", "ends_on"), @claim.status ]

    @claim.update_columns(status: "merged", payload: @claim.payload.except("ends_on").merge("starts_on" => from))
    assert_match "Skipped claim #{@claim.id} (#{Step::WAITING.first[1]}): it is merged, no longer waiting", run_it.join("\n")
    assert_equal from, @claim.reload.payload["starts_on"]
  end

  test "Westinghouse's award follows its renamed page, keeping its amount and date; not onto an address already taken" do
    run_it
    assert_equal [ Step::PAGES + Step::RENAMED[2], Date.new(2026, 10, 29), nil, 1_000_000 ],
      [ @renamed.reload.external_id, @renamed.starts_on, @renamed.ends_on, @renamed.amount_usd.to_i ]

    @renamed.update_columns(external_id: Step::PAGES + Step::RENAMED[1])
    taken = award(9999, Step::RENAMED[2], "2026-10-29")
    assert_match "award #{taken.id} already has the new address", run_it.join("\n")
    assert_equal Step::PAGES + Step::RENAMED[1], @renamed.reload.external_id
  end
end
