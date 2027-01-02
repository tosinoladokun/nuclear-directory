require "test_helper"

# Enrich (#479): the button asks for a company's pages to be read; its
# findings are decided on its Enrich page (Tosin: "I should be able to
# confirm it"), through the same approval as Checks.
class Admin::RecordEnrichTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    sign_in_as users(:admin)
    @company = Organization.create!(name: "Acme Fission", website: "https://www.acmefission.com/", domain: "acmefission.com",
      verification_status: "verified", verified_by: "human:tosin")
    @page = Source.create!(url: "https://www.acmefission.com/about", source_kind: "company_pages", crawl_status: "ok", content_sha256: "sha",
      content_text: "Acme Fission is headquartered in Austin.")
    # An earlier, decided batch: this one isn't the source kind's first (which waits for Data Quality).
    earlier = CrawlRun.create!(stage: "extract", source_kind: "company_pages", status: "succeeded", started_at: 2.days.ago)
    Candidate.create!(source: @page, crawl_run: earlier, kind: "organization", payload: { "name" => "Earlier" }, quote: "q", status: "rejected")
    run = CrawlRun.create!(stage: "extract", source_kind: "company_pages", status: "succeeded", started_at: 1.hour.ago)
    @agreed = Candidate.create!(source: @page, crawl_run: run, kind: "organization", payload: { "name" => "Acme Fission", "hq_city" => "Austin" },
      quote: "Acme Fission is headquartered in Austin.", status: "matched", subject_type: "Organization", subject_id: @company.id,
      ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
    @unsure = Candidate.create!(source: @page, crawl_run: run, kind: "organization", payload: { "name" => "Acme Fission", "founded_year" => "2019" },
      quote: "Acme Fission is headquartered in Austin.", status: "needs_review", notes: "unsure", subject_type: "Organization", subject_id: @company.id,
      ai_recommendation: "needs_review", ai_source_sha256: "sha")
  end

  def enrich_path = admin_record_enrich_path(type: "Organization", id: @company.id)

  test "a company's page has Enrich; the button asks for its pages and queues the read" do
    get admin_record_path(type: "Organization", id: @company.id)
    assert_select "form[action=?][method=post] button", enrich_path, text: "Enrich"
    assert_select "a[href=?]", enrich_path, text: "Enrich", count: 0

    assert_enqueued_with(job: DataQuality::RunJob, args: [ "company_pages" ]) { post enrich_path }
    assert @company.reload.enrich_requested_at
    assert @company.enrich_deep, "a click reads deep (#758); the nightly gap fill doesn't set it"
    assert_equal "owner", @company.enrich_requested_by, "his click's findings stay off Today"
    follow_redirect!
    assert_select ".nd-panel", /Reading acmefission\.com now/
  end

  test "a description that doesn't say its nuclear work isn't a finding here; one that does is (Tosin, 27 Dec)" do
    held, said = [ "Makes software for crews.", "Makes fuel for reactors." ].map do |description|
      Candidate.create!(source: @page, crawl_run: @agreed.crawl_run, kind: "organization", payload: { "name" => "Acme Fission", "description" => description },
        quote: "Acme Fission is headquartered in Austin.", status: "matched", subject_type: "Organization", subject_id: @company.id)
    end
    says_nuclear_work(said)
    get enrich_path
    assert_select "#finding-#{said.id}", 1
    assert_select "#finding-#{held.id}", 0
    assert_no_match "software for crews", response.body

    post admin_record_enrich_decide_path(type: "Organization", id: @company.id, candidate_id: held.id, decision: "approve")
    assert held.reload.status_matched?
  end

  test "its findings, each with its quote, source and Joy's verdict, approved or rejected here" do
    get enrich_path
    assert_select "#finding-#{@agreed.id} .type-body-strong", "Headquarters city: Austin"
    assert_select "#finding-#{@agreed.id}", /“Acme Fission is headquartered in Austin\.”.*acmefission\.com.*✓ Joy: accept/m
    assert_select ".nd-panel a[href=?]", "https://www.acmefission.com/", text: "acmefission.com"
    assert_select ".nd-panel button.nd-btn--outline", "Read its pages"
    assert_select "p", "No Approve all here: these change what a person already decided, so approve them one at a time."
    assert_select "#finding-#{@unsure.id}", /Joy: check it/
    assert_select "#finding-#{@agreed.id} .nd-btn--primary", "Approve"

    post admin_record_enrich_decide_path(type: "Organization", id: @company.id, candidate_id: @unsure.id, decision: "reject")
    assert @unsure.reload.status_rejected?
    assert_equal "human:tosin", @unsure.reviewed_by
  end

  test "each finding says whose page it is on, and the company's own and the official record come before news for the same fact (#1030)" do
    run = CrawlRun.order(:started_at).last
    news = Source.create!(url: "https://www.world-nuclear-news.org/acme", source_kind: "company_pages", crawl_status: "ok", content_sha256: "n", enrich_organization_id: @company.id)
    sec = Source.create!(url: "https://data.sec.gov/submissions/CIK0001849056.json?enrich=1", source_kind: "company_pages", crawl_status: "ok", content_sha256: "s",
      enrich_organization_id: @company.id)
    from_news = Candidate.create!(source: news, crawl_run: run, kind: "organization", payload: { "name" => "Acme Fission", "hq_city" => "Dallas", "hq_state" => "TX" },
      quote: "Dallas-based Acme Fission", status: "needs_review", subject_type: "Organization", subject_id: @company.id)
    official = Candidate.create!(source: sec, crawl_run: run, kind: "organization", payload: { "name" => "Acme Fission", "hq_city" => "Austin", "hq_state" => "TX" },
      quote: "Austin, TX", status: "matched", subject_type: "Organization", subject_id: @company.id)
    # The news finding is the oldest here, so unordered it would list first.
    from_news.update_columns(created_at: 3.minutes.ago)
    get enrich_path
    assert_select "#finding-#{@agreed.id}", /Company site/
    assert_select "#finding-#{from_news.id} span.whitespace-nowrap", "News or third party"
    assert_select "#finding-#{official.id}", /Official record/
    assert_select "#finding-#{from_news.id}", /News or third party/
    ids = css_select("li.nd-wait").map { |li| li["id"].delete_prefix("finding-").to_i }
    assert_operator ids.index(@agreed.id), :<, ids.index(official.id)
    assert_operator ids.index(official.id), :<, ids.index(from_news.id)
  end

  test "Approve all Joy agrees with takes only the list shown, only what Joy recommends, never a change to a decided record" do
    get enrich_path
    assert_select "button", text: /Approve all Joy agrees with/, count: 0 # the company was decided by a person: one at a time

    @company.update_columns(verification_status: "pending", verified_by: nil)
    VerificationEvent.correct_history { VerificationEvent.where(subject: @company).delete_all }
    get enrich_path
    assert_select "button", /Approve all Joy agrees with \(1\)/

    post admin_record_enrich_agreed_path(type: "Organization", id: @company.id), params: { ids: [ @agreed.id ], shown: "stale" }
    assert_match "The list changed since you opened it", flash[:alert]
    assert @agreed.reload.status_matched?

    post admin_record_enrich_agreed_path(type: "Organization", id: @company.id),
      params: { ids: [ @agreed.id ], shown: Admin::CandidatesController.fingerprint([ @agreed.id ]) }
    assert_equal "Approved 1 finding.", flash[:notice], flash[:alert]
    assert @agreed.reload.status_merged?
    assert @unsure.reload.status_needs_review?
  end

  test "a company with no website: the click asks for a search for its site (#1084); another company's claims can't be decided here" do
    @company.update_columns(website: nil, enrich_requested_at: nil, enriched_at: nil)
    get enrich_path
    assert_select ".nd-panel", /It has no website yet\. It searches the web for one/

    assert_enqueued_with(job: DataQuality::RunJob, args: [ "company_pages" ]) { post enrich_path }
    assert_match "Looking for its website", flash[:notice]
    assert @company.reload.enrich_requested_at
    get enrich_path
    assert_select ".nd-panel", /Looking for its website now/

    other = Organization.create!(name: "Other Co")
    elsewhere = Candidate.create!(source: Source.create!(url: "https://other.example/x", source_kind: "web_page"), kind: "organization",
      payload: { "name" => "Other Co" }, quote: "q", status: "matched", subject_type: "Organization", subject_id: other.id)
    post admin_record_enrich_decide_path(type: "Organization", id: @company.id, candidate_id: elsewhere.id, decision: "approve")
    assert_response :not_found
  end

  test "a stock listing reads as one finding; approved, it's on the company's page with a Google Finance link" do
    listing = Candidate.create!(source: @page, kind: "organization", payload: { "name" => "Acme Fission", "exchange" => "NASDAQ", "ticker" => "ACME" },
      quote: "Acme Fission trades on NASDAQ under the symbol ACME.", status: "matched", subject_type: "Organization", subject_id: @company.id,
      ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
    get enrich_path
    assert_select "#finding-#{listing.id} .type-body-strong", "Listed on NASDAQ as ACME"

    post admin_record_enrich_decide_path(type: "Organization", id: @company.id, candidate_id: listing.id, decision: "approve")
    assert_equal [ "NASDAQ", "ACME" ], @company.reload.values_at(:exchange, :ticker), flash[:alert]
    get admin_record_path(type: "Organization", id: @company.id)
    assert_select "a.whitespace-nowrap[href=?]", "https://www.google.com/finance/quote/ACME:NASDAQ", text: /Google Finance/
  end

  test "findings from its SEC record show on its Enrich page too" do
    @company.update_columns(sec_cik: "0001849056")
    edgar = Source.create!(url: "https://data.sec.gov/submissions/CIK0001849056.json?enrich=1", source_kind: "company_pages", crawl_status: "ok", content_sha256: "sha")
    found = Candidate.create!(source: edgar, kind: "organization", payload: { "name" => "Acme Fission", "legal_name" => "ACME FISSION INC." },
      quote: '"name":"ACME FISSION INC."', status: "matched", subject_type: "Organization", subject_id: @company.id, ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
    get enrich_path
    assert_select "#finding-#{found.id} .type-body-strong", "Legal name: ACME FISSION INC."
  end

  test "a finding shows the value it would replace; a site that couldn't be read says so; older findings stay in Checks" do
    @company.update_columns(hq_city: "Dallas")
    get enrich_path
    assert_select "#finding-#{@agreed.id}", /Now: Dallas\. Approving replaces it\./

    Source.create!(url: "https://www.acmefission.com/", source_kind: "company_pages", crawl_status: "blocked", status_reason: "HTTP 403")
    @company.update_columns(enrich_requested_at: 10.minutes.ago, enriched_at: 5.minutes.ago)
    @agreed.update_columns(created_at: 1.hour.ago) # found by an earlier request
    get enrich_path
    assert_select ".nd-panel", /Its site couldn't be read: HTTP 403/
    assert_select "#finding-#{@agreed.id}", 0, "a finding from before this request is left to Checks"
  end

  test "a funding round reads plainly and waits for a person, never in the shortcut" do
    round = Candidate.create!(source: @agreed.source, crawl_run: @agreed.crawl_run, kind: "deal_term", quote: "Acme Fission closed a $37 million Series B.",
      payload: { "organization" => { "name" => @company.name }, "link_type" => "Organization", "term_type" => "funding_round", "status" => "announced",
        "external_id" => "page:x#series b", "amount_usd" => "37000000.0", "round" => "Series B", "starts_on" => "2024-12-06" },
      status: "new", ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
    get enrich_path
    assert_select "#finding-#{round.id} .type-body-strong", "Funding round: Series B, $37,000,000, 6 Dec 2024"
    assert_select "form[action=?] input[name='ids[]'][value=?]", admin_record_enrich_agreed_path(type: "Organization", id: @company.id), round.id.to_s, 0
  end

  test "two fields for a pending company are both approved in one Approve all; an unusable website isn't asked for" do
    @company.update_columns(verification_status: "pending", verified_by: nil)
    @unsure.update_columns(status: "matched", notes: nil, ai_recommendation: "recommend_publish")
    ids = [ @agreed.id, @unsure.id ].sort
    post admin_record_enrich_agreed_path(type: "Organization", id: @company.id), params: { ids:, shown: Admin::CandidatesController.fingerprint(ids) }
    assert_equal "Approved 2 findings.", flash[:notice], flash[:alert]
    assert_equal [ "Austin", 2019 ], [ @company.reload.hq_city, @company.founded_year ]

    @company.update_columns(website: "acmefission.com", enrich_requested_at: nil)
    assert_no_enqueued_jobs { post enrich_path }
    assert_nil @company.reload.enrich_requested_at
    assert_match "needs to be a full https:// address", flash[:alert]
  end

  test "while its findings are being worked out, or after that failed, the page says so instead of 'Nothing waiting'" do
    Candidate.where(id: [ @agreed.id, @unsure.id ]).update_all(status: "rejected")
    @company.update_columns(enrich_requested_at: 10.minutes.ago, enriched_at: 5.minutes.ago)
    run = CrawlRun.create!(stage: "extract", source_kind: "company_pages", status: "running", started_at: 4.minutes.ago)
    get enrich_path
    assert_select "p", /Working out what they state now/
    run.update!(status: "failed", error: "model timeout")
    get enrich_path
    assert_select "p", /stopped with an error\. Read its pages again to retry\./
    assert_select "p", text: /Found nothing new/, count: 0
  end

  test "the website claim from the search for its site is on the Enrich page and can be approved there (#1084)" do
    @company.update_columns(website: nil, enrich_requested_at: 1.hour.ago)
    page = Source.create!(url: "https://acmefission.example/#lead", source_kind: "lead_finder", title: "Acme Fission", crawl_status: "ok", enrich_organization_id: @company.id)
    claim = Candidate.create!(source: page, kind: "organization", payload: { "name" => "ACME Fission Inc", "website" => "https://acmefission.example" },
      quote: "ACME Fission Inc builds reactors.", status: "matched", subject_type: "Organization", subject_id: @company.id)
    other = Source.create!(url: "https://other.example/#lead", source_kind: "lead_finder", title: "Other", crawl_status: "ok")
    elsewhere = Candidate.create!(source: other, kind: "organization", payload: { "name" => "Other", "website" => "https://other.example" },
      quote: "Other.", status: "matched", subject_type: "Organization", subject_id: @company.id)
    assert_includes Admin::RecordEnrichController.finding_ids(@company), claim.id
    assert_not_includes Admin::RecordEnrichController.finding_ids(@company), elsewhere.id, "a finder page made for another company"
    get enrich_path
    assert_select "#finding-#{claim.id}"
    post admin_record_enrich_decide_path(type: "Organization", id: @company.id, candidate_id: claim.id, decision: "reject")
    assert_equal "Rejected.", flash[:notice], flash[:alert]
  end

  test "one click on Enrich queues the read and lands on the Enrich page with its status (#1082)" do
    @company.update_columns(enrich_requested_at: nil, enriched_at: nil)
    assert_enqueued_with(job: DataQuality::RunJob, args: [ "company_pages" ]) do
      post enrich_path
    end
    assert_redirected_to enrich_path
    follow_redirect!
    assert_match "Reading its pages", flash[:notice]
    assert_select ".nd-panel", /Reading .* now/
  end

  test "while it runs the Enrich page shows its step and refreshes itself; when done it stops (#1082)" do
    @company.update_columns(enrich_requested_at: 2.minutes.ago, enriched_at: nil)
    get enrich_path
    assert_select "meta[http-equiv=refresh]"
    assert_select "#enrich-progress", /In progress/
    assert_select "#enrich-progress li", text: "Reading its pages: now"

    @company.update_columns(enriched_at: 1.minute.ago)
    get enrich_path
    assert_select "#enrich-progress li", text: "Reading its pages: done"
    assert_select "#enrich-progress li", text: "Pulling out what they state: now"

    CrawlRun.create!(stage: "extract", source_kind: "company_pages", status: "succeeded", started_at: 50.seconds.ago, finished_at: 40.seconds.ago, stats: { "sources" => 0 })
    get enrich_path
    assert_select "#enrich-progress li", text: "Checking each finding: now"
    assert_select "meta[http-equiv=refresh]"

    CrawlRun.create!(stage: "match", source_kind: "company_pages", status: "failed", error: "x", started_at: 35.seconds.ago, finished_at: 33.seconds.ago)
    get enrich_path
    assert_select "#enrich-progress", 0, "a failed later stage ends the checking: no refresh forever"
    assert_select "meta[http-equiv=refresh]", 0
    assert_select "p", /stopped with an error/
    assert_select "p", text: /Found nothing new/, count: 0
    CrawlRun.last.destroy
    CrawlRun.create!(stage: "verify", source_kind: "company_pages", status: "succeeded", started_at: 30.seconds.ago, finished_at: 20.seconds.ago)
    Candidate.where(id: [ @agreed.id, @unsure.id ]).update_all(status: "rejected")
    get enrich_path
    assert_select "#enrich-progress", 0
    assert_select "meta[http-equiv=refresh]", 0
    assert_select "p", /Found nothing new/
    assert_select "p", "Anything its pages state is decided already, or isn't a fact we keep."
    # A page that couldn't be read: no claim that it's unchanged.
    Source.create!(url: @company.website, source_kind: "company_pages", crawl_status: "blocked", http_status: 403)
    get enrich_path
    assert_select "p", /Found nothing new/
    assert_select "p", "Some of its pages couldn't be read, so there may be more to find."

    @company.update_columns(enrich_requested_at: nil, enriched_at: nil)
    get enrich_path
    assert_select "meta[http-equiv=refresh]", 0, "never asked: nothing running"
  end

  test "a crawl that failed stops the page refreshing and says to read again, queued or reading (#1082, Copilot)" do
    @company.update_columns(enrich_requested_at: 10.minutes.ago, enriched_at: nil)
    get enrich_path
    assert_select "meta[http-equiv=refresh]"
    CrawlRun.create!(stage: "crawl", source_kind: "company_pages", status: "failed", error: "boom", started_at: 9.minutes.ago)
    get enrich_path
    assert_select "meta[http-equiv=refresh]", 0
    assert_select "#enrich-progress", 0
    assert_select "p", /Reading its pages stopped with an error.*Read its pages again to retry/
    assert_equal :stopped, Admin::RecordEnrichController.status(@company)

    @company.update_columns(enriched_at: 8.minutes.ago)
    get enrich_path
    assert_select "meta[http-equiv=refresh]", 0, "crawled then failed before extract started"
    assert_equal :stopped, Admin::RecordEnrichController.status(@company)
    @company.update_columns(enrich_requested_at: 1.minute.ago, enriched_at: nil)
    assert_equal :queued, Admin::RecordEnrichController.status(@company), "an earlier failure isn't this request's"
  end

  test "a request held for over an hour stops refreshing and says so (#1082)" do
    @company.update_columns(enrich_requested_at: 2.hours.ago, enriched_at: nil)
    get enrich_path
    assert_select "#enrich-progress", /Still waiting; it may run tonight\. Reload to check\./
    assert_select "meta[http-equiv=refresh]", 0
    @company.update_columns(enrich_requested_at: 50.minutes.ago)
    get enrich_path
    assert_select "meta[http-equiv=refresh]"
    assert_select "#enrich-progress", /refreshes by itself/
  end

  test "the company's admin page says where its Enrich is: queued, reading, stopped, then its findings (#758)" do
    show = -> { get admin_record_path(type: "Organization", id: @company.id) }
    show.call
    assert_select "#enrich-status", 0, "never asked"
    @company.update_columns(enrich_requested_at: 10.minutes.ago, enriched_at: nil)
    show.call
    assert_select "#enrich-status a[href=?]", enrich_path, text: "Enrich: queued. See progress"
    @company.update_columns(enriched_at: 5.minutes.ago)
    show.call
    assert_select "#enrich-status", "Enrich: reading its pages. See progress"
    run = CrawlRun.create!(stage: "extract", source_kind: "company_pages", status: "failed", error: "x", started_at: 4.minutes.ago)
    show.call
    assert_select "#enrich-status", "Enrich: stopped. See why"
    run.update!(status: "succeeded")
    Candidate.where(id: [ @agreed.id, @unsure.id ]).update_all(created_at: 3.minutes.ago)
    show.call
    assert_select "#enrich-status", "Enrich: 2 findings to decide"
    Candidate.where(id: [ @agreed.id, @unsure.id ]).update_all(status: "rejected")
    show.call
    assert_select "#enrich-status", "Enrich: nothing new found"
    @company.update_columns(verification_status: "unpublished")
    show.call
    assert_select "#enrich-status", 0, "a record taken off has no Enrich page to link to"
  end

  test "a trade-press lead isn't a finding here" do
    @agreed.update_columns(payload: @agreed.payload.merge("lead" => true))
    get enrich_path
    assert_select "#finding-#{@agreed.id}", 0
  end

  test "a later company's extraction doesn't stand in for this one's" do
    Candidate.where(id: [ @agreed.id, @unsure.id ]).update_all(status: "rejected")
    @company.update_columns(enrich_requested_at: 10.minutes.ago, enriched_at: 9.minutes.ago)
    CrawlRun.create!(stage: "extract", source_kind: "company_pages", status: "succeeded", started_at: 8.minutes.ago)
    CrawlRun.create!(stage: "verify", source_kind: "company_pages", status: "succeeded", started_at: 7.minutes.ago)
    CrawlRun.create!(stage: "extract", source_kind: "company_pages", status: "failed", error: "x", started_at: 2.minutes.ago) # another company's
    get enrich_path
    assert_select "p", text: /stopped with an error/, count: 0
    assert_select "p", /Found nothing new/
  end

  test "his retry of a Data Quality request starts a request of its own with a fresh time (Copilot)" do
    @company.update_columns(enrich_requested_at: 3.hours.ago, enriched_at: 2.hours.ago, enrich_requested_by: "dq")
    CrawlRun.create!(stage: "extract", source_kind: "company_pages", status: "failed", error: "x", started_at: 90.minutes.ago)
    post enrich_path
    @company.reload
    assert_equal "owner", @company.enrich_requested_by
    assert_operator @company.enrich_requested_at, :>, 1.minute.ago, "not DQ's old time: its earlier findings stay in Today"

    # His own failed request resumes as before: the request time and findings stay.
    @company.update_columns(enrich_requested_at: 3.hours.ago, enriched_at: 2.hours.ago, enrich_requested_by: "owner")
    post enrich_path
    assert_nil @company.reload.enriched_at
    assert_operator @company.enrich_requested_at, :<, 2.hours.ago
  end


  # Another page stating what @agreed states.
  def copy_of(claim, url, **attrs)
    page = Source.create!(url:, source_kind: "company_pages", crawl_status: "ok", content_sha256: "sha", content_text: claim.quote, enrich_organization_id: @company.id)
    Candidate.create!(source: page, crawl_run: claim.crawl_run, kind: claim.kind, payload: claim.payload, quote: claim.quote, status: "matched",
      subject_type: claim.subject_type, subject_id: claim.subject_id, ai_recommendation: "recommend_publish", ai_source_sha256: "sha", **attrs)
  end

  test "a fact several pages state is one card with its other pages; one Approve settles every copy (Tosin, 27 Dec)" do
    news = copy_of(@agreed, "https://news.example/acme")
    own = copy_of(@agreed, "https://www.acmefission.com/news")
    get enrich_path
    assert_select "li.nd-wait", 2, "the headquarters once, and the founding year"
    assert_select "h2 .nd-num", "2"
    assert_select "#finding-#{@agreed.id} summary", "Also stated on 2 other pages"
    assert_select "#copies-#{@agreed.id} #copy-#{news.id}", /news\.example.*News or third party/m
    assert_select "#copies-#{@agreed.id} #copy-#{own.id} a[href=?]", "https://www.acmefission.com/news"
    assert_select "#finding-#{@agreed.id} form[action*=approve] input[name='ids[]']", 3
    assert_equal 2, EnrichFindings.count(@company)

    post admin_record_enrich_decide_path(type: "Organization", id: @company.id, candidate_id: @agreed.id, decision: "approve"), params: { ids: [ @agreed.id, own.id, news.id ] }
    assert_equal "Approved.", flash[:notice], flash[:alert]
    assert_equal "Austin", @company.reload.hq_city
    assert_equal %w[merged merged merged], [ @agreed, own, news ].map { |claim| claim.reload.status }
    assert @unsure.reload.status_needs_review?, "another fact is still his to decide"
    get enrich_path
    assert_select "li.nd-wait", 1
  end

  test "one Reject turns down every copy; pages that disagree stay two cards" do
    copy = copy_of(@agreed, "https://www.acmefission.com/news")
    other = copy_of(@agreed, "https://news.example/acme", payload: @agreed.payload.merge("hq_city" => "Dallas"))
    get enrich_path
    assert_select "#finding-#{@agreed.id} .type-body-strong", "Headquarters city: Austin"
    assert_select "#finding-#{other.id} .type-body-strong", "Headquarters city: Dallas"

    # A form that mixes two facts decides nothing.
    post admin_record_enrich_decide_path(type: "Organization", id: @company.id, candidate_id: @agreed.id, decision: "reject"), params: { ids: [ @agreed.id, other.id ] }
    assert_response :not_found
    assert @agreed.reload.status_matched?

    post admin_record_enrich_decide_path(type: "Organization", id: @company.id, candidate_id: @agreed.id, decision: "reject"), params: { ids: [ @agreed.id, copy.id ] }
    assert_equal "Rejected.", flash[:notice], flash[:alert]
    assert_equal %w[rejected rejected matched], [ @agreed, copy, other ].map { |claim| claim.reload.status }
  end

  test "a Reject that can't be finished takes nothing back halfway: every copy stays open (DQ)" do
    copy = copy_of(@agreed, "https://www.acmefission.com/news")
    refuse = ->(candidate, **) { candidate.id == copy.id ? [ "its record couldn't be retired" ] : [] }
    original = DataQuality::Review.method(:retire_proposal)
    DataQuality::Review.define_singleton_method(:retire_proposal, &refuse)
    post admin_record_enrich_decide_path(type: "Organization", id: @company.id, candidate_id: @agreed.id, decision: "reject"), params: { ids: [ @agreed.id, copy.id ] }
    assert_match "its record couldn't be retired", flash[:alert]
    assert_equal %w[matched matched], [ @agreed, copy ].map { |claim| claim.reload.status }
  ensure
    DataQuality::Review.define_singleton_method(:retire_proposal, original) if original
  end

  test "a page Joy or Data Quality questions shows on the closed card (Design)" do
    copy_of(@agreed, "https://news.example/a", ai_recommendation: "needs_review")
    get enrich_path
    assert_select "#copies-#{@agreed.id} summary", "Also stated on 1 other page. Joy: check it"
    copy_of(@agreed, "https://news.example/b", dq_recommendation: "reject", dq_reason: "Another Acme.")
    get enrich_path
    assert_select "#copies-#{@agreed.id} summary", "Also stated on 2 other pages. Joy: check 1 of them. Data Quality says no to 1 of them"
  end

  test "a copy that can't be approved itself is closed by the yes, not asked again" do
    lapsed = copy_of(@agreed, "https://www.acmefission.com/news", ai_source_sha256: "older")
    post admin_record_enrich_decide_path(type: "Organization", id: @company.id, candidate_id: @agreed.id, decision: "approve"), params: { ids: [ @agreed.id, lapsed.id ] }
    assert_equal "Approved.", flash[:notice], flash[:alert]
    assert lapsed.reload.status_confirmed?
    assert_equal "Same as candidate ##{@agreed.id}, approved from another page", lapsed.notes
    assert_equal "human:tosin", lapsed.reviewed_by
  end

  test "one Approve publishes only the page it led with and pages Joy accepts; one Joy or Data Quality questions is closed unpublished (DQ)" do
    questioned = copy_of(@agreed, "https://news.example/a", ai_recommendation: "needs_review")
    turned_down = copy_of(@agreed, "https://news.example/b", dq_recommendation: "reject")
    good = copy_of(@agreed, "https://www.acmefission.com/news")
    ids = [ @agreed, questioned, turned_down, good ].map(&:id)
    post admin_record_enrich_decide_path(type: "Organization", id: @company.id, candidate_id: @agreed.id, decision: "approve"), params: { ids: }
    assert_equal "Approved.", flash[:notice], flash[:alert]
    assert_equal %w[merged confirmed confirmed merged], ids.map { |id| Candidate.find(id).status }
    assert_equal [ @agreed.source_id, good.source_id ].sort, @company.evidence.pluck(:source_id).sort
  end

  test "Approve all leaves out a fact Data Quality said no to on any page, also when Joy or Data Quality changed since the page loaded (DQ, Copilot)" do
    @company.update_columns(verification_status: "pending", verified_by: nil)
    VerificationEvent.correct_history { VerificationEvent.where(subject: @company).delete_all }
    copy = copy_of(@agreed, "https://www.acmefission.com/news")
    ids = [ @agreed.id, copy.id ].sort
    [ { dq_recommendation: "reject" }, { ai_recommendation: "needs_review", status: "needs_review" } ].each do |change|
      copy.update_columns(dq_recommendation: nil, ai_recommendation: "recommend_publish", status: "matched")
      copy.update_columns(change)
      get enrich_path
      assert_select "button", text: /Approve all Joy agrees with/, count: 0
      # Loaded before the change; the second time, before the copy was there at all.
      [ ids, [ @agreed.id ] ].each do |shown|
        post admin_record_enrich_agreed_path(type: "Organization", id: @company.id), params: { ids: shown, shown: Admin::CandidatesController.fingerprint(shown) }
        assert_match "questions one of its pages now", flash[:alert]
        assert_nil flash[:notice]
        assert_equal "matched", @agreed.reload.status
        assert_includes %w[matched needs_review], copy.reload.status
      end
    end
  end

  test "a finding decided or read again since the page loaded gets a message, not an error, and its copies stay open (Copilot)" do
    copy = copy_of(@agreed, "https://www.acmefission.com/news")
    approve = -> { post admin_record_enrich_decide_path(type: "Organization", id: @company.id, candidate_id: @agreed.id, decision: "approve"), params: { ids: [ @agreed.id, copy.id ] } }
    @agreed.update_columns(status: "rejected")
    approve.call
    assert_match "it was decided already", flash[:alert]
    @agreed.destroy!
    approve.call
    assert_redirected_to enrich_path
    assert_match "its page was read again", flash[:alert]
    assert copy.reload.status_matched?
  end

  test "Approve all counts a fact once and settles its copies; a copy Joy questions keeps the fact out of it" do
    @company.update_columns(verification_status: "pending", verified_by: nil)
    VerificationEvent.correct_history { VerificationEvent.where(subject: @company).delete_all }
    copy = copy_of(@agreed, "https://www.acmefission.com/news")
    ids = [ @agreed.id, copy.id ].sort
    get enrich_path
    assert_select "button", /Approve all Joy agrees with \(1\)/
    copy.update_columns(ai_recommendation: "needs_review", status: "needs_review")
    get enrich_path
    assert_select "button", text: /Approve all Joy agrees with/, count: 0
    copy.update_columns(ai_recommendation: "recommend_publish", status: "matched")

    post admin_record_enrich_agreed_path(type: "Organization", id: @company.id), params: { ids:, shown: Admin::CandidatesController.fingerprint(ids) }
    assert_equal "Approved 1 finding.", flash[:notice], flash[:alert]
    assert_nil flash[:alert]
    assert_equal %w[merged merged], [ @agreed, copy ].map { |claim| claim.reload.status }
  end

  test "a role decided by a person after the page loaded isn't approved again by Approve all" do
    role = Role.first || Role.create!(key: "reactor_developer", name: "Reactor developer")
    link = OrganizationRole.create!(organization: @company, role:, verification_status: "pending")
    claim = Candidate.create!(source: @page, crawl_run: @agreed.crawl_run, kind: "organization_role", quote: "Acme Fission is headquartered in Austin.",
      payload: { "organization" => { "name" => @company.name }, "role" => role.key }, status: "matched", subject_type: "OrganizationRole",
      subject_id: link.id, ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
    link.update_columns(verification_status: "rejected", verified_by: "human:tosin")
    ids = [ claim.id ]
    post admin_record_enrich_agreed_path(type: "Organization", id: @company.id), params: { ids:, shown: Admin::CandidatesController.fingerprint(ids) }
    assert_not_equal "verified", link.reload.verification_status
  end

  test "two findings sharing one field aren't both approved; a 'no longer listed' flag stays in Checks" do
    @company.update_columns(verification_status: "pending", verified_by: nil)
    sec = Candidate.create!(source: @page, crawl_run: @agreed.crawl_run, kind: "organization", quote: "Acme Fission is headquartered in Austin.",
      payload: { "name" => "Acme Fission", "hq_city" => "Round Rock", "hq_state" => "TX" }, status: "matched", subject_type: "Organization",
      subject_id: @company.id, ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
    ids = [ @agreed.id, sec.id ].sort
    post admin_record_enrich_agreed_path(type: "Organization", id: @company.id), params: { ids:, shown: Admin::CandidatesController.fingerprint(ids) }
    assert_equal "Approved 1 finding.", flash[:notice]
    assert_match "another finding for the same field", flash[:alert]

    @unsure.update_columns(review_origin: "dropped")
    get enrich_path
    assert_select "#finding-#{@unsure.id}", 0
  end

  test "a company read only through its SEC record says so, and says when that record couldn't be read" do
    @company.update_columns(website: nil, sec_cik: "0001849056", enrich_requested_at: 10.minutes.ago, enriched_at: 5.minutes.ago)
    Source.create!(url: "https://data.sec.gov/submissions/CIK0001849056.json?enrich=1", source_kind: "company_pages", crawl_status: "blocked", status_reason: "HTTP 503")
    get enrich_path
    assert_select ".nd-panel", /Its SEC record couldn't be read: HTTP 503/
    assert_select ".nd-panel a[href='']", 0
  end

  test "its page already saved as a source can be read again; a retry after a failed extraction keeps that request's findings" do
    Source.create!(url: @company.website, source_kind: "company_pages", crawl_status: "ok")
    @company.update_columns(enrich_requested_at: 10.minutes.ago, enriched_at: 9.minutes.ago, enrich_requested_by: "owner")
    requested = @company.enrich_requested_at
    CrawlRun.create!(stage: "extract", source_kind: "company_pages", status: "failed", error: "x", started_at: 8.minutes.ago)
    assert_enqueued_with(job: DataQuality::RunJob) { post enrich_path }
    @company.reload
    assert_in_delta requested, @company.enrich_requested_at, 1, "the same request, resumed"
    assert_nil @company.enriched_at
  end

  test "a stored website that isn't http or https shows as plain text, never a link" do
    @company.update_columns(website: "javascript:alert(1)")
    get enrich_path
    assert_select "a[href^='javascript']", 0
  end

  test "a deal reads with the other company and its terms" do
    deal = Candidate.create!(source: @agreed.source, crawl_run: @agreed.crawl_run, kind: "deal_term",
      quote: "Acme Fission signed a power purchase agreement with Big Data Co for 500 MW on March 3, 2026.",
      payload: { "link_type" => "Relationship", "from_organization" => { "name" => "Acme Fission" }, "to_organization" => { "name" => "Big Data Co" },
        "relationship_type" => "offtake_with", "term_type" => "offtake", "agreement" => "ppa", "status" => "announced", "external_id" => "x",
        "capacity_mw" => "500.0", "signed_on" => "2026-03-03" }, status: "new", ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
    get enrich_path
    assert_select "#finding-#{deal.id} .type-body-strong", "Deal with Big Data Co: Power purchase agreement, 500 MW, signed 3 Mar 2026"
  end
end
