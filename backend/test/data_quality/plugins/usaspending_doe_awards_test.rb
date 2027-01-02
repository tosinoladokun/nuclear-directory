require "test_helper"
require_relative "../support/dummy_plugin"

# DOE awards from USAspending.gov (#123). The API's answers below are real
# awards, as its award search returned them on 15 Oct 2026.
class DataQuality::Plugins::UsaspendingDoeAwardsTest < ActiveSupport::TestCase
  include ReviewHelpers
  Plugin = DataQuality::Plugins::UsaspendingDoeAwards

  XENERGY = { "Award ID" => "DENE0009040", "Recipient Name" => "X ENERGY, LLC", "Award Amount" => 921717024.0, "Start Date" => "2021-02-02",
    "End Date" => "2027-12-31", "CFDA Number" => "81.121", "Description" => "COMPETITIVE COOPERATIVE AGREEMENT: ADVANCED REACTOR DEMONSTRATION",
    "generated_internal_id" => "ASST_NON_DENE0009040_089", "recipient_id" => "f9fe06c2-ab7c-7749-c30e-039c19d3a4c6-R" }.freeze
  NUSCALE = { "Award ID" => "DENE0008928", "Recipient Name" => "NUSCALE POWER LLC", "Award Amount" => 262655693.0, "Start Date" => "2019-12-20",
    "End Date" => "2025-12-31", "CFDA Number" => "81.121", "Description" => "NUSCALE SMR FIRST-OF-A-KIND ENGINEERING",
    "generated_internal_id" => "ASST_NON_DENE0008928_089", "recipient_id" => "0c1d2e3f-0000-0000-0000-000000000001-R" }.freeze
  CENTRUS = [
    { "Award ID" => "89243223CNE000030", "Recipient Name" => "AMERICAN CENTRIFUGE OPERATING, LLC", "Award Amount" => 332041412.48,
      "Start Date" => "2022-11-30", "End Date" => "2026-10-15", "Description" => "HIGH ASSAY LOW ENRICHED URANIUM (HALEU) CASCADE DEMO",
      "generated_internal_id" => "CONT_AWD_89243223CNE000030_8900_-NONE-_-NONE-", "recipient_id" => "d527144c-7fea-82ff-aff0-e95e5fd6e488-C" },
    { "Award ID" => "89303519CNE000005", "Recipient Name" => "AMERICAN CENTRIFUGE OPERATING, LLC", "Award Amount" => 172974295.69,
      "Start Date" => "2019-05-31", "End Date" => "2023-04-30", "Description" => "LETTER CONTRACT TO FACILITATE THE DEMONSTRATION OF HALEU",
      "generated_internal_id" => "CONT_AWD_89303519CNE000005_8900_-NONE-_-NONE-", "recipient_id" => "d527144c-7fea-82ff-aff0-e95e5fd6e488-C" }
  ].freeze

  setup do
    stub_request(:get, "https://api.usaspending.gov/robots.txt").to_return(status: 404)
    @answers = {
      # The R&D search has two pages; the second repeats X-energy, as another search might.
      [ "nuclear_energy_rd", 1 ] => { "results" => [ XENERGY ], "page_metadata" => { "page" => 1, "hasNext" => true } },
      [ "nuclear_energy_rd", 2 ] => { "results" => [ NUSCALE, XENERGY ], "page_metadata" => { "page" => 2, "hasNext" => false } },
      [ "haleu_fuel_contracts", 1 ] => { "results" => CENTRUS, "page_metadata" => { "page" => 1, "hasNext" => false } },
      [ "fusion", 1 ] => { "results" => [], "page_metadata" => { "page" => 1, "hasNext" => false } },
      [ "small_business", 1 ] => { "results" => [], "page_metadata" => { "page" => 1, "hasNext" => false } },
      [ "nuclear_contracts", 1 ] => { "results" => [], "page_metadata" => { "page" => 1, "hasNext" => false } },
      [ "nuclear_grants", 1 ] => { "results" => [], "page_metadata" => { "page" => 1, "hasNext" => false } }
    }
    @requests = []
    stub_request(:post, Plugin::API_URL).to_return do |request|
      body = JSON.parse(request.body)
      @requests << body
      search = Plugin::SEARCHES.find do |_, filters|
        filters.slice(:program_numbers, :keywords, :award_type_codes).all? { |key, value| body["filters"][key.to_s] == value } &&
          filters.key?(:program_numbers) == body["filters"].key?("program_numbers")
      end.first
      { body: @answers.fetch([ search, body["page"] ]).to_json, headers: { "Content-Type" => "application/json" } }
    end
  end

  def plugin = Plugin.new(fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { }))
  def crawl! = plugin.crawl(CrawlRun.create!(stage: "crawl", source_kind: "usaspending_doe_awards"))
  def recipient(id) = Source.find_by!(url: "https://www.usaspending.gov/recipient/#{id}/latest")

  test "asks for DOE's awards to businesses, $1M or more, active in the last five years, in each search" do
    crawl!

    first = @requests.first
    assert_equal [ { "type" => "awarding", "tier" => "toptier", "name" => "Department of Energy" } ], first["filters"]["agencies"]
    assert_equal [ "category_business" ], first["filters"]["recipient_type_names"]
    assert_equal [ { "lower_bound" => 1_000_000 } ], first["filters"]["award_amounts"]
    assert_equal 5.years.ago.to_date.iso8601, first["filters"]["time_period"].first["start_date"]
    assert_equal [ [ "81.121" ], [ "81.121" ], nil, [ "81.049" ], [ "81.049" ], nil, nil ], @requests.map { |body| body["filters"]["program_numbers"] }
    assert_includes @requests.find { |body| body["filters"]["award_type_codes"] == Plugin::CONTRACTS }["fields"], "Award Amount"
  end

  test "stores each recipient's awards as rows on its USAspending page, each award once" do
    stats = crawl!

    assert_equal({ "api" => "ok", "awards" => 4, "recipients" => 3, "changed" => 3, "no_recipient_id" => 0 }, stats)
    centrus = CSV.parse(recipient("d527144c-7fea-82ff-aff0-e95e5fd6e488-C").content_text, headers: true)
    assert_equal [ "89303519CNE000005", "89243223CNE000030" ], centrus.map { |row| row["award_id"] }, "oldest first"
    assert_equal({ "amount_usd" => "332041412.48", "start_date" => "2022-11-30", "award_type" => "contract", "search" => "haleu_fuel_contracts",
      "award_url" => "https://www.usaspending.gov/award/CONT_AWD_89243223CNE000030_8900_-NONE-_-NONE-" },
      centrus[1].to_h.slice("amount_usd", "start_date", "award_type", "search", "award_url"))
    xenergy = CSV.parse(recipient(XENERGY["recipient_id"]).content_text, headers: true)
    assert_equal [ "DENE0009040" ], xenergy.map { |row| row["award_id"] }, "found on two pages, stored once"
    assert_equal [ "assistance", "81.121" ], xenergy.first.to_h.values_at("award_type", "assistance_listing")
    assert Source.find_by!(url: Plugin::API_URL).crawl_ok?
  end

  test "asks at most once a day, and an unchanged answer changes no source" do
    crawl!
    assert_equal({ "api" => "skipped_recent" }, crawl!)

    travel 1.day do
      assert_equal 0, crawl!["changed"]
      # Still read today: safe classes' G5 asks that a claim's page was in the latest crawl's answer.
      assert_equal Time.current.to_i, recipient(XENERGY["recipient_id"]).fetched_at.to_i
    end
  end

  test "a block is recorded on the API's source and stops the crawl; nothing else changes" do
    stub_request(:post, Plugin::API_URL).to_return(status: 403, headers: { "Server" => "AkamaiGHost" })

    assert_equal({ "api" => "blocked" }, crawl!)

    index = Source.find_by!(url: Plugin::API_URL)
    assert_equal [ "blocked", 1 ], [ index.crawl_status, index.blocked_streak ]
    assert_equal 0, Source.where(source_kind: "usaspending_doe_awards").count
  end

  test "each recipient is a company and one 'DOE funds' link, its description summing up the awards" do
    crawl!
    candidates = plugin.extract(recipient("d527144c-7fea-82ff-aff0-e95e5fd6e488-C"), nil)

    company, link, *terms = candidates
    assert_equal({ "name" => "American Centrifuge Operating", "aliases" => [ "AMERICAN CENTRIFUGE OPERATING, LLC" ] }, company[:payload],
      "a readable name, the award's spelling kept as an alias (DATA.md D1, #302)")
    assert_equal({ "from_organization" => { "name" => "U.S. Department of Energy" }, "to_organization" => { "name" => "AMERICAN CENTRIFUGE OPERATING, LLC" },
      "relationship_type" => "funds", "started_on" => "2019-05-31",
      "description" => "2 awards from the U.S. Department of Energy totaling $505.0 million (first in 2019, latest in 2022): " \
        "89243223CNE000030 and 89303519CNE000005." },
      link[:payload])
    assert_includes recipient("d527144c-7fea-82ff-aff0-e95e5fd6e488-C").content_text, link[:quote], "quotes its largest award's row"
    assert plugin.quote_in_source?(recipient("d527144c-7fea-82ff-aff0-e95e5fd6e488-C"), link[:quote])

    # Each award is a term under the link (#256), quoting its own row.
    assert_equal [ "deal_term" ] * 2, terms.map { |claim| claim[:kind] }
    assert_equal [ "award" ], terms.map { |claim| claim[:payload]["term_type"] }.uniq
    assert_equal "U.S. Department of Energy", terms.first[:payload].dig("from_organization", "name")
    assert(terms.all? { |claim| claim[:payload]["external_id"].present? && plugin.quote_in_source?(recipient("d527144c-7fea-82ff-aff0-e95e5fd6e488-C"), claim[:quote]) })
  end

  test "amounts read in millions or billions, and one award in the singular" do
    sfr = XENERGY.merge("Award ID" => "DENE0009054", "Recipient Name" => "US SFR OWNER LLC", "Award Amount" => 1696938130.8,
      "Start Date" => "2021-05-03", "generated_internal_id" => "ASST_NON_DENE0009054_089", "recipient_id" => "f2ee71d1-f98c-1314-b5c5-15f284a7d648-R")
    @answers[[ "nuclear_energy_rd", 2 ]] = { "results" => [ sfr ], "page_metadata" => { "hasNext" => false } }
    crawl!

    assert_equal "1 award from the U.S. Department of Energy totaling $921.7 million (2021): DENE0009040.",
      plugin.extract(recipient(XENERGY["recipient_id"]), nil).find { |claim| claim[:kind] == "relationship" }[:payload]["description"]
    assert_equal "1 award from the U.S. Department of Energy totaling $1.7 billion (2021): DENE0009054.",
      plugin.extract(recipient(sfr["recipient_id"]), nil).find { |claim| claim[:kind] == "relationship" }[:payload]["description"]
  end

  # Real descriptions from the fusion search on 15 Oct 2026.
  FUSION_KEPT = [ "STABLE, LOW-LOSS JOINTS FOR HTS FUSION MAGNETS", "PULSED HIGH TEMPERATURE SUPERCONDUCTING CENTRAL SOLENOID FOR REVOLUTIONIZING TOKAMAKS",
    "THE DIII-D NATIONAL FUSION PROGRAM AND ADVANCED FUSION TECHNOLOGY RESEARCH AND DEVELOPMENT", "PLASMA ELECTRODE POCKELS CELLS FOR INERTIAL FUSION FACILITIES",
    "A BROADBAND 693 GHZ TRAVELING WAVE TUBE FOR BURNING PLASMA DIAGNOSTICS IN FUSION REACTORS", "ADDITIVE MANUFACTURE OF GRCOP WAVEGUIDES FOR FUSION" ].freeze
  FUSION_DROPPED = [ "A FUSION MACHINE LEARNING DATA SCIENCE PLATFORM TO SUPPORT THE DESIGN AND SAFE OPERATION OF A FUSION PILOT PLANT",
    "RECREATING FUSION PLASMA DYNAMICS ON ANINTERMEDIATE SCALE QUANTUM PROCESSOR",
    "INTEGRATED, INTEROPERABLE SOFTWARE ENVIRONMENT FOR FUSION SIMULATION AND DATA ANALYSIS TOOLS",
    "AUTOMATED 3D DATA FUSION SURVEYS ON SPOT ROBOT FOR NEXT GENERATION PLANT MONITORING",
    "FUSION OF INCOMPATIBLE THERMOPLASTICS BY ADAPTING VITRIMER CONCEPT", "RESISTIVE DCON AND BEYOND" ].freeze

  test "the fusion search keeps awards for fusion energy work, not ones that only mention fusion" do
    awards = (FUSION_KEPT + FUSION_DROPPED).each_with_index.map do |description, n|
      XENERGY.merge("Award ID" => "DESC#{n}", "Recipient Name" => "FUSION CO #{n}", "Description" => description,
        "generated_internal_id" => "ASST_NON_DESC#{n}_089", "recipient_id" => "00000000-0000-0000-0000-#{n.to_s.rjust(12, '0')}-R")
    end
    @answers[[ "fusion", 1 ]] = { "results" => awards, "page_metadata" => { "hasNext" => false } }

    crawl!

    kept = Source.where(source_kind: "usaspending_doe_awards").flat_map { |source| CSV.parse(source.content_text, headers: true).select { |row| row["search"] == "fusion" } }
    assert_equal FUSION_KEPT.sort, kept.map { |row| row["description"] }.sort
    assert recipient(XENERGY["recipient_id"]), "the other searches are unaffected"
  end

  # Real descriptions from DOE's Office of Science grants to businesses, 23 Oct 2026.
  SMALL_KEPT = [ "ELECTRODEPOSITED OVERLAYS FOR IMPROVED DURABILITY OF NUCLEAR REACTORS", "CORROSION SENSORS FOR MOLTEN SALT REACTORS",
    "COMMERCIALIZATION OF MPFD SYSTEMS FOR ADVANCED REACTOR INSTRUMENTATION" ].freeze
  SMALL_DROPPED = [ "NOVEL PROBE OF OXYGEN AND ITS ISOTOPES FOR MILLIMETER-SCALE MEASUREMENTS OF SOIL DYNAMICS",
    "HIGH PERFORMANCE GLASS SCINTILLATORS FOR NUCLEAR PHYSICS EXPERIMENTS",
    "MOLTEN SALT THERMAL ENERGY STORAGE FOR CONCENTRATING SOLAR POWER", "LOW-COST MOLTEN SALT PUMPS FOR INDUSTRIAL HEAT" ].freeze

  test "small-business grants from $100,000, kept only for nuclear energy work (#125)" do
    awards = (SMALL_KEPT + SMALL_DROPPED).each_with_index.map do |description, n|
      XENERGY.merge("Award ID" => "SB#{n}", "Recipient Name" => "SMALL CO #{n}", "Award Amount" => 1_100_000, "Description" => description,
        "generated_internal_id" => "ASST_NON_SB#{n}_089", "recipient_id" => "00000000-0000-0000-0000-#{(n + 50).to_s.rjust(12, '0')}-R")
    end
    @answers[[ "small_business", 1 ]] = { "results" => awards, "page_metadata" => { "hasNext" => false } }

    crawl!

    small = @requests.find { |body| body["filters"]["keywords"]&.include?("TRISO") }
    assert_equal [ { "lower_bound" => 100_000 } ], small["filters"]["award_amounts"]
    refute small["filters"].key?("min_amount")
    kept = Source.where(source_kind: "usaspending_doe_awards").flat_map { |source| CSV.parse(source.content_text, headers: true).select { |row| row["search"] == "small_business" } }
    assert_equal SMALL_KEPT.sort, kept.map { |row| row["description"] }.sort
    small = Source.find_by!(url: "https://www.usaspending.gov/recipient/00000000-0000-0000-0000-000000000050-R/latest")
    assert_equal Plugin::SMALL_BUSINESS_HOLD, plugin.hold_for_review(Candidate.new(kind: "relationship", source: small))
    assert_nil plugin.hold_for_review(Candidate.new(kind: "relationship", source: recipient(XENERGY["recipient_id"])))
    mixed = Source.new(content_text: CSV.generate { |csv| csv << Plugin::COLUMNS; csv << Plugin::COLUMNS.map { |c| c == "search" ? "nuclear_energy_rd" : "x" }; csv << Plugin::COLUMNS.map { |c| c == "search" ? "small_business" : "x" } })
    assert_equal Plugin::SMALL_BUSINESS_HOLD, plugin.hold_for_review(Candidate.new(kind: "relationship", source: mixed)), "mixed searches are held too"
  end

  test "at most 15 new recipients a night, largest awards first; the rest the next nights; ones read before always" do
    sources = 20.times.map do |n|
      csv = CSV.generate do |rows|
        rows << Plugin::COLUMNS
        rows << Plugin::COLUMNS.map { |c| { "award_id" => "A#{n}", "recipient_name" => "CO #{n} INC", "amount_usd" => (1_000_000 * (n + 1)).to_s,
          "start_date" => "2024-01-01", "search" => "nuclear_energy_rd", "award_url" => "https://www.usaspending.gov/award/A#{n}",
          "generated_award_id" => "A#{n}", "recipient_id" => "r#{n}" }.fetch(c, nil) }
      end
      Source.create!(url: "https://www.usaspending.gov/recipient/r#{n}/latest", source_kind: "usaspending_doe_awards", crawl_status: "ok",
        content_text: csv, content_sha256: Digest::SHA256.hexdigest(csv))
    end
    extract = -> { DataQuality::Stages::Extract.call(plugin:) }

    first = extract.()
    assert_equal 5, first.stats["deferred"]
    read = sources.select { |source| source.reload.extracted_sha256.present? }
    assert_equal (5..19).map { |n| "r#{n}" }.sort, read.map { |source| source.url[%r{recipient/(r\d+)}, 1] }.sort, "largest totals first"

    second = extract.()
    assert_nil second.stats["deferred"]
    assert sources.all? { |source| source.reload.extracted_sha256.present? }
  end

  test "a search with more awards than the pages read stores nothing, so the snapshots stay whole" do
    crawl!
    before = recipient(XENERGY["recipient_id"]).content_text
    page = { "results" => [ XENERGY.merge("Award ID" => "DENE0000001", "generated_internal_id" => "ASST_NON_DENE0000001_089") ],
      "page_metadata" => { "hasNext" => true } }
    (1..Plugin::MAX_PAGES).each { |n| @answers[[ "nuclear_energy_rd", n ]] = page }
    @requests.clear

    travel 1.day do
      assert_equal({ "api" => "error" }, crawl!)
    end

    assert_equal Plugin::MAX_PAGES, @requests.size, "the page limit holds"
    assert_equal before, recipient(XENERGY["recipient_id"]).content_text
    assert_match(/more than 1000 awards/, Source.find_by!(url: Plugin::API_URL).status_reason)
  end

  test "a crawl that stops while storing records nothing, so a rerun the same day stores every recipient" do
    stored = 0
    original = Source.instance_method(:update!)
    failing = lambda do |*args, **kwargs|
      raise ActiveRecord::StatementInvalid, "worker stopped" if url.include?("/recipient/") && (stored += 1) == 2

      original.bind_call(self, *args, **kwargs)
    end
    Source.define_method(:update!, failing)
    begin
      assert_raises(ActiveRecord::StatementInvalid) { crawl! }
    ensure
      Source.define_method(:update!, original)
    end

    assert_nil Source.find_by(url: Plugin::API_URL)&.fetched_at, "the day's fetch isn't recorded"
    assert_equal 0, Source.where(source_kind: "usaspending_doe_awards").where.not(content_text: nil).count, "nor half the recipients"

    assert_equal [ "ok", 3 ], crawl!.values_at("api", "recipients")
    assert_equal 3, Source.where(source_kind: "usaspending_doe_awards").where.not(content_text: nil).count
  end

  test "an award without a recipient ID is counted and left out; the others are stored" do
    @answers[[ "nuclear_energy_rd", 2 ]] = { "results" => [ NUSCALE.merge("recipient_id" => nil) ], "page_metadata" => { "hasNext" => false } }

    stats = crawl!

    assert_equal [ 2, 1 ], stats.values_at("recipients", "no_recipient_id")
    assert_equal 2, Source.where(source_kind: "usaspending_doe_awards").count
    assert recipient(XENERGY["recipient_id"])
  end

  test "an answer that never came is recorded without an HTTP status" do
    stub_request(:post, Plugin::API_URL).to_timeout

    assert_equal({ "api" => "error" }, crawl!)

    index = Source.find_by!(url: Plugin::API_URL)
    assert_nil index.http_status
    assert index.status_reason.present?
  end

  test "the verifier sees the recipient's whole table, header included, however long" do
    awards = (1..40).map do |n|
      XENERGY.merge("Award ID" => "DENE#{n.to_s.rjust(7, '0')}", "Award Amount" => 1_000_000.0 + n, "Start Date" => "2021-01-#{(n % 28 + 1).to_s.rjust(2, '0')}",
        "generated_internal_id" => "ASST_NON_DENE#{n}_089")
    end
    @answers[[ "nuclear_energy_rd", 2 ]] = { "results" => awards, "page_metadata" => { "hasNext" => false } }
    crawl!
    source = recipient(XENERGY["recipient_id"])
    link = plugin.extract(source, nil).last
    assert_operator source.content_text.length, :>, 3_000 + link[:quote].length, "longer than the default passage"

    context = plugin.verification_context(source, link[:quote])

    header, table = context.split("\n", 2)
    assert_equal "41 awards, one per row after the header line:", header, "the count is said, so the header isn't taken for an award (#302)"
    assert table.start_with?(Plugin::COLUMNS.join(","))
    assert_equal 41, CSV.parse(table, headers: true).size
  end

  test "a crawl rewords claims still open from an earlier one, once, with no shell step (#302)" do
    crawl!
    source = recipient(XENERGY["recipient_id"])
    old = Candidate.create!(source:, kind: "relationship", quote: "q", status: "new",
      payload: { "description" => "1 award from the U.S. Department of Energy totaling $921.7 million, 2021: DENE0009040." })

    stats = plugin.crawl(nil)

    assert_equal 1, stats["reworded"]
    assert_equal "1 award from the U.S. Department of Energy totaling $921.7 million (2021): DENE0009040.", old.reload.payload["description"]
    assert_match "Reworded for #302", old.notes
    assert_empty plugin.refresh_open_claims, "a second run finds nothing to change"
  end

  test "a pending company two claims share is named after the brand they share, not whichever ran last" do
    company = Organization.create!(name: "BWXT NUCLEAR ENERGY, INC.")
    claim = lambda do |spelling, recipient_id, proposed|
      text = CSV.generate do |csv|
        csv << Plugin::COLUMNS
        csv << [ "DE#{recipient_id}", spelling, "2000000.0", "2021-01-01", "2026-01-01", "contract", nil, "haleu_fuel_contracts", "u", "CONT_#{recipient_id}", "#{recipient_id}-C", "Work" ]
      end
      source = Source.create!(url: "https://www.usaspending.gov/recipient/#{recipient_id}-C/latest", source_kind: "usaspending_doe_awards", content_text: text)
      Candidate.create!(source:, kind: "organization", quote: "q", status: "needs_review", payload: { "name" => spelling },
        subject_type: "Organization", subject_id: company.id, proposed_subject: proposed)
    end
    energy = claim.("BWXT NUCLEAR ENERGY, INC.", "aaa1", true)
    operations = claim.("BWXT NUCLEAR OPERATIONS GROUP, INC.", "aaa2", false)

    plugin.refresh_open_claims

    assert_equal "BWXT", company.reload.name
    assert_equal [ "BWXT", "BWXT" ], [ energy.reload.payload["name"], operations.reload.payload["name"] ]
    assert_empty plugin.refresh_open_claims, "and it stays that way"
  end

  test "an existing company a claim was matched to keeps its name; only a record the claim proposed is renamed" do
    crawl!
    existing = Organization.create!(name: "X-energy LLC", verification_status: "pending")
    claim = Candidate.create!(source: recipient(XENERGY["recipient_id"]), kind: "organization", quote: "q", status: "needs_review",
      payload: { "name" => "X-ENERGY, LLC" }, subject_type: "Organization", subject_id: existing.id, proposed_subject: false)

    plugin.refresh_open_claims

    assert_equal "X-energy LLC", existing.reload.name
    refute_equal "X-ENERGY, LLC", claim.reload.payload["name"], "the claim itself is reworded"
  end

  test "a write the directory refuses (its company was rejected) skips that claim; the crawl goes on" do
    crawl!
    company = Organization.create!(name: "Gone Co", verification_status: "rejected", verified_by: "human:tosin")
    doe = Organization.create!(name: "U.S. Department of Energy")
    link = Relationship.create!(from_organization: doe, to_organization: company, relationship_type: "funds", description: "old, 2021: X.")
    claim = Candidate.create!(source: recipient(XENERGY["recipient_id"]), kind: "relationship", quote: "q", status: "matched",
      payload: { "description" => "old, 2021: X." }, subject_type: "Relationship", subject_id: link.id, proposed_subject: true)

    assert_nothing_raised { plugin.crawl(nil) }
    assert_equal "old, 2021: X.", claim.reload.payload["description"]
    assert_match "Not reworded:", claim.notes, "says why, for a person"
    plugin.refresh_open_claims
    assert_equal 1, claim.reload.notes.scan("Not reworded:").size, "once"
  end

  test "a recommended claim whose wording changes loses the old verdict, so it isn't approved in bulk on it" do
    crawl!
    claim = Candidate.create!(source: recipient(XENERGY["recipient_id"]), kind: "relationship", quote: "q", status: "new",
      ai_recommendation: "recommend_publish", ai_confidence: 0.9,
      payload: { "description" => "1 award from the U.S. Department of Energy totaling $921.7 million, 2021: DENE0009040." })

    plugin.refresh_open_claims

    assert_equal [ "new", nil, nil ], [ claim.reload.status, claim.ai_recommendation, claim.ai_confidence ]
  end

  test "a disputed link not attached to a record goes back to verify as new, without stopping the crawl" do
    crawl!
    claim = Candidate.create!(source: recipient(XENERGY["recipient_id"]), kind: "relationship", quote: "q", status: "needs_review",
      ai_recommendation: "needs_review", payload: { "description" => "1 award from the U.S. Department of Energy totaling $921.7 million, 2021: DENE0009040." })

    assert_nothing_raised { plugin.crawl(nil) }
    assert_equal [ "new", nil ], [ claim.reload.status, claim.ai_recommendation ]
  end

  test "a company's readable name: title case, no legal suffix, acronyms kept; a mixed-case name is its own" do
    {
      "BROOKHAVEN TECHNOLOGY GROUP INC" => "Brookhaven Technology Group", "BWXT NUCLEAR ENERGY, INC." => "BWXT Nuclear Energy",
      "3M COMPANY" => "3M", "ELECTRIC POWER RESEARCH INSTITUTE, INC." => "Electric Power Research Institute",
      "NATIONAL ACADEMY OF SCIENCES" => "National Academy of Sciences", "X-ENERGY, LLC" => "X-Energy", "TerraPower, LLC" => "TerraPower, LLC"
    }.each { |spelling, name| assert_equal name, plugin.display_name(spelling), spelling }
  end

  test "award years say when the awards started, so they can't be read as the award period (#302)" do
    same_year = XENERGY.merge("Award ID" => "DENE0009999", "Start Date" => "2021-09-01", "generated_internal_id" => "ASST_NON_DENE0009999_089")
    @answers[[ "nuclear_energy_rd", 2 ]] = { "results" => [ same_year ], "page_metadata" => { "hasNext" => false } }
    crawl!

    assert_match(/\A2 awards from the U\.S\. Department of Energy totaling \$[\d.]+ (?:million|billion) \(all in 2021\): /,
      plugin.extract(recipient(XENERGY["recipient_id"]), nil).find { |claim| claim[:kind] == "relationship" }[:payload]["description"])
  end

  test "match links an existing company to DOE; the link waits for a person" do
    doe = Organization.create!(name: "U.S. Department of Energy", verification_status: "verified", verified_by: "human:tosin")
    doe.aliases.create!(alias: "U.S. Department of Energy")
    xenergy = Organization.create!(name: "X-energy", verification_status: "verified", verified_by: "human:tosin")
    xenergy.aliases.create!(alias: "X Energy, LLC")
    crawl!

    DataQuality::Pipeline.run("usaspending_doe_awards", plugin:, only: %w[extract match])

    link = Candidate.where(kind: "relationship").find { |c| c.payload.dig("to_organization", "name") == "X ENERGY, LLC" }
    assert link.status_matched?, link.notes
    funds = Relationship.find(link.subject_id)
    assert_equal [ doe, xenergy, "funds", "pending" ], [ funds.from_organization, funds.to_organization, funds.relationship_type, funds.verification_status ]

    # Its awards are terms on that link, pending, one per award ID (#256).
    terms = DealTerm.where(link: funds)
    assert terms.any?
    assert(terms.all? { |term| term.award? && term.pending? && term.external_id.present? && term.amount_usd.positive? })
    assert_equal terms.count, terms.distinct.count(:external_id)
  end

  # American Centrifuge's two contracts, published on the site.
  def publish_centrus!
    [ "U.S. Department of Energy", "American Centrifuge Operating" ].each do |name|
      Organization.create!(name:, verification_status: "verified", verified_by: "human:tosin").aliases.create!(alias: name)
    end
    crawl!
    DataQuality::Pipeline.run("usaspending_doe_awards", plugin:, only: %w[extract match])
    source = recipient(CENTRUS.first["recipient_id"])
    link = Relationship.find(source.candidates.find_by!(kind: "relationship").subject_id)
    [ link.from_organization, link.to_organization, link, *link.deal_terms ].each { |record| record.verify!(by: "human:tosin") unless record.verified? }
    source
  end

  def next_day_answer(centrus)
    @answers[[ "haleu_fuel_contracts", 1 ]] = { "results" => centrus, "page_metadata" => { "hasNext" => false } }
    travel 1.day
    crawl!
  end

  def award_ids(source) = CSV.parse(source.reload.content_text, headers: true).map { |row| row["award_id"] }

  test "asks for grants and cooperative agreements under both the old and the new award type codes" do
    crawl!
    codes = @requests.find { |body| body["filters"]["program_numbers"] == [ "81.121" ] }["filters"]["award_type_codes"]
    assert_equal %w[02 03 04 05 F001 F002], codes
  end

  test "an award on the site that leaves the search's answer still counts, so the total doesn't fall" do
    source = publish_centrus!
    before = source.content_text

    stats = next_day_answer([ CENTRUS.first ])
    assert_equal [ 1, nil ], stats.values_at("kept", "kept_still_running"), "it ended in 2023"
    assert_equal before, source.reload.content_text

    # A page that already lost the award gets it back from the award's own claim.
    lines = before.lines
    source.update!(content_text: lines.values_at(0, 2).join, content_sha256: "x")
    next_day_answer([ CENTRUS.first ])
    assert_equal before, source.reload.content_text
  end

  test "an award whose own term still waits for a person is kept, as its company's published total counts it" do
    source = publish_centrus!
    before = source.content_text
    term = DealTerm.find_by!(external_id: CENTRUS.last["generated_internal_id"])
    term.update_columns(verification_status: "pending", verified_by: nil)
    source.candidates.where(subject: term).update_all(status: "needs_review")

    # Illinoisrocstar, 31 Dec 2026: the page had lost the award, and the total was about to follow.
    source.update!(content_text: before.lines.values_at(0, 2).join, content_sha256: "x")
    assert_equal 1, next_day_answer([ CENTRUS.first ])["kept"]
    assert_equal before, source.reload.content_text

    # Not when the company's link isn't on the site either.
    Relationship.find_by!(relationship_type: "funds", to_organization: Organization.find_by!(name: "American Centrifuge Operating"))
      .update_columns(verification_status: "pending", verified_by: nil)
    assert_nil next_day_answer([ CENTRUS.first ])["kept"]
  end

  # CENTRUS.last's stored row, as a search that reads descriptions found it.
  def store_as(source, search, description)
    csv = CSV.parse(source.content_text, headers: true)
    csv.each { |row| row["search"], row["description"] = search, description if row["award_id"] == CENTRUS.last["Award ID"] }
    source.update!(content_text: csv.to_csv, content_sha256: "x")
  end

  def last_term_waits! = DealTerm.find_by!(external_id: CENTRUS.last["generated_internal_id"]).update_columns(verification_status: "pending", verified_by: nil)

  test "a waiting award today's searches would leave out isn't kept, and is counted" do
    source = publish_centrus!
    last_term_waits!
    store_as(source, "fusion", "DATA FUSION SOFTWARE")
    assert_equal [ nil, 1 ], next_day_answer([ CENTRUS.first ]).values_at("kept", "not_kept_off_topic")
    assert_equal [ CENTRUS.first["Award ID"] ], award_ids(source)
  end

  test "a waiting award listed today with a description that's off topic isn't kept from yesterday's rows" do
    source = publish_centrus!
    last_term_waits!
    store_as(source, "nuclear_contracts", "SPENT NUCLEAR FUEL STORAGE")
    @answers[[ "nuclear_contracts", 1 ]] = { "results" => [ CENTRUS.last.merge("Description" => "OFFICE SUPPLIES") ], "page_metadata" => { "hasNext" => false } }
    assert_equal [ nil, 1 ], next_day_answer([ CENTRUS.first ]).values_at("kept", "not_kept_off_topic")
    assert_equal [ CENTRUS.first["Award ID"] ], award_ids(source)
  end

  test "a waiting award isn't kept once its company is off the site, though its link was approved" do
    source = publish_centrus!
    last_term_waits!
    Organization.find_by!(name: "American Centrifuge Operating").update_columns(verification_status: "pending", verified_by: nil)
    assert_nil next_day_answer([ CENTRUS.first ])["kept"]
    assert_equal [ CENTRUS.first["Award ID"] ], award_ids(source)
  end

  test "an award a person approved is kept whatever today's searches look for" do
    source = publish_centrus!
    store_as(source, "fusion", "DATA FUSION SOFTWARE")
    assert_equal [ 1, nil ], next_day_answer([ CENTRUS.first ]).values_at("kept", "not_kept_off_topic")
  end

  test "a waiting award whose description was cut is kept: its nuclear words may come after the cut" do
    source = publish_centrus!
    last_term_waits!
    store_as(source, "nuclear_contracts", "#{'ENGINEERING SERVICES ' * 12}FOR SPENT NUCLEAR FUEL".truncate(Plugin::DESCRIPTION_LENGTH))
    assert_equal [ 1, nil ], next_day_answer([ CENTRUS.first ]).values_at("kept", "not_kept_off_topic")
    assert_equal 2, award_ids(source).size
  end

  test "an award that isn't over but left the answer is kept and counted, as the search may be missing it" do
    running = CENTRUS.first.merge("End Date" => 2.years.from_now.to_date.iso8601)
    @answers[[ "haleu_fuel_contracts", 1 ]] = { "results" => [ running, CENTRUS.last ], "page_metadata" => { "hasNext" => false } }
    source = publish_centrus!
    assert_equal [ 1, 1, 1 ], next_day_answer([ CENTRUS.last ]).values_at("kept", "kept_still_running", "asked")
    assert_includes award_ids(source), running["Award ID"]

    # A person is asked once whether it was cut or cancelled, about the published award.
    flag = source.candidates.find_by!(review_origin: "dropped")
    term = DealTerm.find_by!(external_id: running["generated_internal_id"])
    assert_equal [ "needs_review", "DealTerm", term.id ], [ flag.status, flag.subject_type, flag.subject_id ]
    assert_match "may have been cut or cancelled", flag.notes
    assert_equal [ 1, nil ], next_day_answer([ CENTRUS.last ]).values_at("kept", "asked")
    flag.update!(status: "merged")
    assert_nil next_day_answer([ CENTRUS.last ])["asked"], "nor again once a person decided"
  end

  test "nobody is asked when many awards leave at once: the search is missing them" do
    running = CENTRUS.map { |award| award.merge("End Date" => 2.years.from_now.to_date.iso8601) }
    @answers[[ "haleu_fuel_contracts", 1 ]] = { "results" => running, "page_metadata" => { "hasNext" => false } }
    source = publish_centrus!
    stub_const(Plugin, :MAX_ASKED, 1) { assert_equal [ 2, 2, nil ], next_day_answer([]).values_at("kept", "kept_still_running", "asked") }
    assert_not source.candidates.exists?(review_origin: "dropped")
  end

  test "an award already asked about doesn't use up the night's limit" do
    running = CENTRUS.map { |award| award.merge("End Date" => 2.years.from_now.to_date.iso8601) }
    @answers[[ "haleu_fuel_contracts", 1 ]] = { "results" => running, "page_metadata" => { "hasNext" => false } }
    publish_centrus!
    stub_const(Plugin, :MAX_ASKED, 1) do
      assert_equal [ 1, 1 ], next_day_answer([ running.last ]).values_at("kept_still_running", "asked")
      assert_equal [ 2, 1 ], next_day_answer([]).values_at("kept_still_running", "asked")
    end
  end

  test "an award listed without a usable recipient ID stays on its page, and nobody is asked about it" do
    running = CENTRUS.first.merge("End Date" => 2.years.from_now.to_date.iso8601)
    @answers[[ "haleu_fuel_contracts", 1 ]] = { "results" => [ running, CENTRUS.last ], "page_metadata" => { "hasNext" => false } }
    source = publish_centrus!
    stats = next_day_answer([ running.merge("recipient_id" => nil), CENTRUS.last ])
    assert_equal [ 1, 1, nil, nil ], stats.values_at("no_recipient_id", "kept", "kept_still_running", "asked")
    assert_includes award_ids(source), running["Award ID"]
  end

  test "a recipient whose every award left the answer keeps its page, counted and read in the latest crawl" do
    source = publish_centrus!
    before = source.content_text
    assert_equal 2, next_day_answer([])["kept"]
    assert_equal before, source.reload.content_text
    assert_equal Source.find_by!(url: Plugin::API_URL).fetched_at, source.fetched_at
  end

  test "an award that moved to another recipient, then left the answer, is kept only where it moved" do
    source = publish_centrus!
    moved = CENTRUS.last.merge("Recipient Name" => "CENTRUS ENERGY CORP", "recipient_id" => "00000000-0000-0000-0000-000000000009-C")
    next_day_answer([ CENTRUS.first, moved ])
    # Its new claim isn't decided, and the old page's award is still published.
    DataQuality::Pipeline.run("usaspending_doe_awards", plugin:, only: %w[extract match])

    assert_equal 1, next_day_answer([ CENTRUS.first ])["kept"]
    assert_equal [ CENTRUS.first["Award ID"] ], award_ids(source)
    assert_equal [ CENTRUS.last["Award ID"] ], award_ids(recipient(moved["recipient_id"]))
  end

  test "an award whose stored row is gone and whose claim doesn't quote it is counted, and the crawl goes on" do
    source = publish_centrus!
    claims = source.candidates.where(kind: "deal_term").select { |claim| claim.payload["external_id"] == CENTRUS.last["generated_internal_id"] }
    page = source.content_text.lines.values_at(0, 2).join # without its row
    [ 'HALEU "demo" cascade', "HALEU cascade", "" ].each do |quote|
      claims.each { |claim| claim.update_columns(quote:) }
      source.update!(content_text: page, content_sha256: "x")
      assert_equal [ nil, 1 ], next_day_answer([ CENTRUS.first ]).values_at("kept", "kept_unreadable"), quote.inspect
    end
  end

  test "an award listed under another recipient has moved there, and one a person took off isn't kept" do
    source = publish_centrus!
    moved = CENTRUS.last.merge("Recipient Name" => "CENTRUS ENERGY CORP", "recipient_id" => "00000000-0000-0000-0000-000000000009-C")
    assert_nil next_day_answer([ CENTRUS.first, moved ])["kept"]
    assert_equal [ CENTRUS.first["Award ID"] ], award_ids(source)

    DealTerm.find_by!(external_id: CENTRUS.last["generated_internal_id"]).reject!(by: "human:tosin")
    assert_nil next_day_answer([ CENTRUS.first ])["kept"]
    assert_equal [ CENTRUS.first["Award ID"] ], award_ids(source)
  end

  test "a repeat crawl leaves each open award its own values" do
    crawl!
    source = recipient("d527144c-7fea-82ff-aff0-e95e5fd6e488-C")
    awards = plugin.extract(source, nil).select { |claim| claim[:kind] == "deal_term" }
    assert_equal 2, awards.size
    open = awards.map { |claim| Candidate.create!(source:, kind: "deal_term", payload: claim[:payload], quote: claim[:quote], status: "new") }
    plugin.refresh_open_claims
    assert_equal awards.map { |claim| claim[:payload]["external_id"] }, open.map { |claim| claim.reload.payload["external_id"] }
  end

  test "a crawl's pages count as its latest answer until a later search leaves one out or fails (#390)" do
    company = Organization.create!(name: "One Company", verification_status: "verified", verified_by: "human:tosin")
    [ XENERGY, NUSCALE ].each { |award| company.aliases.create!(alias: award["Recipient Name"]) }
    crawl!
    pages = [ XENERGY, NUSCALE ].map { |award| recipient(award["recipient_id"]) }
    claim = Candidate.new(source: pages.first, **plugin.extract(pages.first, nil).find { |item| item[:kind] == "relationship" })
    assert plugin.includes_page?(claim, pages.last)

    travel 10.minutes do
      Source.find_by!(url: Plugin::API_URL).update!(fetched_at: 1.day.ago)
      @answers[[ "nuclear_energy_rd", 2 ]] = { "results" => [], "page_metadata" => { "hasNext" => false } }
      crawl!
      refute plugin.includes_page?(claim.tap { |each| each.source.reload }, pages.last.reload), "left out of the later answer"
    end
  end

  test "any DOE nuclear contract or grant to a business, kept only when its description states nuclear work (10 Nov)" do
    award = ->(n, description) { XENERGY.merge("Award ID" => "NC#{n}", "Recipient Name" => "NUCLEAR CO #{n}", "Description" => description,
      "generated_internal_id" => "CONT_AWD_NC#{n}", "recipient_id" => "00000000-0000-0000-0000-#{(n + 80).to_s.rjust(12, '0')}-C") }
    @answers[[ "nuclear_contracts", 1 ]] = { "results" => [ award.(1, "SPENT NUCLEAR FUEL CASK FABRICATION").merge("Awarding Sub Agency" => "Office of Environmental Management"), award.(2, "IT SUPPORT SERVICES FOR THE NUCLEAR FUEL PROGRAM OFFICE BUILDING JANITORIAL") ],
      "page_metadata" => { "hasNext" => false } }
    @answers[[ "nuclear_grants", 1 ]] = { "results" => [ award.(3, "GENERAL FACILITIES MAINTENANCE"), award.(4, "MICROREACTOR HEAT PIPE TESTING"), award.(5, "IT SERVICES FOR THE NUCLEAR FUEL PROGRAM"),
      award.(6, "SECURITY SUPPORT FOR THE NUCLEAR WASTE PROGRAM OFFICE"), award.(7, "NUCLEAR REACTOR OPERATOR TRAINING COURSE DEVELOPMENT") ],
      "page_metadata" => { "hasNext" => false } }

    crawl!
    kept = Source.where(source_kind: "usaspending_doe_awards").flat_map { |source| CSV.parse(source.content_text, headers: true).map { |row| row["description"] } }
    assert_includes kept, "SPENT NUCLEAR FUEL CASK FABRICATION"
    assert_includes kept, "MICROREACTOR HEAT PIPE TESTING"
    refute_includes kept, "GENERAL FACILITIES MAINTENANCE"
    %w[IT\ SERVICES SECURITY\ SUPPORT OPERATOR\ TRAINING].each { |words| refute(kept.any? { |d| d.include?(words) }, "#{words}: support, not nuclear work") }
    cask = Source.where(source_kind: "usaspending_doe_awards").find { |source| source.content_text.include?("SPENT NUCLEAR FUEL CASK") }
    claim = plugin.extract(cask, nil).find { |c| c[:kind] == "relationship" }
    assert_includes claim[:quote], "Office of Environmental Management", "the quote names the awarding office and the nuclear subject"
    assert_includes claim[:quote], "SPENT NUCLEAR FUEL CASK"
    refute_includes kept, "IT SUPPORT SERVICES FOR THE NUCLEAR FUEL PROGRAM OFFICE BUILDING JANITORIAL", "a support service, not nuclear work"
  end
end
