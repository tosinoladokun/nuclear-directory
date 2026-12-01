require "test_helper"

class SourceTest < ActiveSupport::TestCase
  test "domain comes from the url" do
    source = Source.create!(url: "https://www.Energy.gov/ne/articles/x", source_kind: "web_page")
    assert_equal "energy.gov", source.domain
    assert source.crawl_pending?
  end

  test "url is unique" do
    dup = Source.new(url: sources(:nrc).url, source_kind: "web_page")
    assert_not dup.valid?
  end

  test "a source with evidence can't be deleted" do
    Evidence.create!(subject: organizations(:terrapower), source: sources(:nrc), found_by: "crawler")
    assert_not sources(:nrc).destroy
  end

  test "a bare homepage has one address, without the trailing slash, and a lookup with the slash finds it (#670)" do
    source = Source.create!(url: " https://www.mit.edu/ ", source_kind: "web_page")

    assert_equal "https://www.mit.edu", source.url
    assert_equal source, Source.find_by(url: "https://www.mit.edu/")
    assert_equal source, Source.find_or_create_by!(url: "https://www.mit.edu/") { |s| s.source_kind = "web_page" }
    assert_equal "https://www.orano.group/usa/en/", Source.normalize_value_for(:url, "https://www.orano.group/usa/en/"), "a path keeps its slash"
    assert_equal "https://example.com/?q=1", Source.normalize_value_for(:url, "https://example.com/?q=1")
  end

  # 1 Dec (Infra): admin pages read sources without their stored text, and only the text they use.
  test "a source read without its text reads it when asked, and several together in one query" do
    pages = 2.times.map { |n| Source.create!(url: "https://example.com/light/#{n}", source_kind: "web_page", content_text: "page #{n}") }
    light = Source.without_content.where(id: pages.map(&:id)).order(:id).to_a
    assert_not light.first.has_attribute?(:content_text)

    queries = []
    ActiveSupport::Notifications.subscribed(->(*, payload) { queries << payload[:sql] }, "sql.active_record") do
      assert_equal "page 0", light.first.content_text
      assert_equal "page 0", light.first.content_text
    end
    assert_equal 1, queries.size, "read once, then kept"

    other = Source.without_content.where(id: pages.map(&:id)).order(:id).to_a
    queries.clear
    ActiveSupport::Notifications.subscribed(->(*, payload) { queries << payload[:sql] }, "sql.active_record") do
      Source.load_content(other)
      assert_equal [ "page 0", "page 1" ], other.map(&:content_text)
    end
    assert_equal 1, queries.size, "both in one query"

    claim = Candidate.create!(source: pages.last, kind: "organization", payload: { "name" => "x" }, quote: "q", status: "new")
    Source.preload_light([ claim = Candidate.find(claim.id) ])
    assert claim.association(:source).loaded?
    assert_not claim.source.has_attribute?(:content_text)
    assert_equal "page 1", claim.source.content_text
  end
end
