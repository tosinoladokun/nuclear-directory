require "test_helper"
require_relative "support/dummy_plugin"

# Tosin, 27 Dec 2026: every description says what the company does in nuclear; one that doesn't never reaches him.
class DataQuality::NuclearWorkTest < ActiveSupport::TestCase
  # Data Quality's real descriptions (27 Dec): [ name, description, has a nuclear word once the name is out ].
  WORDS = [
    [ "Allegheny Electric Cooperative", "Supplies power to 14 rural electric cooperatives in Pennsylvania and New Jersey. It owns 10% of the Susquehanna nuclear plant.", true ],
    [ "Centrus Energy", "Company that supplies enriched uranium fuel for nuclear power plants and is expanding HALEU production.", true ],
    [ "Luna Innovations", "Worked to develop a fiber optic system that monitors dry casks, to make storing and transporting spent nuclear fuel safer, under a US Energy Department award from 2023 to 2024.", true ],
    [ "H3D", "Maker of CZT gamma-ray imaging spectrometers for radiation detection.", true ],
    [ "MillenniTEK", "Advanced materials manufacturer for the energy sector, including neutron absorbers and gamma/neutron shielding.", true ],
    [ "Last Energy", "A developer of next generation micro modular PWR power plants.", true ],
    [ "TRISO-X", "X-energy fuel company building the TRISO-X fuel fabrication plant in Oak Ridge, Tennessee.", true ],
    [ "Nuclearn", "Nuclearn connects them all, from CAP screening to 50.59s, work packages, P&IDs and procurement.", false ],
    [ "CompRex", "CompRex offers custom compact heat exchanger and heat exchanger reactor solutions for operation at extremely high temperature and/or high pressure conditions.", true ],
    [ "Kewaunee Solutions, Inc.", "NRC approved the indirect transfer of the Kewaunee Power Station license to this company.", true ],
    [ "Entergy", "We manage and maintain an electric power transmission system that spans approximately 114,000 square miles with 16,100 circuit miles of transmission lines.", false ],
    [ "Alabama Power", "Electric utility in Alabama, part of Southern Company, that owns Plant Farley.", false ],
    [ "Nuclear Fuel Services", "Nuclear Fuel Services makes nuclear fuel for the US Navy.", true ],
    [ "Acme", "A maker of microreactors and radioisotope batteries.", true ],
    [ "Acme", "Makes nrc cards and smrt boards.", false ]
  ].freeze

  # Answers the description question only; approves every claim it verifies.
  class Checker
    attr_reader :asked

    def initialize(says: true, reason: "It names the work.") = (@says, @reason, @asked = says, reason, [])
    def call(_candidate) = DataQuality::Verdict.new(outcome: :publish, confidence: 0.9, reason: "ok")

    def nuclear_work(candidates, run:)
      @asked.concat(candidates.map(&:id))
      @says.nil? ? {} : candidates.to_h { |claim| [ claim.id, [ @says, @reason ] ] }
    end
  end

  setup do
    @source = Source.create!(url: DummyPlugin::URL, source_kind: "dummy", crawl_status: "ok", content_text: DummyPlugin::TEXT)
    # An earlier batch, so this one isn't the source kind's first.
    Candidate.create!(source: @source, crawl_run: CrawlRun.create!(stage: "extract", source_kind: "dummy", status: "succeeded"), kind: "organization", payload: { "name" => "Old" }, status: "rejected")
    @company = Organization.create!(name: "Acme Nuclear", verification_status: "verified", verified_by: "agent:seed")
  end

  def claim(description, **attrs)
    Candidate.create!(source: @source, crawl_run: CrawlRun.create!(stage: "extract", source_kind: "dummy", status: "succeeded"), kind: "organization",
      payload: { "name" => "Acme Nuclear", "description" => description }, quote: "Acme Nuclear and NewCo Fission signed", status: "matched",
      subject_type: "Organization", subject_id: @company.id, **attrs)
  end

  def verify(checker) = DataQuality::Pipeline.run("dummy", plugin: DummyPlugin.new, verifier: checker, only: "verify")
  def held(claim) = DataQuality::NuclearWork.held_reason(claim.reload)

  test "a nuclear word counts once the company's own names are out, whole" do
    WORDS.each { |name, description, expected| assert_equal expected, DataQuality::NuclearWork.words?(description, [ name ]), description }
  end

  test "held until the checker says yes; then it's his, and approving it works" do
    good = claim("Makes pumps for nuclear plants.")
    assert_equal DataQuality::NuclearWork::WAITING, held(good)
    assert_equal "dq", DataQuality::Review.inbox_kind(good)

    verify(checker = Checker.new)
    assert_equal [ good.id ], checker.asked
    assert_nil held(good)
    assert_equal "change", DataQuality::Review.inbox_kind(good)
    verify(checker)
    assert_equal [ good.id ], checker.asked, "answered once"

    assert DataQuality::Review.approve([ good.id ], by: "human:tosin").sole.ok?
    assert_equal "Makes pumps for nuclear plants.", @company.reload.description
  end

  test "a no holds it, and refuses an approval, until Data Quality overrules it with a reason; its earlier approve doesn't" do
    bad = claim("Makes heat exchanger reactors.")
    DataQuality::Recommendations.record("#{bad.id} approve: good quote", by: "human:dq")
    assert_equal "approve", bad.reload.dq_recommendation
    verify(Checker.new(says: false, reason: "A chemical reactor."))
    assert_match "A chemical reactor.", held(bad)
    assert_equal "dq", DataQuality::Review.inbox_kind(bad)
    assert_match "doesn't say what the company does in nuclear", DataQuality::Review.approve([ bad.id ], by: "human:tosin").sole.errors.sole
    assert_nil @company.reload.description

    DataQuality::Recommendations.record("#{bad.id} approve: it is for molten salt loops", by: "human:dq")
    assert_nil held(bad)
  end

  test "no nuclear word: the checker isn't asked, and Data Quality's approve doesn't release it; what he types is his" do
    bad = claim("Acme Nuclear connects work packages.")
    verify(checker = Checker.new)
    assert_empty checker.asked
    DataQuality::Recommendations.record("#{bad.id} approve: fine", by: "human:dq")
    assert_equal DataQuality::NuclearWork::NO_WORDS, held(bad)

    assert DataQuality::Review.edit_and_approve(bad.id, attributes: { "description" => "Software for plant crews." }, by: "human:tosin").ok?
    assert_equal "Software for plant crews.", @company.reload.description
  end

  test "changing or leaving out another field doesn't let a held description through; leaving the description out does" do
    bad = claim("Makes heat exchanger reactors.", payload: { "name" => "Acme Nuclear", "description" => "Makes heat exchanger reactors.", "founded_year" => 2019, "hq_city" => "Austin" })
    verify(Checker.new(says: false))
    edit = DataQuality::Review.edit_and_approve(bad.id, attributes: { "hq_city" => "Dallas", "description" => "Makes heat exchanger reactors." }, by: "human:tosin")
    assert_match DataQuality::NuclearWork::NO_WORDS, edit.errors.sole
    assert_not DataQuality::Review.approve_without(bad.id, keys: [ "hq_city" ], by: "human:tosin").ok?
    assert_equal "Austin", bad.reload.payload["hq_city"]
    assert_nil @company.reload.description

    assert DataQuality::Review.approve_without(bad.id, keys: [ "description" ], by: "human:tosin").ok?
    assert_equal [ nil, "Austin" ], @company.reload.values_at(:description, :hq_city)
  end

  test "one Data Quality let through is still let through when another field is left out" do
    bad = claim("Makes heat exchanger reactors.", payload: { "name" => "Acme Nuclear", "description" => "Makes heat exchanger reactors.", "hq_city" => "Austin" })
    verify(Checker.new(says: false))
    DataQuality::Recommendations.record("#{bad.id} approve: for molten salt loops", by: "human:dq")
    assert DataQuality::Review.approve_without(bad.id, keys: [ "hq_city" ], by: "human:tosin").ok?
    assert_equal "Makes heat exchanger reactors.", @company.reload.description
  end

  test "one waiting since before the rule stays his until the checker answers; one with no answer is asked again" do
    waiting = claim("Makes heat exchanger reactors.", nuclear_work: { "before_rule" => true })
    assert_nil held(waiting)
    verify(Checker.new(says: nil))
    assert_nil held(waiting)
    verify(Checker.new(says: false))
    assert held(waiting)
  end

  test "a failed question keeps the run's verdicts, and the description is asked about next run" do
    good = claim("Makes pumps for nuclear plants.")
    checker = Checker.new
    checker.define_singleton_method(:nuclear_work) { |*, **| raise "budget spent" }
    run = verify(checker)
    assert_equal "recommend_publish", good.reload.ai_recommendation
    assert_equal 1, CrawlRun.where(stage: "verify", source_kind: "dummy", status: "succeeded").order(:id).last.stats["descriptions_failed"], run.inspect
    assert_equal DataQuality::NuclearWork::WAITING, held(good)
    verify(Checker.new)
    assert_nil held(good)
  end

  test "a changed description is checked again, and one already in review is checked too" do
    changed = claim("Makes pumps for nuclear plants.", status: "needs_review")
    verify(Checker.new)
    assert_nil held(changed)
    changed.update!(payload: changed.payload.merge("description" => "Makes reactors."))
    assert_equal DataQuality::NuclearWork::WAITING, held(changed)
  end

  test "claims without a description aren't touched" do
    other = claim("x", payload: { "name" => "Acme Nuclear", "hq_city" => "Austin" })
    verify(checker = Checker.new)
    assert_empty checker.asked
    assert_nil other.reload.nuclear_work
  end
end
