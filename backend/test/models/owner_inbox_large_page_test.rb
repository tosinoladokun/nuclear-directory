require "test_helper"

# 1 Dec (Infra, DQ): a 17 MB PDF has an open claim. Its row checks its quote in the database, never reading the page in.
class OwnerInboxLargePageTest < ActiveSupport::TestCase
  setup do
    text = "<p>#{'Filler about the utility. ' * ((DataQuality::QuoteCheck::LARGE_PAGE / 26) + 10)}</p>\n<p>Acme   Fission builds\nmicroreactors.</p>"
    @page = Source.create!(url: "https://example.com/large.pdf", source_kind: "web_page", crawl_status: "ok", content_sha256: "s", content_text: text)
  end

  def light(quote)
    claim = Candidate.create!(source: @page, kind: "organization", payload: { "name" => "Acme Fission" }, quote:, status: "new")
    Source.preload_light([ claim = Candidate.find(claim.id) ])
    claim
  end

  test "a large page's quote is checked in the database, with whitespace as one space, and its text isn't read in" do
    found = light("Acme Fission builds microreactors.")
    assert OwnerInbox.quote_in_source?(found)
    assert_not found.source.instance_variable_defined?(:@content_text), "the page's text was read in"

    assert_not OwnerInbox.quote_in_source?(light("Acme Fission builds reactors."))
  end

  test "a small page is checked as before" do
    @page.update!(content_text: "<p>Acme Fission builds microreactors.</p>")
    assert OwnerInbox.quote_in_source?(light("Acme Fission builds microreactors."))
  end

  # Copilot (#1056): a large HTML page's visible text drops scripts and tags, which the database can't; it isn't ticked.
  test "a large HTML page's quote isn't checked in the database: never ticked, decided on its own row" do
    @page.update!(content_text: "<html><body>#{@page.content_text}<script>var s = 'Acme Fission sells fuel.';</script></body></html>")
    assert_not OwnerInbox.quote_in_source?(light("Acme Fission builds microreactors."))
    assert_not OwnerInbox.quote_in_source?(light("Acme Fission sells fuel."))
  end

  test "a company's field claims use the same check (Copilot)" do
    field = light("Acme Fission builds microreactors.")
    assert DataQuality::FieldEvidence.quote_in_source?(field)
    assert_not field.source.instance_variable_defined?(:@content_text)
  end

  test "small pages are checked a slice at a time, their text released after; large ones never read in" do
    small = 3.times.map { |n| Source.create!(url: "https://example.com/small/#{n}", source_kind: "web_page", content_text: "<p>Acme Fission #{n}.</p>") }
    claims = small.map { |page| Candidate.create!(source: page, kind: "organization", payload: { "name" => "x" }, quote: "Acme Fission", status: "new") }
    claims << Candidate.create!(source: @page, kind: "organization", payload: { "name" => "x" }, quote: "Acme Fission", status: "new")
    claims = Candidate.where(id: claims.map(&:id)).order(:id).to_a
    Source.preload_light(claims)

    sql = []
    ActiveSupport::Notifications.subscribed(->(*, payload) { sql << payload[:sql] }, "sql.active_record") do
      DataQuality::QuoteCheck.check_all(claims)
      claims.first(3).each { |claim| assert OwnerInbox.quote_in_source?(claim) }
    end
    assert_equal 1, sql.grep(/"content_text" FROM/).size, sql.join("\n")
    assert claims.none? { |claim| claim.source.instance_variable_defined?(:@content_text) }, "a page's text was kept after its check"
  end

  test "slices hold at most BATCH_BYTES of text; a larger page is a slice on its own" do
    page = Struct.new(:content_bytes)
    claim = ->(bytes) { Struct.new(:source).new(page.new(bytes)) }
    limit = DataQuality::QuoteCheck::BATCH_BYTES
    by_source = { 1 => [ claim.(limit / 2) ], 2 => [ claim.(limit / 2) ], 3 => [ claim.(limit / 2) ], 4 => [ claim.(limit * 2) ], 5 => [ claim.(1) ] }
    assert_equal [ [ 1, 2 ], [ 3 ], [ 4 ], [ 5 ] ], DataQuality::QuoteCheck.slices(by_source).map { |slice| slice.map(&:first) }
  end

  test "an HTML page after blank lines is still HTML (Copilot)" do
    @page.update!(content_text: "\n\n\t\r\n<html><body>#{@page.content_text}</body></html>")
    assert_not OwnerInbox.quote_in_source?(light("Acme Fission builds microreactors."))
  end

  test "every copy of a page gets its text, and forgetting lets it go (Copilot)" do
    claim = light("Acme Fission builds microreactors.")
    other = Candidate.find(claim.id)
    Source.preload_light([ other ])
    Source.load_content([ claim.source, other.source ])
    assert [ claim.source, other.source ].all? { |source| source.instance_variable_defined?(:@content_text) }
    Source.forget_content([ claim.source, other.source ])
    assert [ claim.source, other.source ].none? { |source| source.instance_variable_defined?(:@content_text) }
  end

  test "a large page's claims are checked in one query, not one each (Copilot)" do
    claims = [ "Acme Fission builds microreactors.", "Acme Fission builds reactors.", "Filler about the utility." ].map { |quote| light(quote) }
    sql = []
    ActiveSupport::Notifications.subscribed(->(*, payload) { sql << payload[:sql] }, "sql.active_record") { DataQuality::QuoteCheck.check_all(claims) }
    assert_equal 1, sql.size, sql.join("\n")
    assert_equal [ true, false, true ], claims.map { |claim| OwnerInbox.quote_in_source?(claim) }
  end

  test "a page's text is read uncached, so the request's query cache doesn't keep it after it's let go (Copilot)" do
    claim = light("Acme Fission builds microreactors.")
    sql = []
    ActiveRecord::Base.cache do
      ActiveSupport::Notifications.subscribed(->(*, payload) { sql << payload unless payload[:name] == "SCHEMA" }, "sql.active_record") do
        2.times { Source.load_content([ claim.source ]) && Source.forget_content([ claim.source ]) }
      end
    end
    assert_equal 2, sql.count { |payload| payload[:sql].include?("content_text") && !payload[:cached] }
  end

  test "with_text yields a slice at a time and lets each slice's text go" do
    claims = 2.times.map { |n| Candidate.create!(source: Source.create!(url: "https://example.com/slice/#{n}", source_kind: "web_page", content_text: "page #{n}"),
      kind: "organization", payload: { "name" => "x" }, quote: "page", status: "new") }
    claims = Candidate.where(id: claims.map(&:id)).order(:id).to_a
    Source.preload_light(claims)
    seen = []
    DataQuality::QuoteCheck.with_text(claims) { |slice| seen << slice.map { |claim| claim.source.content_text } }
    assert_equal [ [ "page 0", "page 1" ] ], seen
    assert claims.none? { |claim| claim.source.instance_variable_defined?(:@content_text) }
  end

  test "an HTML page after vertical tabs is still HTML (Copilot)" do
    @page.update!(content_text: "\v\v\n<html><body>#{@page.content_text}</body></html>")
    assert_not OwnerInbox.quote_in_source?(light("Acme Fission builds microreactors."))
  end

  # DQ (#1057): a large plain-text page whose quote isn't found as written (a PDF's raw bytes) is left as too large to check.
  test "a large plain-text page is one checked in the database; a large HTML page and a small page aren't" do
    assert DataQuality::QuoteCheck.in_database?(light("x").source)
    @page.update!(content_text: "<html><body>#{@page.content_text}</body></html>")
    assert_not DataQuality::QuoteCheck.in_database?(light("x").source)
    @page.update!(content_text: "small")
    assert_not DataQuality::QuoteCheck.in_database?(light("x").source)
  end
end
