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

  test "small pages a page will check are read together in one query; large ones never" do
    small = 3.times.map { |n| Source.create!(url: "https://example.com/small/#{n}", source_kind: "web_page", content_text: "<p>Acme Fission #{n}.</p>") }
    claims = small.map { |page| Candidate.create!(source: page, kind: "organization", payload: { "name" => "x" }, quote: "Acme Fission", status: "new") }
    claims << Candidate.create!(source: @page, kind: "organization", payload: { "name" => "x" }, quote: "Acme Fission", status: "new")
    claims = Candidate.where(id: claims.map(&:id)).order(:id).to_a
    Source.preload_light(claims)

    sql = []
    ActiveSupport::Notifications.subscribed(->(*, payload) { sql << payload[:sql] }, "sql.active_record") do
      DataQuality::QuoteCheck.prefetch(claims)
      claims.first(3).each { |claim| assert OwnerInbox.quote_in_source?(claim) }
    end
    assert_equal 1, sql.size, sql.join("\n")
    assert_not claims.last.source.instance_variable_defined?(:@content_text), "the large page was read in"
  end
end
