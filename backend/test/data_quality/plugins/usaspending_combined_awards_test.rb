require "test_helper"

# One company, several USAspending recipients (#390): the DOE link gives one
# total for all of them, a person approves it once, and every recipient's
# page ends up in the link's evidence.
class DataQuality::Plugins::UsaspendingCombinedAwardsTest < ActiveSupport::TestCase
  Plugin = DataQuality::Plugins::UsaspendingDoeAwards
  KIND = "usaspending_doe_awards"
  FUNDER = "U.S. Department of Energy"
  TOSIN = "human:tosin"
  # Real recipients and amounts, Dec 2026.
  ENERGY = [ "BWXT NUCLEAR ENERGY, INC.", "DENE0008744", "2693740.42", "2018-08-01" ].freeze
  OPERATIONS = [ "BWXT NUCLEAR OPERATIONS GROUP, INC.", "89233123FNA400535", "99874141.83", "2023-08-01" ].freeze
  NOG = [ "BWXT NOG TECHNOLOGIES, INC.", "89243220CNE000017", "2633258.50", "2020-09-01" ].freeze
  ENRICHMENT = [ "BWXT ENRICHMENT OPERATIONS, LLC", "89233125FNA400743", "266693104.79", "2025-09-01" ].freeze
  PUBLISHED = "2 awards from the U.S. Department of Energy totaling $102.6 million (first in 2018, latest in 2023): 89233123FNA400535 and DENE0008744.".freeze
  COMBINED = "4 awards from the U.S. Department of Energy totaling $371.9 million (first in 2018, latest in 2025): " \
    "89233125FNA400743, 89233123FNA400535, DENE0008744 and 1 more.".freeze

  setup do
    @crawled = Time.current.floor
    @doe = company(FUNDER)
    @bwxt = company("BWXT", aliases: [ ENERGY, OPERATIONS, NOG, ENRICHMENT ].map(&:first))
    Source.create!(url: Plugin::API_URL, source_kind: Plugin::INDEX_SOURCE_KIND, crawl_status: "ok", fetched_at: @crawled)
  end

  def company(name, aliases: [])
    result = Directory::FactWriter.write(:organization, { name:, aliases: }, verification: { status: "verified", by: TOSIN },
      evidence: [ { source_id: Source.find_or_create_by!(url: "https://example.com/#{name.parameterize}") { |s| s.source_kind = "web_page" }.id, quote: name, found_by: "human" } ])
    assert result.ok?, result.errors.to_sentence
    Organization.find(result.id)
  end

  def store(source, *awards)
    text = CSV.generate do |csv|
      csv << Plugin::COLUMNS
      awards.each do |name, id, amount, start|
        csv << Plugin::COLUMNS.map { |column| { "award_id" => id, "recipient_name" => name, "amount_usd" => amount, "start_date" => start, "award_type" => "contract",
          "search" => "nuclear_contracts", "generated_award_id" => "CONT_AWD_#{id}", "description" => "NUCLEAR FUEL WORK" }[column] }
      end
    end
    source.update!(content_text: text, content_sha256: Digest::SHA256.hexdigest(text), fetched_at: @crawled)
    source
  end

  def page(award)
    store(Source.new(url: "https://www.usaspending.gov/recipient/#{award[1].downcase}-C/latest", source_kind: KIND, crawl_status: "ok",
      title: "USAspending.gov: Department of Energy awards to #{award[0]}"), award)
  end

  # The link as it is on the site: two of the recipients, approved by a person.
  def published_link(pages, description: PUBLISHED)
    result = Directory::FactWriter.write(:relationship, { from_organization_id: @doe.id, to_organization_id: @bwxt.id, relationship_type: "funds",
      description:, started_on: "2018-08-01" }, verification: { status: "verified", by: TOSIN },
      evidence: pages.map { |source| { source_id: source.id, quote: source.content_text.lines.last.chomp, found_by: "crawler" } })
    assert result.ok?, result.errors.to_sentence
    Relationship.find(result.id)
  end

  # A claim held by the guard before this change: one recipient's awards alone.
  def held(source, description)
    Candidate.create!(source:, kind: "relationship", status: "needs_review", quote: source.content_text.lines.last.chomp,
      notes: "The link already cites a page, another page of this source. Approving this would replace what that page says, so the two need combining first (#390).",
      payload: { "from_organization" => { "name" => FUNDER }, "to_organization" => { "name" => source.content_text.lines.last.parse_csv[1] },
        "relationship_type" => "funds", "description" => description })
  end

  def plugin = Plugin.new
  def match! = DataQuality::Pipeline.run(KIND, plugin:, only: %w[match])
  def links = Candidate.where(kind: "relationship").order(:id)
  def nightly!
    plugin.refresh_open_claims
    plugin.release_combined_claims
    match!
  end

  test "each recipient's link claim gives the total of all of them, one asks and the rest wait" do
    pages = [ ENERGY, OPERATIONS, NOG, ENRICHMENT ].map { |award| page(award) }
    link = published_link(pages.first(2))

    DataQuality::Pipeline.run(KIND, plugin:, only: %w[extract match])

    assert_equal [ COMBINED ], links.map { |claim| claim.payload["description"] }.uniq
    assert_equal [ "2018-08-01" ], links.map { |claim| claim.payload["started_on"] }.uniq
    asking, *waiting = links.to_a
    assert asking.status_matched?, asking.notes
    assert_equal link.id, asking.subject_id
    assert(waiting.all? { |claim| claim.status_needs_review? && claim.subject_id.nil? && claim.notes.start_with?("#{Plugin::WAITS_FOR_TOTAL} claim ##{asking.id}") })
    assert_equal PUBLISHED, link.reload.description, "nothing is published without a person"
    assert_equal 1, Candidate.where(kind: "deal_term", source: pages.last).count, "each award stays on its own recipient's page"
  end

  test "claims held before this give one combined claim; approving it closes the others and cites every page" do
    pages = [ ENERGY, OPERATIONS, NOG, ENRICHMENT ].map { |award| page(award) }
    link = published_link(pages.first(2))
    claims = pages.map { |source| held(source, "1 award, its own only") }

    nightly!

    matched, waiting = claims.each(&:reload).partition(&:status_matched?)
    assert_equal [ claims.last ], matched, "the recipient with the most money asks, once"
    assert(waiting.all?(&:status_needs_review?))
    nightly!
    assert_equal 1, claims.count { |claim| claim.reload.status_matched? }, "and no second one the next night"

    result = DataQuality::Review.approve([ claims.last.id ], by: TOSIN).sole
    assert result.ok?, result.errors.to_sentence
    assert_equal COMBINED, link.reload.description
    nightly!

    assert_equal %w[confirmed confirmed confirmed merged], claims.map { |claim| claim.reload.status }
    assert_equal pages.map(&:id).sort, Evidence.where(subject: link).distinct.pluck(:source_id).sort
    assert_equal COMBINED, link.reload.description
    assert_empty Candidate.where(review_origin: "dropped")
  end

  test "a combined total a person said no to isn't asked again by another recipient" do
    pages = [ ENERGY, OPERATIONS, NOG, ENRICHMENT ].map { |award| page(award) }
    link = published_link(pages.first(2))
    claims = pages.map { |source| held(source, "1 award, its own only") }
    nightly!
    DataQuality::Review.reject([ claims.last.id ], by: TOSIN, reason: "not now")

    nightly!

    assert_equal %w[needs_review needs_review needs_review rejected], claims.map { |claim| claim.reload.status }
    assert_equal PUBLISHED, link.reload.description
  end

  test "a partial claim is still refused, at match and again at approval" do
    pages = [ ENERGY, OPERATIONS, NOG ].map { |award| page(award) }
    link = published_link(pages.first(2))
    partial = held(pages.last, "1 award from the U.S. Department of Energy totaling $2.6 million (2020): 89243220CNE000017.")
    partial.update!(status: "new", notes: nil)

    match!

    assert partial.reload.status_needs_review?
    assert_nil partial.subject_id
    assert_match "another page of this source", partial.notes

    partial.update!(status: "matched", subject_type: "Relationship", subject_id: link.id)
    assert_match "would replace what that page says", DataQuality::Review.approve([ partial.id ], by: TOSIN).sole.errors.join
    assert_equal PUBLISHED, link.reload.description
  end

  test "a combined claim is refused at approval once a page it includes has changed" do
    pages = [ ENERGY, OPERATIONS, NOG ].map { |award| page(award) }
    link = published_link(pages.first(2))
    claim = held(pages.last, "1 award, its own only")
    nightly!
    assert claim.reload.status_matched?, claim.notes

    store(pages.first, ENERGY, [ ENERGY.first, "DENE0009999", "5000000.00", "2026-01-01" ])

    assert_match "would replace what that page says", DataQuality::Review.approve([ claim.id ], by: TOSIN).sole.errors.join
    assert_equal PUBLISHED, link.reload.description
  end

  test "held while any recipient's page wasn't read in the latest crawl" do
    pages = [ ENERGY, OPERATIONS, NOG ].map { |award| page(award) }
    published_link(pages.first(2))
    claim = held(pages.last, "1 award, its own only")
    plugin.refresh_open_claims
    combined = claim.reload
    assert plugin.includes_page?(combined, pages.first)

    index = Source.find_by!(url: Plugin::API_URL)
    pages.second.update!(fetched_at: @crawled - 30.minutes)
    refute plugin.includes_page?(combined, pages.first), "a recipient the search left out, even minutes later"
    assert_empty plugin.release_combined_claims
    pages.second.update!(fetched_at: @crawled, crawl_status: "blocked")
    refute plugin.includes_page?(combined, pages.first), "a page that failed"
    pages.second.update!(crawl_status: "ok")
    index.update!(status_reason: "timeout")
    refute plugin.includes_page?(combined, pages.first), "a night the search failed"
    index.update!(status_reason: nil)
    assert plugin.includes_page?(combined, pages.first)
  end

  test "a claim that counts a page its link doesn't cite is refused once that page changes" do
    cited, counted = page(OPERATIONS), page(NOG)
    link = published_link([ cited ], description: "1 award")
    claim = held(cited, "x")
    claim.update!(status: "new", notes: nil)
    plugin.refresh_open_claims
    match!
    assert claim.reload.status_matched?, claim.notes

    store(counted, NOG, [ NOG.first, "DENE0009999", "5000000.00", "2026-01-01" ])

    refute DataQuality::Review.approve([ claim.id ], by: TOSIN).sole.ok?
    assert_equal "1 award", link.reload.description
  end

  test "a rejected total isn't asked again when a page is read again with the same total" do
    pages = [ ENERGY, OPERATIONS, NOG ].map { |award| page(award) }
    published_link(pages.first(2))
    claim = held(pages.last, "x")
    nightly!
    DataQuality::Review.reject([ claim.id ], by: TOSIN, reason: "no")

    pages.each { |source| source.update!(extracted_sha256: nil, extracted_rows_sha256: nil) }
    DataQuality::Pipeline.run(KIND, plugin:, only: %w[extract match])
    nightly!

    assert_empty links.where(status: %w[new matched])
    assert(links.where.not(id: claim.id).all? { |each| each.notes.start_with?(Plugin::WAITS_FOR_TOTAL) })
  end

  test "a page the published total counts but doesn't cite is cited on the next crawl" do
    pages = [ ENERGY, OPERATIONS ].map { |award| page(award) }
    link = published_link([ pages.first ])
    pages.each { |source| source.update!(extracted_sha256: source.content_sha256) }

    nightly!

    assert_equal pages.map(&:id), Evidence.where(subject: link).distinct.pluck(:source_id).sort
    assert_equal [ "confirmed" ], links.map(&:status)
    nightly!
    assert_equal 1, links.count
  end

  test "a small-business grant on a sister recipient's page holds the company's link claim too" do
    contract, grant = page(OPERATIONS), page(NOG)
    grant.update!(content_text: grant.content_text.sub("nuclear_contracts", "small_business"))

    assert_equal Plugin::SMALL_BUSINESS_HOLD, plugin.hold_for_review(Candidate.new(kind: "relationship", source: contract))
    assert_nil plugin.hold_for_review(Candidate.new(kind: "deal_term", source: contract)), "its own award isn't"
  end

  test "a cited page of another company's is never included" do
    mine = page(NOG)
    other = page([ "SOMEONE ELSE LLC", "X1", "1000000.00", "2020-01-01" ])
    published_link([ other ])
    claim = held(mine, "1 award, its own only")
    plugin.refresh_open_claims

    refute plugin.includes_page?(claim.reload, other)
  end

  test "a read whose sister recipients have other awards flags none of them as no longer listed" do
    pages = [ ENERGY, OPERATIONS ].map { |award| page(award) }
    link = published_link(pages)
    pages.each { |source| Directory::FactWriter.write(:deal_term, { link_type: "Relationship", link_id: link.id, term_type: "award",
      external_id: "CONT_AWD_#{source.content_text.lines.last.parse_csv.first}", amount_usd: "1.0" },
      verification: { status: "verified", by: TOSIN }, evidence: [ { source_id: source.id, quote: source.content_text.lines.last.chomp, found_by: "crawler" } ]) }

    DataQuality::Pipeline.run(KIND, plugin:, only: %w[extract match])
    store(pages.first, ENERGY, [ ENERGY.first, "DENE0009999", "5000000.00", "2026-01-01" ])
    DataQuality::Pipeline.run(KIND, plugin:, only: %w[extract match])

    assert_empty Candidate.where(review_origin: "dropped")
  end

  test "the checker sees every recipient's awards behind the total, and an award on two pages counts once" do
    first = page(ENERGY)
    second = store(page(OPERATIONS), OPERATIONS, [ OPERATIONS.first, *ENERGY.drop(1) ])

    context = plugin.verification_context(first, "")
    assert_includes context, first.content_text
    assert_includes context, second.content_text
    assert_includes context, "The directory lists these recipients as the same company"
    description = plugin.extract(first, nil).find { |claim| claim[:kind] == "relationship" }[:payload]["description"]
    assert_match "2 awards from the U.S. Department of Energy totaling $102.6 million", description
  end

  test "a plug-in includes no other page unless it says so" do
    refute DataQuality::Plugin.new.includes_page?(Candidate.new(kind: "relationship"), Source.new)
  end
end
