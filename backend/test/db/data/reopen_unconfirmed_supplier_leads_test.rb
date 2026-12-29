require "test_helper"
load Rails.root.join("db/data/20261229010000_reopen_unconfirmed_supplier_leads.rb")

class ReopenUnconfirmedSupplierLeadsTest < ActiveSupport::TestCase
  Step = ReopenUnconfirmedSupplierLeads

  def closed(id, reason: "Couldn't confirm: No company name to look for (tried 4 times over a month)")
    Lead.where(id:).delete_all
    lead = Lead.sighted!(name: "https://supplier#{id}.example", kind: "company", key: "gain-2026-08:#{id}", label: "Lead list")
    lead.update_columns(id:, status: "ignored", find_attempts: 4, next_find_at: nil, reason:, decided_by: "agent:lead_finder", decided_at: 1.day.ago)
    Lead.find(id)
  end

  def run_it = Step.new(reason: "deploy abc1234, PR #1").tap(&:up).output.join("\n")

  test "reopens the pinned leads 20 a night with two tries left; a person's no and a rerun change nothing" do
    leads = Step::LEAD_IDS.first(21).map { |id| closed(id) }
    said_no = closed(Step::LEAD_IDS[21], reason: "Said no")
    nuclearis = closed(124)
    by_hand = closed(Step::LEAD_IDS[22], reason: "Couldn't confirm its US operations")
    by_hand.update_columns(decided_by: "human:tosin")

    output = run_it
    assert_includes output, "Reopened 21 of 66 leads, 20 a night"
    leads.each(&:reload)
    assert(leads.all? { |lead| lead.status_researching? && lead.find_attempts == 2 })
    assert_equal 20, LeadFinding.due(now: 1.hour.from_now).where(id: leads.map(&:id)).count
    assert_equal 21, LeadFinding.due(now: 25.hours.from_now).where(id: leads.map(&:id)).count
    assert_equal [ "ignored" ], [ said_no, nuclearis, by_hand ].map { |lead| lead.reload.status }.uniq
    assert_equal "human:tosin", by_hand.decided_by

    assert_includes run_it, "Reopened 0 of 66 leads"
    assert_equal leads.first.next_find_at, leads.first.reload.next_find_at
  end
end
