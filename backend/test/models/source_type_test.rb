require "test_helper"

# What kind of page a finding is from (#1030), worked out from the host alone.
class SourceTypeTest < ActiveSupport::TestCase
  test "the company's own site, any page or subdomain of it, is the company" do
    assert_equal :company, SourceType.for("https://www.acmefission.com/about", "acmefission.com")
    assert_equal :company, SourceType.for("https://news.acmefission.com/2026/x", "acmefission.com")
    assert_equal :company, SourceType.for("https://acmefission.co.uk/", "www.acmefission.co.uk")
  end

  test "another tenant of a shared hosting domain is not the company's own site" do
    assert_equal :company, SourceType.for("https://acme.wordpress.com/about", "acme.wordpress.com")
    assert_equal :other, SourceType.for("https://unrelated.wordpress.com/about", "acme.wordpress.com")
    assert_equal :other, SourceType.for("https://notacme.wordpress.com/", "acme.wordpress.com")
  end

  test "a government host or a regulator filing site is an official record" do
    %w[https://www.sec.gov/cgi-bin/browse-edgar https://data.sec.gov/submissions/CIK1.json https://www.nrc.gov/info-finder/x.html
       https://www.osti.gov/biblio/1 https://www.usaspending.gov/recipient/x https://sam.gov/entity/x https://sos.ca.gov/x
       https://www.gov.uk/x https://find-and-update.company-information.service.gov.uk/company/1 https://www.sedarplus.ca/x].each do |url|
      assert_equal :official, SourceType.for(url, "acmefission.com"), url
    end
  end

  test "news, directories and everything else are news or third party; a look-alike host is not official" do
    %w[https://www.world-nuclear-news.org/a https://www.linkedin.com/company/acme https://notgov.com/a https://gov.example.com/a https://sec.gov.evil.com/a].each do |url|
      assert_equal :other, SourceType.for(url, "acmefission.com"), url
    end
    assert_equal :other, SourceType.for("", "acmefission.com")
    assert_equal :other, SourceType.for("not a url", nil)
  end

  test "the company's own domain wins even when it is a government one" do
    assert_equal :company, SourceType.for("https://www.inl.gov/about", "inl.gov")
  end

  test "findings stating the same fact list the company's own and the official record before the rest, others keep their order" do
    items = [ [ :a, :other ], [ :b, :other ], [ :c, :official ], [ :d, :company ], [ :e, :other ] ]
    fact = ->(item) { item.first == :b || item.first == :c || item.first == :d ? :hq : item.first }
    ordered = SourceType.order(items, fact:, type: ->(item) { item.last })
    assert_equal %i[a d c b e], ordered.map(&:first)
  end

  test "findings of other facts never move: each fact is sorted within the places it already had" do
    items = [ [ :hq1, :other ], [ :desc, :other ], [ :hq2, :company ] ]
    fact = ->(item) { item.first.to_s.start_with?("hq") ? :hq : item.first }
    assert_equal %i[hq2 desc hq1], SourceType.order(items, fact:, type: ->(item) { item.last }).map(&:first)
    same = [ [ :hq1, :other ], [ :desc, :other ], [ :hq2, :other ] ]
    assert_equal %i[hq1 desc hq2], SourceType.order(same, fact:, type: ->(item) { item.last }).map(&:first)
  end
end
