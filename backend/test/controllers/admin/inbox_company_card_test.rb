require "test_helper"

# One card per pending company in Today (#1065): every claim on it, one pick per field, Create or No.
class Admin::InboxCompanyCardTest < ActionDispatch::IntegrationTest
  setup do
    sign_in_as users(:admin)
    @run = CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 2.days.ago)
    # Each source kind has been read before, so nothing here is its first batch (which Data Quality reads first).
    %w[news company_pages].each do |kind|
      old = CrawlRun.create!(source_kind: kind, stage: "crawl", status: "succeeded", started_at: 3.days.ago)
      Candidate.create!(source: page("https://old.test/#{kind}", kind), crawl_run: old, kind: "organization", payload: { "name" => "x" }, quote: "q", status: "rejected")
    end
    @run = CrawlRun.create!(source_kind: "dummy", stage: "crawl", status: "succeeded", started_at: 1.day.ago)
    @company = give_sourced_role(Organization.create!(name: "SpaceNukes", verification_status: "pending"))
    @news = claim("https://news.test/story", "news", { "legal_name" => "Space Nuclear Power Corp Inc", "hq_city" => "Santa Fe", "hq_state" => "NM" }, proposed_subject: true)
    @site = claim("https://spacenukes.test/about", "company_pages", { "legal_name" => "Space Nuclear Power Corp.", "website" => "https://spacenukes.test" })
    @other = claim("https://other.test/list", "news", { "legal_name" => "SpaceNukes Inc" })
    role = OrganizationRole.create!(organization: @company, role: Role.create!(key: "card_role", name: "Fuel supplier"), verification_status: "pending")
    @role = Candidate.create!(source: page("https://spacenukes.test/fuel", "company_pages"), crawl_run: @run, kind: "organization_role",
      payload: { "organization" => { "name" => "SpaceNukes" }, "role" => "card_role" }, quote: "We supply fuel.", status: "matched",
      subject: role, ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
  end

  def page(url, kind) = Source.create!(url:, source_kind: kind, crawl_status: "ok", content_sha256: "sha", content_text: "q We supply fuel.")

  def claim(url, kind, payload, **options)
    says_nuclear_work Candidate.create!(source: page(url, kind), crawl_run: @run, kind: "organization", payload: { "name" => "SpaceNukes", **payload },
      quote: "q", status: "matched", subject: @company, ai_recommendation: "recommend_publish", ai_source_sha256: "sha", **options)
  end

  def card = CompanyCard.find(@company.id)
  def create(**params) = post(admin_inbox_decide_company_path(@company.id, "yes"), params: { shown: card.fingerprint, **params })

  test "a pending company is one card: its claims in one place, one choice picked by source, no rows of its own" do
    get admin_inbox_path
    assert_response :success
    assert_select "li.nd-co", 1
    assert_select "#inbox-item-#{@news.id}.nd-co h3", "SpaceNukes"
    [ @site, @other, @role ].each { |claim| assert_select "#inbox-item-#{claim.id}", 0 }
    assert_select ".nd-co__head", /news\.test.*spacenukes\.test/m
    assert_select "input[type=radio][name='pick[legal_name]']", 4 # three spellings and "None of these"
    picked = css_select("input[name='pick[legal_name]'][checked]").map { |input| input["value"] }
    assert_equal [ card.rows.find { |row| row.field == "legal_name" }.picked ], picked
    assert_equal "Space Nuclear Power Corp.", card.rows.find { |row| row.field == "legal_name" }.choices.first.value, "the company's own site before news"
    assert_select "li.nd-co input[name='selected[]']", 0
    assert_select "li.nd-co button", "Create"
    assert_select "li.nd-co button", "No"
    assert_equal 1 + OwnerInbox.new.records.size, OwnerInbox.new.size, "the company counts once"
    assert_not OwnerInbox.new.checked.any? { |entry| entry.item.candidate_id == @news.id }, "Yes to all leaves cards alone"
  end

  test "Create writes the picked and corrected values, and closes what wasn't picked" do
    spelling = card.rows.find { |row| row.field == "legal_name" }.choices.find { |choice| choice.value == "SpaceNukes Inc" }.key
    create pick: { legal_name: spelling }, edit: { hq: "Albuquerque, NM", description: "Builds small reactors for space." }
    assert_nil flash[:alert]
    @company.reload
    assert_equal "verified", @company.verification_status
    assert_equal "SpaceNukes Inc", @company.legal_name
    assert_equal [ "Albuquerque", "NM" ], [ @company.hq_city, @company.hq_state ]
    assert_equal "Builds small reactors for space.", @company.description
    assert_equal "https://spacenukes.test", @company.website
    assert_equal %w[merged merged merged merged], [ @news, @site, @other, @role ].map { |c| c.reload.status }.tap { |s| s }
    assert_equal "verified", @role.subject.reload.verification_status
    assert_empty Candidate.where(status: DataQuality::Recommendations::OPEN, subject: @company)
  end

  test "a value left out isn't written: its claim closes when nothing else on it was picked" do
    create drop: [ "role:card_role" ], edit: { website: "" }
    assert_nil flash[:alert]
    @company.reload
    assert_equal "Space Nuclear Power Corp.", @company.legal_name
    assert_nil @company.website
    assert_equal "rejected", @role.reload.status
    assert_equal CompanyCard::LEFT_OUT, @role.notes
    assert_equal "rejected", @other.reload.status, "only a spelling he didn't pick"
    assert_equal "merged", @news.reload.status, "its HQ was kept"
    assert_equal "Santa Fe", @company.hq_city
    assert_not_equal "rejected", @company.verification_status
  end

  test "No closes every claim on the card, and the company doesn't come back" do
    post admin_inbox_decide_company_path(@company.id, "no"), params: { shown: card.fingerprint }
    assert_nil flash[:alert]
    assert_equal %w[rejected rejected rejected rejected], [ @news, @site, @other, @role ].map { |c| c.reload.status }
    # The pending record it proposed is retired with them, so there's no Undo: the same as a No on a row.
    assert_equal "rejected", @company.reload.verification_status
    assert_nil flash[:undo]
    assert_equal "Said no. It's kept in Leads.", flash[:notice]
    get admin_inbox_path
    assert_select "li.nd-co", 0
  end

  test "nothing is done when the card changed since it was shown" do
    shown = card.fingerprint
    claim("https://late.test/page", "news", { "website" => "https://late.test" })
    post admin_inbox_decide_company_path(@company.id, "yes"), params: { shown: }
    assert_match "changed since", flash[:alert]
    assert_equal "pending", @company.reload.verification_status
    assert_equal "matched", @news.reload.status
  end

  test "an HQ typed without a state changes nothing and says what to write" do
    create edit: { hq: "Albuquerque" }
    assert_match "City, ST", flash[:alert]
    assert_equal "pending", @company.reload.verification_status
    assert_equal "matched", @news.reload.status
  end

  test "Data Quality's no on a value leaves it unpicked, and says why" do
    @site.update_columns(dq_recommendation: "reject", dq_reason: "Not their site", dq_payload_sha256: "x")
    get admin_inbox_path
    assert_select "li.nd-co", /Data Quality says no: Not their site/
    assert_equal "Space Nuclear Power Corp Inc", card.rows.find { |row| row.field == "legal_name" }.choices.first.value
    create
    assert_nil @company.reload.website
  end

  def say_no(claim, reason = "Wrong company") = claim.update_columns(dq_recommendation: "reject", dq_reason: reason, dq_payload_sha256: "x")

  test "Create publishes no claim Data Quality said no to, or the checker contradicted, when others back the value" do
    same = claim("https://same.test/page", "news", { "website" => "https://spacenukes.test", "aliases" => [ "Wrong Alias" ] })
    contradicted = claim("https://else.test/page", "news", { "legal_name" => "Space Nuclear Power Corp." })
    contradicted.update_columns(ai_recommendation: "needs_review", ai_reason: "#{DataQuality::Verifiers::Agent::CONTRADICTS}: another firm")
    assert DataQuality::Review.contradicted?(contradicted.reload)
    say_no(same)
    create
    assert_nil flash[:alert]
    assert_equal [ "rejected", CompanyCard::LEFT_OUT ], [ same.reload.status, same.notes ]
    assert_equal "rejected", contradicted.reload.status
    assert_equal "merged", @site.reload.status
    assert_equal "https://spacenukes.test", @company.reload.website
    assert_not_includes @company.aliases.to_a, "Wrong Alias"
  end

  def checker_disagrees(claim, at: 2.hours.ago)
    claim.update_columns(ai_recommendation: "needs_review", ai_reason: "#{DataQuality::Verifiers::Agent::CONTRADICTS}: only tests metals", ai_checked_at: at)
  end

  def say_yes(claim, reason = "Its page names reactor services", at: 1.hour.ago)
    claim.update_columns(dq_recommendation: "approve", dq_reason: reason, dq_at: at, dq_payload_sha256: DataQuality::Recommendations.digest(claim.reload))
  end

  test "Data Quality's yes after the checker's no keeps a role on the card, with both said, and Create publishes it" do
    checker_disagrees(@role)
    get admin_inbox_path
    assert_select "input[name='drop[]'][value='role:card_role'][checked]", 1, "the checker alone still leaves it out"

    say_yes(@role)
    get admin_inbox_path
    assert_select "input[name='drop[]'][value='role:card_role']", 1
    assert_select "input[name='drop[]'][value='role:card_role'][checked]", 0
    assert_select "li.nd-co", /The checker found a different value: .*only tests metals/
    assert_select "li.nd-co", /Data Quality checked it and says yes: Its page names reactor services/
    create
    assert_nil flash[:alert]
    assert_equal "merged", @role.reload.status
    assert @role.subject.reload.verified?
  end

  test "Data Quality's yes doesn't settle a checker's no it hadn't read, or without a reason, or for a claim changed since" do
    checker_disagrees(@role, at: 1.minute.ago)
    say_yes(@role)
    assert card.doubt(@role.reload), "the checker answered later"
    checker_disagrees(@role)
    say_yes(@role, nil)
    assert card.doubt(@role.reload), "no reason"
    say_yes(@role)
    assert_nil card.doubt(@role.reload)
    @role.update_columns(dq_payload_sha256: "x")
    assert card.doubt(@role.reload), "not what it looked at"
    say_no(@role)
    assert_match "Data Quality says no", card.doubt(@role.reload)
  end

  test "a checker's answer newer than the page, in the same words, makes the card stale" do
    checker_disagrees(@role)
    say_yes(@role)
    shown = card.fingerprint
    @role.update_columns(ai_checked_at: 1.minute.ago)
    post admin_inbox_decide_company_path(@company.id, "yes"), params: { shown: }
    assert flash[:alert].present?
    assert @company.reload.pending?
    assert_equal "matched", @role.reload.status
  end

  test "both reasons show for an overruled claim behind another page's quote; one that only names the company stays out" do
    second = claim("https://spacenukes.test/contact", "company_pages", { "website" => "https://spacenukes.test" })
    named = claim("https://names.test/page", "news", { "name" => "Space Nukes Group" })
    { second => "Its contact page", named => "Its trading name" }.each do |each_claim, reason|
      checker_disagrees(each_claim)
      say_yes(each_claim, reason)
    end
    assert_equal @site, card.rows.find { |r| r.field == "website" }.choices.first.claim, "the other page is quoted"
    get admin_inbox_path
    assert_select "li.nd-co p", text: "Data Quality checked it and says yes: Its contact page", count: 1
    assert card.doubt(named.reload), "it has no row to say why on"
    create
    assert_nil flash[:alert]
    assert_equal %w[merged rejected], [ second.reload.status, named.reload.status ]
    assert_not_includes @company.reload.aliases.pluck(:alias), "Space Nukes Group"
  end

  test "a text value Data Quality said yes to is picked over the checker's no, with both said" do
    checker_disagrees(@site)
    say_yes(@site, "Its own site")
    row = card.rows.find { |r| r.field == "website" }
    assert_equal row.choices.first.key, row.picked
    get admin_inbox_path
    assert_select "li.nd-co", /Data Quality checked it and says yes: Its own site/
    create
    assert_equal "https://spacenukes.test", @company.reload.website
  end

  test "a doubted claim that alone backs a value he picked is written, having been shown with its doubt" do
    say_no(@other, "Looks like a list")
    spelling = card.rows.find { |row| row.field == "legal_name" }.choices.find { |choice| choice.value == "SpaceNukes Inc" }.key
    get admin_inbox_path
    assert_select "li.nd-co", /Data Quality says no: Looks like a list/
    create pick: { legal_name: spelling }
    assert_nil flash[:alert]
    assert_equal "merged", @other.reload.status
    assert_equal "SpaceNukes Inc", @company.reload.legal_name
  end

  test "a doubted claim ranked first doesn't unpick a value a good page also states" do
    filing = claim("https://www.sec.gov/filing", "sec_edgar", { "legal_name" => "Space Nuclear Power Corp." })
    say_no(filing)
    row = card.rows.find { |r| r.field == "legal_name" }
    choice = row.choices.find { |c| c.value == "Space Nuclear Power Corp." }
    assert_equal @site, choice.claim, "the quote shown is the undoubted one"
    assert_equal choice.key, row.picked
  end

  test "two ruled rows next to each other have one rule between them" do
    [ "card_role_two", "card_tech", "card_tech_two" ].each do |key|
      field = key.include?("tech") ? "technology" : "role"
      model = field == "role" ? Role : Technology
      join = "Organization#{field.classify}".constantize.create!(organization: @company, field.to_sym => model.create!(key:, name: key.humanize), verification_status: "pending")
      Candidate.create!(source: page("https://spacenukes.test/#{key}", "company_pages"), crawl_run: @run, kind: "organization_#{field}",
        payload: { "organization" => { "name" => "SpaceNukes" }, field => key }, quote: "We supply fuel.", status: "matched", subject: join, ai_recommendation: "recommend_publish", ai_source_sha256: "sha")
    end
    get admin_inbox_path
    assert_select "li.nd-co .nd-facts__gap", minimum: 1
    assert_select "li.nd-co .nd-facts__gap + .nd-facts__gap", 0
  end

  # Infra and PM on #1070: page text held for a whole request is what ran the server out of memory on 1 Dec.
  test "Today holds no page text for its cards, field claims included" do
    3.times do |n|
      claim("https://field#{n}.test/page", "company_pages", { "description" => "Builds reactors #{n}", "field_of" => @news.id })
    end
    cards = OwnerInbox.new.cards
    shown = cards.values.flat_map(&:claims)
    assert_equal 3, shown.count { |c| c.payload["field_of"] }, "the field claims are on the card, checked against their pages"
    held = shown.map(&:source).select { |source| source.has_attribute?(:content_text) || source.instance_variable_defined?(:@content_text) }
    assert_empty held.map(&:url)

    sql = []
    capture = ->(*, payload) { sql << payload[:sql] unless payload[:cached] }
    ActiveSupport::Notifications.subscribed(capture, "sql.active_record") { get admin_inbox_path }
    assert_response :success
    single = sql.grep(/\ASELECT "sources"\."content_text" FROM "sources"/)
    assert_empty single, "a page's text is never read on its own, then kept"
  end

  # Copilot on #1070.
  def assert_untouched
    assert_equal "pending", @company.reload.verification_status
    assert_equal %w[matched matched matched matched], [ @news, @site, @other, @role ].map { |c| c.reload.status }
  end

  test "No that fails partway closes nothing" do
    shown = card.fingerprint
    real = DataQuality::Review.method(:reject)
    DataQuality::Review.define_singleton_method(:reject) do |ids, **options|
      real.call(ids.first(1), **options) + [ DataQuality::Review::Result.new(candidate_id: ids.last, ref: nil, errors: [ "busy" ]) ]
    end
    begin
      post admin_inbox_decide_company_path(@company.id, "no"), params: { shown: }
    ensure
      DataQuality::Review.define_singleton_method(:reject, real)
    end
    assert_match "Not done", flash[:alert]
    assert_untouched
  end

  test "No does nothing when a claim not yet shown has arrived, or the checker changed its mind" do
    shown = card.fingerprint
    held = claim("https://late.test/field", "company_pages", { "description" => "Unchecked", "field_of" => @news.id }, ai_recommendation: nil)
    post admin_inbox_decide_company_path(@company.id, "no"), params: { shown: }
    assert_match "changed since", flash[:alert]
    assert_untouched
    held.destroy!
    shown = card.fingerprint
    @site.update_columns(ai_recommendation: "needs_review", ai_reason: "#{DataQuality::Verifiers::Agent::CONTRADICTS}: another firm")
    create_with(shown)
    assert_match "changed since", flash[:alert]
    assert_untouched
  end

  def create_with(shown, **params) = post(admin_inbox_decide_company_path(@company.id, "yes"), params: { shown:, **params })

  test "the description and the short description are separate facts" do
    claim("https://spacenukes.test/short", "company_pages", { "short_description" => "Small space reactors" })
    claim("https://spacenukes.test/long", "company_pages", { "description" => "Designs fission reactors for spacecraft." })
    assert_equal %w[description short_description], card.rows.map(&:field) & %w[description short_description]
    create edit: { description: "Designs reactors for the Moon and Mars." }
    assert_nil flash[:alert]
    assert_equal "Designs reactors for the Moon and Mars.", @company.reload.description
    assert_equal "Small space reactors", @company.short_description
  end

  test "a ticker and its exchange are picked, left out and corrected together" do
    first = claim("https://spacenukes.test/ir", "company_pages", { "ticker" => "ABC", "exchange" => "NYSE" })
    claim("https://news.test/ir", "news", { "ticker" => "XYZ", "exchange" => "NASDAQ" })
    row = card.rows.find { |r| r.field == "ticker" }
    assert_equal [ "NYSE: ABC", "NASDAQ: XYZ" ], row.choices.map(&:value)
    create pick: { ticker: row.choices.last.key }
    assert_nil flash[:alert]
    assert_equal %w[XYZ NASDAQ], [ @company.reload.ticker, @company.exchange ]
    assert_equal "rejected", first.reload.status, "nothing left on it, so its exchange isn't written either"
  end

  test "None of these leaves no exchange behind, and a typed ticker needs one" do
    claim("https://spacenukes.test/ir", "company_pages", { "ticker" => "ABC", "exchange" => "NYSE" })
    claim("https://news.test/ir", "news", { "ticker" => "XYZ", "exchange" => "NASDAQ" })
    create pick: { ticker: CompanyCard::NONE }
    assert_nil flash[:alert]
    assert_equal [ nil, nil ], [ @company.reload.ticker, @company.exchange ]
  end

  test "a typed ticker without its exchange changes nothing" do
    claim("https://spacenukes.test/ir", "company_pages", { "ticker" => "ABC", "exchange" => "NYSE" })
    create edit: { ticker: "ABD" }
    assert_match "EXCHANGE: TICKER", flash[:alert]
    assert_equal "pending", @company.reload.verification_status
  end

  test "bulk select can't create a company past its card" do
    DataQuality::Recommendations.record("#{@news.id} approve: named on its own page", by: "human:dq")
    assert OwnerInbox.judged?(@news.reload), "checked, so only the card keeps it out of a bulk Yes"
    post admin_inbox_decide_selected_path, params: { decision: "yes", selected: [ "claim:#{@news.id}" ] }
    assert_untouched
  end

  test "a name saved empty creates nothing" do
    create edit: { name: "" }
    assert_match "name", flash[:alert]
    assert_untouched
  end

  test "leaving the website out clears the domain that came from it" do
    @company.update!(website: "https://wrong.test", domain: "wrong.test")
    create edit: { website: "" }
    assert_nil flash[:alert]
    assert_equal [ nil, nil ], [ @company.reload.website, @company.domain ]
  end

  test "a doubted claim's state isn't lent to a good claim's city" do
    @news.update!(payload: @news.payload.except("hq_city", "hq_state"))
    city = claim("https://spacenukes.test/city", "company_pages", { "hq_city" => "Austin" })
    state = claim("https://news.test/state", "news", { "hq_state" => "TX" })
    say_no(state)
    row = card.rows.find { |r| r.field == "hq" }
    assert_equal "Austin", row.choices.find { |c| c.key == row.picked }.value
    create
    assert_nil flash[:alert]
    assert_equal [ "Austin", nil ], [ @company.reload.hq_city, @company.hq_state ]
    assert_equal %w[merged rejected], [ city.reload.status, state.reload.status ]
  end

  test "a card whose only open claims are unchecked fields isn't there to decide" do
    claim("https://late.test/field", "company_pages", { "description" => "Unchecked", "field_of" => @news.id }, ai_recommendation: nil)
    [ @news, @site, @other, @role ].each { |c| c.update!(status: "rejected") }
    assert_nil card
    post admin_inbox_decide_company_path(@company.id, "yes"), params: { shown: "old" }
    assert_redirected_to admin_inbox_path
    assert_match "isn't waiting", flash[:alert]
  end

  test "deciding a card holds no page text for its field claims either" do
    claim("https://field.test/page", "company_pages", { "description" => "Builds reactors", "field_of" => @news.id })
    held = card.claims.map(&:source).select { |source| source.has_attribute?(:content_text) || source.instance_variable_defined?(:@content_text) }
    assert_equal 1, card.claims.count { |c| c.payload["field_of"] }
    assert_empty held.map(&:url)
  end

  # Infra on #1070: such a field claim is a row of its own, and must not become a card with nothing on it.
  test "Today still loads when a company's only open claim is a field claim that isn't ready" do
    field = claim("https://late.test/field", "company_pages", { "description" => "Unchecked", "field_of" => @news.id }, ai_recommendation: nil)
    # The proposing claim is decided, not turned down: a No would hide the company's other claims.
    @news.update!(status: "merged")
    [ @site, @other, @role ].each { |c| c.update!(status: "rejected") }
    DataQuality::Recommendations.record("#{field.id} approve: seen on their site", by: "human:dq")
    assert_includes OwnerInbox.new.sections.values.flatten.map { |e| e.item.candidate_id }, field.id, "it has a row"
    get admin_inbox_path
    assert_response :success
    assert_select "li.nd-co", 0
    assert_select "#inbox-item-#{field.id}", 1
  end

  test "every fact a claim would write has its own row and one pick, never the last claim's" do
    first = claim("https://spacenukes.test/facts", "company_pages", { "founded_year" => 2019, "country_code" => "US" })
    later = claim("https://news.test/facts", "news", { "founded_year" => 2021 })
    row = card.rows.find { |r| r.field == "founded_year" }
    assert_equal %w[2019 2021], row.choices.map(&:value)
    assert_includes card.rows.map(&:field), "country_code"
    create
    assert_nil flash[:alert]
    assert_equal [ 2019, "US" ], [ @company.reload.founded_year, @company.country_code ]
    assert_equal %w[merged rejected], [ first.reload.status, later.reload.status ]
  end

  test "a typed year or country that isn't one changes nothing" do
    claim("https://spacenukes.test/facts", "company_pages", { "founded_year" => 2019 })
    create edit: { founded_year: "last year" }
    assert_match "four digits", flash[:alert]
    assert_equal "pending", @company.reload.verification_status
  end

  # Tosin, 27 Dec: a description that doesn't say the nuclear work never reaches him, by its claim or by the record it filled.
  test "a held description isn't on the card, nor written by Create; the rest of the company still is" do
    @company.update!(description: "Makes software for crews.")
    held = claim("https://spacenukes.test/crews", "company_pages", { "description" => "Makes software for crews." })
    held.update_columns(nuclear_work: DataQuality::NuclearWork.result(held, words: false))
    assert_not_includes card.claims.map(&:id), held.id
    assert_empty card.rows.find { |row| row.field == "description" }&.choices.to_a
    held.update!(status: "rejected")
    assert_empty card.rows.find { |row| row.field == "description" }&.choices.to_a, "still off the card once its claim is turned down"
    held.update!(status: "matched")
    get admin_inbox_path
    assert_select "li.nd-co", { text: /Makes software for crews/, count: 0 }
    assert_select "li.nd-co button", "Create"
    create
    assert_nil flash[:alert]
    assert_nil @company.reload.description
    assert held.reload.status_matched?
  end

  test "a shown field that stops being ready makes the card stale" do
    field = claim("https://field.test/page", "company_pages", { "description" => "Builds reactors", "field_of" => @news.id })
    shown = card.fingerprint
    field.source.update!(content_text: "something else", content_sha256: "new")
    create_with(shown)
    assert_match "changed since", flash[:alert]
    assert_equal "pending", @company.reload.verification_status
  end

  # Design on #1070: a status is one of three words, so it is left out, never typed.
  test "a status shows in words and Wrong leaves it out" do
    stated = claim("https://spacenukes.test/status", "company_pages", { "status" => "defunct" })
    get admin_inbox_path
    assert_select "li.nd-co .nd-facts__list .nd-facts__value", text: "Defunct"
    assert_select "li.nd-co .nd-facts__list input[name='drop[]'][value^='status:']:not([checked])", 1
    assert_select "li.nd-co [name='edit[status]']", 0
    key = card.rows.find { |r| r.field == "status" }.choices.first.key
    create drop: [ "status:#{key}" ]
    assert_nil flash[:alert]
    assert_equal [ "verified", "active" ], [ @company.reload.verification_status, @company.status ]
    assert_equal "rejected", stated.reload.status
  end

  test "disputed statuses keep radios, and None of these keeps the record's" do
    claim("https://spacenukes.test/status", "company_pages", { "status" => "defunct" })
    claim("https://news.test/status", "news", { "status" => "acquired" })
    get admin_inbox_path
    assert_select "li.nd-co .nd-choice .nd-facts__value", text: "Defunct"
    assert_select "li.nd-co .nd-choice .nd-facts__value", text: "Acquired"
    create pick: { status: "none" }
    assert_nil flash[:alert]
    assert_equal "active", @company.reload.status
  end

  test "an EIA owner quote reads as labelled fields; one that doesn't fit the columns shows as it is" do
    helper = Class.new { include AdminHelper, ActionView::Helpers::NumberHelper }.new
    owners = Source.new(source_kind: "eia_owners", url: "https://www.eia.gov/electricity/data/eia860/xls/eia8602025.zip")
    quote = %(6045,St Lucie,FL,2,1080,J,6567,Owner Co,0.14895)
    fields = helper.eia_owner_fields(Candidate.new(source: owners, quote:)).to_h
    assert_equal "St Lucie, FL (EIA plant 6045)", fields["Plant"]
    assert_equal "2 · 1,080 MW", fields["Unit"]
    assert_equal "Owner Co (EIA utility 6567)", fields["Owner"]
    assert_equal "14.9%", fields["Share"]
    assert_equal "Jointly owned", fields["Ownership"]
    sole = helper.eia_owner_fields(Candidate.new(source: owners, quote: %(6045,St Lucie,FL,1,1080,S,6567,Owner Co,))).to_h
    assert_equal "100% (sole owner)", sole["Share"]
    two = helper.eia_owner_fields(Candidate.new(source: owners, quote: "1,P,TX,1,1205.1,J,2,O,0.6151\n1,P,TX,2,1205.1,J,2,O,0.6151"))
    assert_equal [ "1 · 1,205.1 MW · 61.51%", "2 · 1,205.1 MW · 61.51%" ], two.filter_map { |label, value| value if label == "Unit" }
    assert_nil helper.eia_owner_fields(Candidate.new(source: owners, quote: "1,P,TX"))
    assert_equal "EIA-860, 2025 (owners)", helper.evidence_link_text(owners)
  end
end
