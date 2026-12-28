require "test_helper"
load Rails.root.join("db/data/20261228040100_microreactor_technology.rb")

# Tosin, 27 Dec 2026: microreactor is its own technology under fission, beside smr.
class MicroreactorTechnologyTest < ActiveSupport::TestCase
  def run_it = MicroreactorTechnology.new(reason: "deploy abc1234, PR #1").tap(&:up)

  setup do
    @fission = Technology.create!(key: "fission", name: "Fission")
    @smr = Technology.create!(key: "smr", name: "Small modular reactor", description: "Fission reactor of roughly 300 MWe or less.", parent: @fission)
  end

  test "adds microreactor under fission, not smr, and says the 20 MW line on both; no company's tags change" do
    company = Organization.create!(name: "Last Energy", verification_status: "verified", verified_by: "human:tosin")
    OrganizationTechnology.create!(organization: company, technology: @smr, verification_status: "verified", verified_by: "human:tosin")

    assert_no_difference("OrganizationTechnology.count") { run_it }
    micro = Technology.find_by!(key: "microreactor")
    assert_equal [ "Microreactor", @fission ], [ micro.name, micro.parent ]
    assert_match "20 MW electric or less", micro.description
    assert_match "more than 20", @smr.reload.description
    assert_equal [ "smr" ], company.technologies.map(&:key)
  end

  test "a rerun changes nothing" do
    run_it
    assert_no_changes -> { Technology.order(:id).map(&:attributes) } do
      assert(run_it.output.all? { |line| line.include?("already") })
    end
  end
end
