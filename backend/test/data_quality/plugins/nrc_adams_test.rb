require "test_helper"

# The answers are shaped from NRC's ADAMS Public Search API guide; the API
# needs a key the workstation doesn't have.
class DataQuality::Plugins::NrcAdamsTest < ActiveSupport::TestCase
  Plugin = DataQuality::Plugins::NrcAdams
  TODAY = Date.new(2026, 10, 28)
  ANSWER = { "results" => [ { "document" => { "AccessionNumber" => "ML26290A001", "DocumentTitle" => "Kairos Power - Pre-Application Meeting Summary",
    "DocumentDate" => "2026-10-20", "DocumentType" => [ "Meeting Summary" ], "DocketNumber" => "99902069", "content" => "full text", "Url" => "https://adams-search.nrc.gov/ML26290A001" } } ] }.freeze

  setup do
    stub_request(:get, "https://adams-api.nrc.gov/robots.txt").to_return(status: 404)
    @search = stub_request(:post, Plugin::API_URL).with(headers: { "Ocp-Apim-Subscription-Key" => "k" }).to_return(body: ANSWER.to_json, headers: { "Content-Type" => "application/json" })
  end

  def plugin(key: "k") = Plugin.new(fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { }), key:, today: -> { TODAY })
  def crawl(key: "k") = DataQuality::Stages::Crawl.call(plugin: plugin(key:))

  test "is the plug-in for nrc_adams, and runs nightly" do
    assert_instance_of Plugin, DataQuality::Plugin.for("nrc_adams")
    assert_includes DataQuality::DailyCrawlJob::SOURCE_KINDS, "nrc_adams"
  end

  test "without a key it does nothing" do
    assert_equal({ "skipped" => Plugin::NO_KEY }, crawl(key: nil).stats)
    assert_not_requested @search
  end

  test "stores each search's documents' catalogue fields once a day, sending the key, proposing nothing" do
    assert_equal Plugin::SEARCHES.size, crawl.stats.values.count("changed")
    assert_equal Plugin::SEARCHES.size, crawl.stats.values.count("skipped_recent")
    assert_requested @search, times: Plugin::SEARCHES.size
    assert_requested(:post, Plugin::API_URL, times: Plugin::SEARCHES.size) { |request| JSON.parse(request.body)["filters"].last["value"] == "(DocumentDate ge '2026-10-14')" }

    source = Source.find_by!(url: "#{Plugin::API_URL}#pre-application")
    row = JSON.parse(source.content_text)
    assert_equal "ML26290A001", row["AccessionNumber"]
    refute row.key?("content"), "never the document's text"
    refute_includes source.content_text, "\"k\""
    assert_empty plugin.extract(source, nil)
  end

  test "a refused request is recorded" do
    stub_request(:post, Plugin::API_URL).to_return(status: 403, body: "Forbidden")
    assert_equal "blocked", crawl.stats.values.first
    assert Source.find_by!(url: "#{Plugin::API_URL}#pre-application").crawl_blocked?
  end

  test "robots' refusal needs a person at once; repeated blocks too" do
    stub_request(:get, "https://adams-api.nrc.gov/robots.txt").to_return(body: "User-agent: *\nDisallow: /\n")
    crawl
    assert Source.find_by!(url: "#{Plugin::API_URL}#pre-application").crawl_needs_human?
  end

  test "documents with unexpected fields keep their field names" do
    stub_request(:post, Plugin::API_URL).to_return(body: { "results" => [ { "accessionNumber" => "ML1" } ] }.to_json)
    crawl
    assert_equal({ "unexpected_fields" => [ "accessionNumber" ] }, JSON.parse(Source.find_by!(url: "#{Plugin::API_URL}#pre-application").content_text))
  end

  # The fixture is four real lines from production's first read (29 Oct).
  def stored = @stored ||= Source.create!(url: "#{Plugin::API_URL}#pre-application", source_kind: "nrc_adams_index", crawl_status: "ok",
    content_text: file_fixture("nrc_adams/pre-application.txt").read)

  def documents
    stored
    plugin.store_documents
    Source.where(source_kind: "nrc_adams").order(:id)
  end

  def document(text) = documents.find { |source| source.content_text.include?(text) }

  def known(*names)
    names.each do |name|
      company = Organization.find_by(slug: name.parameterize) || Organization.create!(name:)
      company.aliases.find_or_create_by!(alias: name)
      company.verify!(by: "human:tosin") unless company.verified?
    end
  end

  test "each developer document is its own source at its public PDF; operating-plant documents aren't stored" do
    assert_equal 3, documents.size
    assert documents.all? { |source| source.url.start_with?("https://www.nrc.gov/docs/") }
    assert_nil document("Palo Verde")
    assert_equal 0, plugin.store_documents, "written once"
  end

  test "a developer the directory has gets each document as separate evidence" do
    known("Radiant", "Arizona Public Service Co")
    claims = documents.flat_map { |source| plugin.extract(source, nil).map { |c| [ source.url, c ] } }

    radiant = claims.select { |_, c| c[:payload]["name"] == "Radiant" }
    assert_equal 2, radiant.map(&:first).uniq.size, "two accessions, two cited PDFs"
    assert claims.all? { |url, c| plugin.quote_in_source?(Source.find_by!(url:), c[:quote]) }
  end

  test "NRC assigning a project number to a company we have is one news item, never proposed twice" do
    known("Leapfrog Nuclear Co")
    letter = document("Assignment of Project Number")
    news = plugin.extract(letter, nil).select { |c| c[:kind] == "news_item" }.sole[:payload]

    assert_match "Assignment of Project Number", news["title"]
    assert_equal [ "U.S. Nuclear Regulatory Commission", "Leapfrog Nuclear Co" ], news["about"].map { |a| a["name"] }
    assert_equal "2026-10-19", news["published_on"]
    stage = plugin.extract(letter, nil).find { |c| c[:kind] == "licensing_stage" }[:payload]
    assert_equal({ "organization" => { "name" => "Leapfrog Nuclear Co" }, "stage" => "pre_application", "nrc_docket" => "99902187",
      "effective_on" => "2026-10-19" }, stage)

    Candidate.create!(source: letter, kind: "news_item", status: "rejected", quote: "x", payload: news)
    assert_empty plugin.extract(letter, nil).select { |c| c[:kind] == "news_item" }
  end

  test "a developer the directory doesn't have, in a company form, is proposed as a new company (10 Nov)" do
    names = documents.flat_map { |source| plugin.extract(source, nil) }.map { |claim| claim[:payload]["name"] }.uniq
    assert_includes names, "Leapfrog Nuclear Co", "the company the title names"
    refute_includes names, "The Leapfrog Group", "the title names the company: the addressee's affiliation is dropped"
    refute_includes names, "Radiant", "no company form in its name: never proposed"
    refute_includes names, "Arizona Public Service Co", "an operating plant's document isn't read"
  end

  test "an operating plant's 052 docket isn't a developer's" do
    assert Plugin.developer_docket?("05200025")
    Facility.create!(name: "Vogtle 3", nrc_docket: "05200025", status: "operating")
    refute Plugin.developer_docket?("05200025")
    assert Plugin.developer_docket?("99902187")
  end

  test "project-number news: only the last 60 days, at most 5 a read" do
    known("Leapfrog Nuclear Co")
    later = Plugin.new(fetcher: DataQuality::Fetcher.new(sleeper: ->(_) { }), key: "k", today: -> { Date.new(2027, 1, 30) })
    assert_empty later.extract(document("Assignment of Project Number"), nil).select { |c| c[:kind] == "news_item" }, "older than 60 days"
    assert_equal 5, Plugin::NEWS_PER_READ
  end

  test "the project-number letter's stage reaches the directory as a pending pre-application stage (#650)" do
    known("Leapfrog Nuclear Co")
    documents
    DataQuality::Stages::Extract.call(plugin:)
    run = DataQuality::Stages::Match.call(plugin:)
    assert_equal 0, run.stats["write_errors"]
    stage = LicensingStage.find_by!(nrc_docket: "99902187")
    assert_equal [ "pre_application", Date.new(2026, 10, 19), "pending" ], stage.values_at(:stage, :effective_on, :verification_status)
  end

  test "a letter extracted before stages existed is extracted again" do
    letter = document("Assignment of Project Number")
    letter.update_columns(extracted_sha256: letter.content_sha256, extracted_rows_sha256: letter.content_sha256)
    plugin.store_documents
    assert_nil letter.reload.extracted_sha256
    known("Leapfrog Nuclear Co")
    DataQuality::Stages::Extract.call(plugin:)
    assert Candidate.exists?(source: letter, kind: "licensing_stage")
  end

  test "an older document no longer in the searches is still extracted again for a new version" do
    old = Source.create!(url: "https://www.nrc.gov/docs/ML2601/ML26010A001.pdf", source_kind: "nrc_adams", crawl_status: "ok",
      content_text: "{}", content_sha256: "a", extracted_sha256: "a", extracted_rows_sha256: "old")
    plugin.store_documents
    assert_nil old.reload.extracted_sha256
  end

  test "a document extracted at stages-1 is extracted again and proposes its new company (10 Nov)" do
    letter = document("Assignment of Project Number")
    stale = Digest::SHA256.hexdigest("stages-1\n#{letter.content_text}")
    letter.update_columns(extracted_sha256: letter.content_sha256, extracted_rows_sha256: stale)
    plugin.store_documents
    assert_nil letter.reload.extracted_sha256
    DataQuality::Stages::Extract.call(plugin:)
    assert(Candidate.where(source: letter, kind: "organization").any? { |c| c.payload["name"] == "Leapfrog Nuclear Co" })
  end

  test "document and public-comment titles are not companies (#1080)" do
    company = ->(head) { DataQuality::Plugins::NrcAdams.company_in(head) }
    matador = "Fermi America LLC (dba Fermi America); Project Matador Advanced Energy and Intelligence Campus AP1000 Units 1-4; " \
      "Project Matador Nuclear Units 1-4; Draft Environmental Impact Statement"
    portal = "Online Reference Portal Information Access Agreement Between Nuclear Regulatory Commission and BlueCore Energy, Inc."
    [ "X Energy, LLC (X-energy), Presentation Materials: Xe-100 Fire Protection Program Approach, Revision 1",
      "Letter Regarding #{portal}", "Enclosure, #{portal}", portal,
      "Comment (50) of Mike McCullowugh on #{matador}", "Comment (53) of Anonymous on #{matador}", "Comment (49) of Robert Posert on #{matador}",
      "Ltr to Virginia State Corporation Commission", "Agreement, Inc" ].each { |head| assert_nil company.(head), head }
    { "Oklo, Inc." => "Oklo, Inc", "Leapfrog Nuclear Co." => "Leapfrog Nuclear Co", "Holtec International, LLC" => "Holtec International, LLC",
      "Advanced Float Co., Ltd" => "Advanced Float Co., Ltd", "Acme Energy, Inc. (AEI)" => "Acme Energy, Inc. (AEI)" }.each do |head, name|
      assert_equal name, company.(head)
    end
  end

  test "a letter to a state commission proposes no company, and one to a developer still finds it (#1080)" do
    names = ->(title, addressee) do
      DataQuality::Plugins::NrcAdams.organizations("DocumentTitle" => title, "AuthorAffiliation" => [ "NRC/OAR" ], "AddresseeAffiliation" => [ addressee ])
        .select { |name| DataQuality::Plugins::NrcAdams.lead_name?(name) }
    end
    assert_empty names.("Ltr to Virginia State Corporation Commission - North Anna - NOI for Scoping", "State of VA, Corporation Commission, Division of Public Utility Regulation")
    assert_equal [ "BlueCore Energy, Inc" ], names.("Letter Regarding Online Reference Portal Information Access Agreement Between Nuclear Regulatory Commission and BlueCore Energy, Inc.", "BlueCore Energy, Inc")
  end

  test "a title's company is the company only, never the document's own name (DQ, 11 Nov)" do
    company = ->(head) { DataQuality::Plugins::NrcAdams.company_in(head) }
    assert_equal "Oklo, Inc", company.("Summary Report on the Regulatory Audit of Topical Report, Oklo, Inc")
    assert_equal "AEP Nuclear Company", company.("Assignment of Project Number for AEP Nuclear Company")
    assert_equal "Leapfrog Nuclear Co", company.("Leapfrog Nuclear Co")
    assert_nil company.("Summary Report on the Regulatory Audit"), "no company named"
  end

  test "a title with no spaced hyphen still gives its company, ahead of the addressee (Copilot)" do
    doc = { "DocumentTitle" => "Assignment of Project Number for AEP Nuclear Company", "AddresseeAffiliation" => [ "Other Group" ] }
    assert_equal [ "AEP Nuclear Company" ], DataQuality::Plugins::NrcAdams.organizations(doc)
  end
end
