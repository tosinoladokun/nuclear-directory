require "test_helper"

# 1 Dec (Infra, DQ): a 17 MB PDF has an open claim. Its row checks its quote in the database, never reading the page in.
class OwnerInboxLargePageTest < ActiveSupport::TestCase
  setup do
    text = "<p>#{'Filler about the utility. ' * ((OwnerInbox::LARGE_PAGE / 26) + 10)}</p>\n<p>Acme   Fission builds\nmicroreactors.</p>"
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
end
