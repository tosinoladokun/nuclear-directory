# Words and small formats the public pages share. The wording follows
# VOICE.md: visitors see "company" and "power plant", never the data model's
# "organization" and "facility". Change a label here and every page follows.
module DirectoryHelper
  # Read left to right: "<from> <verb> <to>", e.g. "Google offtakes from Kairos Power".
  RELATIONSHIP_VERBS = {
    "supplies" => "supplies",
    "invests_in" => "invests in",
    "funds" => "funds",
    "offtake_with" => "offtakes from",
    "subsidiary_of" => "is a subsidiary of",
    "co_owns" => "co-owns"
  }.freeze

  # "<company> <verb> <plant>", e.g. "Westinghouse is the reactor developer for Plant Vogtle".
  FACILITY_RELATIONSHIP_VERBS = {
    "owns" => "owns",
    "operates" => "operates",
    "vendor_for" => "is the reactor developer for",
    "offtakes_from" => "offtakes from"
  }.freeze

  FACILITY_TYPE_LABELS = {
    "power_reactor" => "Power plant",
    "research_reactor" => "Test reactor",
    "fuel_facility" => "Fuel plant",
    "enrichment" => "Enrichment plant",
    "fusion_facility" => "Fusion plant",
    "uranium_mine" => "Uranium mine",
    "mill" => "Uranium mill",
    "other" => "Site"
  }.freeze

  FACILITY_STATUS_LABELS = {
    "operating" => "Operating",
    "not_operating" => "Not operating",
    "under_construction" => "Under construction",
    "planned" => "Planned",
    "shut_down" => "Shut down",
    "decommissioning" => "Being decommissioned"
  }.freeze

  # The chip words on the plants list; "Restart under review" waits for a status of that name in the data.
  STATUS_CHIP_LABELS = FACILITY_STATUS_LABELS.merge("restart_under_review" => "Restart under review", "shut_down" => "Shut down").freeze
  def status_chip_label(key) = STATUS_CHIP_LABELS[key.to_s]

  REACTOR_TYPE_LABELS = {
    "PWR" => "Pressurized water (PWR)", "BWR" => "Boiling water (BWR)", "AP1000" => "Pressurized water (AP1000)",
    "SMR" => "Small modular (SMR)", "HTGR" => "High-temperature gas (HTGR)", "FUSION" => "Fusion"
  }.freeze

  ROLE_LABELS = {
    "fuel" => "Fuel supplier",
    "mining" => "Uranium mining and milling",
    "conversion" => "Uranium conversion",
    "enrichment" => "Enrichment",
    "fabrication" => "Fuel fabrication",
    "fuel_recycling" => "Fuel recycling",
    "reactor_vendor" => "Reactor designer",
    "project_developer" => "Project developer",
    "reactor_services" => "Repair and services",
    "components" => "Component maker",
    "isotopes" => "Isotope producer",
    "waste_decommissioning" => "Waste and decommissioning",
    "utility" => "Utility",
    "operator" => "Plant operator",
    "data_center_offtaker" => "Power buyer",
    "coolant" => "Coolant",
    "regulatory_consultant" => "Regulatory consultant",
    "venture_capital" => "Investor",
    "government_agency" => "Government agency",
    "national_lab" => "National lab",
    "university" => "University",
    "research_organization" => "Research organization",
    "molten_salt" => "Molten salt coolant",
    "water" => "Water coolant",
    "helium" => "Helium coolant",
    "sodium" => "Sodium coolant",
    "lead" => "Lead coolant",
    "heavy_water" => "Heavy water"
  }.freeze

  # Bars filled out of 3, and the word shown beside them.
  CONFIDENCE_LEVELS = [
    [ 0.9, 3, "High" ],
    [ 0.7, 2, "Medium" ],
    [ 0.0, 1, "Low" ]
  ].freeze

  # Public URLs, so views link to pages without knowing the routes.
  def directory_url_for(category: nil, q: nil, **filters)
    companies_path({ category: category&.to_param, q: q.presence }.merge(filters).compact_blank)
  end

  def company_url_for(organization) = company_path(slug: organization.slug)

  # The trail on a company or plant page (#708): [[label, path], ...], the page itself last with no path. A company with no
  # category has Nuclear Directory and itself.
  def page_trail(category, name) = [ [ "Nuclear Directory", root_path ], (category && [ category.name, directory_url_for(category:) ]), [ name, nil ] ].compact

  # "Report a correction", prefilled with what it's about and where it was.
  CORRECTIONS_EMAIL = "hello@nuclear-directory.org".freeze
  def correction_url_for(subject, page: request.path) = new_correction_path(subject:, page:)

  def correction_mailto(subject, page)
    "mailto:#{CORRECTIONS_EMAIL}?" + { subject: "Correction: #{subject}", body: "Page: #{request.base_url}#{page}\n\nWhat should change:\n" }
      .to_query.gsub("+", "%20")
  end

  # The key facts that have something to show; a page with none leaves its Glance panel out, not an empty box.
  def glance_facts(facts) = facts.select { |fact| fact[:value].present? || fact[:list].present? }

  # unit: one of its reactor units, to open the page at that unit's row in the units table (#136).
  def plant_url_for(facility, unit: nil) = plant_path(slug: facility.slug, anchor: ("unit-#{unit.slug}" if unit))
  # A link to a unit's row loads the page in full: after a Turbo visit the browser doesn't mark the row as the target, so it wouldn't be shaded.
  def unit_link_data(unit) = ({ turbo: false } if unit)

  def relationship_verb(type) = RELATIONSHIP_VERBS.fetch(type.to_s)
  # A company page groups its deals under a label that carries the verb, so a
  # row is just the other company (Design, 27 Oct). Key: [type, from this company?].
  DEAL_GROUP_LABELS = {
    [ "funds", false ] => "Funded by", [ "funds", true ] => "Funds",
    [ "invests_in", false ] => "Investors", [ "invests_in", true ] => "Invests in",
    [ "offtake_with", false ] => "Power buyers", [ "offtake_with", true ] => "Buys power from",
    [ "supplies", false ] => "Suppliers", [ "supplies", true ] => "Customers"
  }.freeze
  def deal_group_label(type, from_us) = DEAL_GROUP_LABELS.fetch([ type.to_s, from_us ]) { relationship_verb(type).capitalize }
  def facility_relationship_verb(type) = FACILITY_RELATIONSHIP_VERBS.fetch(type.to_s)
  FACILITY_ROLE_NOUNS = { "owns" => "owner", "operates" => "operator", "vendor_for" => "reactor developer", "offtakes_from" => "offtaker" }.freeze
  def facility_role_noun(type) = FACILITY_ROLE_NOUNS.fetch(type.to_s, type.to_s.humanize.downcase)
  def facility_type_label(type) = FACILITY_TYPE_LABELS[type.to_s]
  def facility_status_label(status) = FACILITY_STATUS_LABELS[status.to_s]

  # The line icon for a kind of site (icons/nd, Design's mapping, #281): by
  # facility type; a power plant by its reactors' types (BWR, PWR, else an
  # advanced design, as is a planned or under-construction one with no
  # PWR or BWR, like Kemmerer); a site being decommissioned as a waste
  # site; anything unknown as a plain plant.
  def site_icon_name(facility_type, reactor_types: [], status: nil)
    return "site-waste" if status.to_s == "decommissioning"

    case facility_type.to_s
    when "power_reactor"
      types = reactor_types.compact_blank.map(&:upcase)
      bwr, pwr = types.any? { |type| type.include?("BWR") }, types.any? { |type| type.match?(/PWR|AP1000/) }
      if bwr && pwr then "site-plant" # mixed: the generic power plant
      elsif bwr then "site-bwr"
      elsif pwr then "site-pwr"
      elsif types.any? || status.to_s.in?(%w[planned under_construction]) then "site-advanced"
      else "site-plant"
      end
    when "research_reactor" then "site-research"
    when "fusion_facility" then "site-fusion"
    when "uranium_mine", "mill" then "site-mine"
    when "enrichment" then "site-enrichment"
    when "fuel_facility" then "site-fuel"
    else "site-plant"
    end
  end

  # A bucket's icon and the class that gives it the bucket's colours.
  def bucket_icon(category, size: 16)
    icon(category.plants ? "site-plant" : "bucket-#{category.key}", set: :nd, size:)
  end

  def bucket_class(category) = ("nd-bucket--#{category.key}" unless category.plants)

  # The tags under a company's summary, each with an icon (Tosin, 27 Oct): a role carries its
  # category's icon and colour ("Fuel supplier" the fuel can), a technology the closest site icon.
  # [{ text:, icon:, bucket: }, ...]
  TECHNOLOGY_ICONS = { "fusion" => "site-fusion", "smr" => "site-advanced", "microreactor" => "site-advanced" }.freeze
  def company_tags(profile)
    roles = profile.shown_roles.map do |link|
      keys = [ link.role.key, link.role.parent&.key ].compact
      bucket = Category.buckets.find { |category| (category.role_keys & keys).any? }
      { text: role_label(link.role), icon: (bucket_icon(bucket, size: 16) if bucket), bucket:, href: tag_href(Tag.for_role(link.role.key)) }
    end
    techs = profile.technologies.map do |link|
      tech = link.technology
      name = TECHNOLOGY_ICONS[tech.key] || TECHNOLOGY_ICONS[tech.parent&.key] || "site-plant"
      { text: tech.name, icon: icon(name, set: :nd, size: 16), bucket: nil, href: tag_href(Tag.for_technology(tech.key)) }
    end
    roles + techs
  end

  # The tags under a category's name on its list: words and an arrow, each opening its own list. No icon, because
  # every one would repeat the category's, already beside the name.
  def category_tags(tags) = Array(tags).map { |tag| { text: tag.short_name, href: tag_href(tag) } }

  # A tag page's own icon square, the one its chip carries on a company: the role's category icon and colour, or the
  # technology's site icon. [icon html, Category or nil]
  def tag_square(tag, size: 24)
    if tag.role_key
      role = Role.find_by(key: tag.role_key)
      keys = [ tag.role_key, role&.parent&.key ].compact
      bucket = Category.buckets.find { |category| (category.role_keys & keys).any? }
      [ (bucket_icon(bucket, size:) if bucket), bucket ]
    else
      tech = Technology.find_by(key: tag.technology_key)
      [ icon(TECHNOLOGY_ICONS[tag.technology_key] || TECHNOLOGY_ICONS[tech&.parent&.key] || "site-plant", set: :nd, size:), nil ]
    end
  end

  # A tag under a company's summary opens that tag's list when there is one (#606). The company holds the tag, so the
  # list is never empty.
  def tag_href(tag) = (companies_path(tag: tag.to_param) if tag)

  # Roles whose parent is shown instead (enrichment under fuel) are left to the caller.
  def role_label(role)
    key = role.respond_to?(:key) ? role.key : role.to_s
    ROLE_LABELS[key] || (role.respond_to?(:name) ? role.name : key.humanize)
  end

  # nil confidence gives nil: show nothing rather than a guess.
  def confidence_level(confidence)
    return if confidence.nil?

    _, bars, word = CONFIDENCE_LEVELS.find { |threshold, *| confidence.to_d >= threshold }
    { bars: bars, word: word }
  end

  # "Kairos Power" => "KP", "X-energy" => "XE", "Westinghouse Electric Company" => "WE".
  def initials(name)
    words = name.to_s.split(/[\s\-]+/).reject { |word| word.casecmp?("the") || word.blank? }
    words.first(2).map { |word| word[0] }.join.upcase
  end

  # "Alameda, CA", "CA" or nil when neither is known.
  def place(city, state)
    [ city.presence, state.presence ].compact.join(", ").presence
  end

  # The company's SEC filings on EDGAR, by CIK: the primary source for a public company, no referral code (#874).
  def edgar_url(cik) = "https://www.sec.gov/cgi-bin/browse-edgar?action=getcompany&CIK=#{cik.to_s.gsub(/\D/, "")}&type=&dateb=&owner=include&count=40"

  # A company's HQ as its own page shows it: only when a source backs the record (CompanyProfile#sourced?), written by
  # #location. nil otherwise, so a row keeps its empty cell. Load :evidence with the companies to avoid a query per row.
  def company_place(company) = (location(company.hq_city, company.hq_state, country: company.country_code) if company.evidence.any?)

  COUNTRY_NAMES = {
    "US" => "United States", "CA" => "Canada", "MX" => "Mexico", "GB" => "United Kingdom", "FR" => "France", "DE" => "Germany",
    "ES" => "Spain", "IT" => "Italy", "NL" => "Netherlands", "BE" => "Belgium", "CH" => "Switzerland", "SE" => "Sweden",
    "FI" => "Finland", "NO" => "Norway", "DK" => "Denmark", "PL" => "Poland", "CZ" => "Czechia", "SK" => "Slovakia",
    "HU" => "Hungary", "RO" => "Romania", "BG" => "Bulgaria", "UA" => "Ukraine", "RU" => "Russia", "TR" => "Turkey",
    "JP" => "Japan", "KR" => "South Korea", "CN" => "China", "TW" => "Taiwan", "IN" => "India", "PK" => "Pakistan",
    "AE" => "United Arab Emirates", "SA" => "Saudi Arabia", "EG" => "Egypt", "ZA" => "South Africa", "AU" => "Australia",
    "ID" => "Indonesia", "AR" => "Argentina", "BR" => "Brazil", "KZ" => "Kazakhstan", "IE" => "Ireland", "AT" => "Austria"
  }.freeze

  # Where something is, written one way everywhere (#558): rows, key facts,
  # search, map labels.
  #   US:            "Bethesda, MD" (the state abbreviated, a full name too)
  #   outside the US: "Courbevoie, France" (the country in full)
  #   a state alone: "Georgia" (in full, never a lone code)
  # Never a street address or ZIP code. nil when nothing is known.
  def location(city, state = nil, country: "US")
    city = city.to_s.squish.presence
    state = state.to_s.squish.presence
    code = country.to_s.strip.presence || "US"
    if code.upcase == "US" || code.casecmp?("United States")
      abbr = LinkCard::US_STATES.key?(state.to_s.upcase) ? state.upcase : LinkCard::US_STATES.find { |_c, full| full.casecmp?(state.to_s) }&.first
      return [ city, abbr || state ].compact.join(", ").presence if city
      return (LinkCard::US_STATES[abbr] || state) if state

      nil
    else
      name = COUNTRY_NAMES[code.upcase] || (TZInfo::Country.get(code.upcase).name if code.match?(/\A[A-Za-z]{2}\z/) && TZInfo::Country.all_codes.include?(code.upcase)) || code
      [ city, name ].compact.join(", ")
    end
  end

  # "Waynesboro, Georgia": the same, with the state's full name, for
  # descriptions people read in search results.
  def full_place(city, state)
    place(city, LinkCard::US_STATES[state.to_s] || state)
  end

  # A plant's <title> (Tosin, 29 Oct), in the words of ownership searches: "Plant Vogtle: owners, operator and
  # deals | Nuclear Directory". Only the sections the page has.
  def plant_title(profile)
    sections = [ ("owners" if profile.current_companies_for("owns").any?), ("operator" if profile.current_companies_for("operates").any?),
      ("deals" if plant_deal_companies(profile).any?) ].compact
    seo_title(profile.name, sections)
  end

  # Power buyers with a signed deal: a framework or MOU isn't a deal (DealStage, DATA.md).
  def plant_deal_companies(profile)
    profile.links.select { |link| link.relationship_type == "offtakes_from" && link.stage.nil? }.map(&:organization).uniq
  end

  # "Name: a, b and c | Nuclear Directory" within SEO_TITLE_LIMIT: first the suffix goes, then the last section,
  # until it fits; a name too long even alone is kept whole.
  SEO_TITLE_LIMIT = 60
  SEO_SUFFIX = " | Nuclear Directory"
  def seo_title(name, sections)
    candidates = sections.size.downto(0).flat_map do |n|
      body = [ name, sections.first(n).to_sentence(last_word_connector: " and ", two_words_connector: " and ").presence ].compact.join(": ")
      [ "#{body}#{SEO_SUFFIX}", body ]
    end
    candidates.find { |title| title.length <= SEO_TITLE_LIMIT } || candidates.last
  end

  # "3 owners, 1 operator, 2 deals" for a meta description: a count only when it is above zero.
  def counted(*pairs) = pairs.filter_map { |count, noun| pluralize(count, noun) if count.to_i.positive? }

  # A list value ("A, B, C", names possibly links) split before its last
  # item, so that item can stay on a line with its source numbers. Only a
  # ", " between items counts, never one inside a name or a link ("Southern
  # Nuclear Operating Co., Inc."). Only a list of two or more linked names
  # counts: a single value with a comma ("Baton Rouge Metropolitan Area, LA")
  # isn't one. Returns [head, last] as HTML, or nil when it isn't a list.
  def split_last_item(value)
    return unless value.html_safe?

    nodes = Nokogiri::HTML::DocumentFragment.parse(value.to_s).children.to_a
    return if nodes.count(&:element?) < 2
    index = nodes.rindex { |node| node.text? && node.text.include?(", ") }
    return unless index

    # A name before the last can still be longer than the column: it may end
    # in "…", so it carries its full name (Tosin's no-wrap rule).
    nodes[0...index].each do |node|
      next unless node.element?

      node["title"] ||= node.text.squish
      node["data-truncate"] = ""
    end
    before, _, after = nodes[index].text.rpartition(", ")
    escape = ->(text) { ERB::Util.html_escape(text).to_str }
    render = ->(list) { list.map { |node| node.text? ? escape.(node.text) : node.to_html }.join }
    head = render.(nodes[0...index]) + escape.(before) + ", "
    last = escape.(after) + render.(nodes[(index + 1)..])
    [ head.html_safe, last.html_safe ] # rubocop:disable Rails/OutputSafety
  end

  UNIT_STATUS_ORDER = %w[operating not_operating under_construction planned shut_down decommissioning].freeze

  # The 32px category square beside a deal's other company (#556): its first
  # category's icon on its tint, else a plain building.
  def company_square(organization, category: nil)
    tag.span(category ? bucket_icon(category) : icon("buildings"), class: [ "nd-catsq", (bucket_class(category) if category) ], aria: { hidden: true })
  end

  # The plant page's one-sentence owner and operator line (#557), from sourced, current owns and operates
  # links only; nothing inferred, never "owner unknown". Each name links to its company. Phones show the first
  # two owners and "and N others" (narrow: true).
  def plant_owner_sentence(profile, narrow: false)
    owners = profile.current_companies_for("owns")
    operators = profile.current_companies_for("operates")
    names = lambda do |orgs, limit = nil|
      shown = limit && orgs.size > limit + 1 ? orgs.first(limit) : orgs
      links = shown.map { |org| link_to(org.name, company_url_for(org), class: "nd-link") }
      links << "#{orgs.size - shown.size} others" if shown.size < orgs.size
      links.size > 1 ? safe_join([ safe_join(links[0..-2], ", "), " and ", links.last ]) : links.first
    end
    # A name that ends in a period ("Arizona Public Service Co.") ends the sentence itself.
    sentence = ->(*parts) { text = safe_join(parts.compact); strip_tags(text).end_with?(".") ? text : safe_join([ text, "." ]) }
    limit = (2 if narrow)
    if owners.one? && operators == owners then sentence.("Owned and operated by ", names.(owners))
    else
      parts = []
      parts << sentence.("Owned by ", names.(owners, limit)) if owners.any?
      parts << sentence.("Operated by ", names.(operators, limit), (", a different company" if owners.any? && (operators & owners).empty?)) if operators.any?
      safe_join(parts, " ") if parts.any?
    end
  end

  PLANT_VERBS = { "owns" => "owns", "operates" => "operates", "vendor_for" => "is the reactor developer", "offtakes_from" => "buys power" }.freeze
  def plant_verb(type) = PLANT_VERBS.fetch(type.to_s)

  # How a company name fits its column (#558): 15px up to `full` characters, then 13px, then its
  # short name if it has one; an ellipsis (with the full name in title) is the last resort.
  # A deal row's name column is 240px; a list's is 300px, so every name in a list but the
  # rare longest keeps one size (Tosin, 28 Oct). [text, small?]
  LINE_NAME_FULL = 26
  LINE_NAME_SMALL = 31
  # An owner row with no units beside any name: 360px at 15px (components.css, nd-crow__full).
  OWNER_NAME_FULL = 42
  # A row on a 320px phone: 141px at 15px. A longer name shows its short one below 375px.
  PHONE_NAME_FULL = 18
  LIST_NAME_FULL = 33
  LIST_NAME_SMALL = 38
  def line_name(name, short_name = nil, full: LINE_NAME_FULL, small: LINE_NAME_SMALL)
    return [ name, false ] if name.length <= full
    return [ name, true ] if name.length <= small
    return [ short_name, true ] if short_name.present? && short_name.length <= small

    [ name, true ]
  end

  STATUS_MARKS = {
    "operating" => "filled", "not_operating" => "open", "shut_down" => "open", "decommissioning" => "open",
    "restart_under_review" => "dashed", "under_construction" => "half", "planned" => "dotted"
  }.freeze

  # The mark class for a status (#558): the word always shows beside it.
  def status_mark_kind(status) = STATUS_MARKS.fetch(status.to_s, "open")

  # A plant's units by status, operating first, leaving out statuses no
  # unit has (PM, 16 Oct): "4 operating units", "2 operating units,
  # 1 being decommissioned", "1 unit, not operating", "3 units: 2 shut
  # down, 1 being decommissioned". A unit with no stated status counts as
  # "not stated"; with only those, just the number. noun: "reactor" on
  # link cards. shown_status: the plant's own status, when the same line
  # already says it; if every unit shares it, only the number is given
  # ("Operating · 4 units", not "Operating · 4 operating units").
  def units_summary(statuses, noun: "unit", shown_status: nil)
    return if statuses.empty?
    return pluralize(statuses.size, noun) if shown_status.present? && statuses.all?(shown_status.to_s)

    groups = statuses.map(&:presence).tally.sort_by { |status, _| UNIT_STATUS_ORDER.index(status) || UNIT_STATUS_ORDER.size }
    parts = groups.map do |status, count|
      status == "operating" ? pluralize(count, "operating #{noun}") : "#{count} #{status ? facility_status_label(status).downcase : "not stated"}"
    end
    return parts.join(", ") if groups.first.first == "operating"

    total = pluralize(statuses.size, noun)
    return total if groups.one? && groups.first.first.nil?

    groups.one? ? "#{total}, #{parts.first.delete_prefix("#{statuses.size} ")}" : "#{total}: #{parts.join(", ")}"
  end

  # Two sentences, with a full stop between them unless the first has one.
  PREVIEW_LIMIT = 160

  # What a plant is and how big: ["Operating power plant in Waynesboro, GA", "4 units, 4,468 MWe"] (either may be nil).
  def plant_what_and_size(profile)
    # "Not operating" reads after the place, not before the type: "Power plant in Covert, MI, not operating".
    idle = profile.status == "not_operating"
    status = facility_status_label(profile.status) unless idle
    type = facility_type_label(profile.facility_type)
    # "Fusion plant under construction", never "Under construction fusion plant".
    kind = if status && profile.status == "under_construction"
      "#{type || 'Site'} under construction"
    else
      [ status, (status ? type&.downcase : type) ].compact.join(" ").presence
    end
    where = full_place(profile.city, profile.state)
    what = kind ? [ kind, (where && "in #{where}") ].compact.join(" ") : (where && "In #{where}")
    what = what ? "#{what}, not operating" : "Not operating" if idle
    capacity = "#{number_with_precision(profile.capacity_mw, precision: 2, strip_insignificant_zeros: true, delimiter: ",")} MWe" if profile.capacity_mw && profile.try(:shows_capacity?) != false
    [ what, [ units_summary(profile.units.map(&:status), shown_status: profile.status), capacity ].compact.join(", ").presence ]
  end

  # A company's role as a noun for its <title> (#292): "Energy Fuels:
  # uranium miner, plants and deals". Roles not listed use their label.
  TITLE_ROLES = {
    "fuel" => "fuel supplier", "mining" => "uranium miner", "conversion" => "uranium converter",
    "enrichment" => "enrichment company", "fabrication" => "fuel fabricator", "fuel_recycling" => "nuclear fuel recycler",
    "reactor_vendor" => "reactor developer", "reactor_services" => "nuclear services company",
    "utility" => "utility", "operator" => "plant operator", "data_center_offtaker" => "power buyer",
    "venture_capital" => "investor"
  }.freeze
  # A company's <title> (Tosin, 29 Oct): "Oklo: partners, customers, investors and plants | Nuclear Directory",
  # naming only the sections the page has (see seo_title for how it is cut to fit).
  def company_title(profile)
    me = profile.organization.id
    customers = profile.deals.any? { |d| (d.relationship_type == "supplies" && d.from_organization_id == me) || (d.relationship_type == "offtake_with" && d.to_organization_id == me) }
    partners = profile.deals.any? { |d| !(d.relationship_type == "invests_in" && d.to_organization_id == me) }
    seo_title(profile.name, [ ("partners" if partners), ("customers" if customers), ("investors" if investors_of(profile).any?),
      (company_places_noun(profile).pluralize if profile.plant_links.any?) ].compact)
  end

  # "plant" only when every site the company is linked to is a published power plant; a mine or a fuel plant makes
  # them "sites" (VOICE.md), as in company_description.
  def company_places_noun(profile)
    # The noun follows every site the page shows a link to today, not only the owned or operated ones counted: a vendor linked to a research reactor is "sites".
    sites = company_linked_sites(profile)
    sites.all? { |site| profile.plant_facts?(site) && site.facility_type == "power_reactor" } ? "plant" : "site"
  end

  # Every site a company is linked to today, whatever the link (what the page shows).
  def company_linked_sites(profile)
    profile.plant_links.select { |l| (l.started_on.nil? || l.started_on <= Date.current) && (l.ended_on.nil? || l.ended_on > Date.current) }
      .map { |l| l.facility.parent || l.facility }.uniq
  end

  # The sites a company owns or operates today, for the count in its summary and card: a link that has ended or not yet started isn't one, and a
  # vendor or offtake link isn't a site it has ("34 sites" on a supplier's card read as plants it owns; DQ), nor is a planned one (Commonwealth Fusion's Fall Line).
  def company_current_sites(profile)
    profile.plant_links.select { |l| %w[owns operates].include?(l.relationship_type) && (l.facility.status || l.facility.parent&.status) != "planned" && (l.started_on.nil? || l.started_on <= Date.current) && (l.ended_on.nil? || l.ended_on > Date.current) }
      .map { |l| l.facility.parent || l.facility }.uniq
  end

  # Signed supply and power deals, as DATA.md counts deals: CompanyProfile#signed_deals, the one place every count reads
  # (the page's descriptions and its card image, #910).
  def company_signed_deals(profile) = profile.signed_deals

  # What a company is, as a noun phrase for a sentence; only roles with a plain company noun (the title's words).
  COMPANY_NOUNS = TITLE_ROLES.merge(
    "project_developer" => "project developer", "components" => "component maker", "isotopes" => "isotope producer",
    "waste_decommissioning" => "waste and decommissioning company", "regulatory_consultant" => "regulatory consultant",
    "government_agency" => "government agency", "national_lab" => "national laboratory", "research_organization" => "research organization",
    "university" => "university"
  ).freeze

  # One factual sentence for a company page with no written description, built only from published facts (Outcome 30 Nov,
  # thin pages): "Oklo is a reactor developer in Santa Clara, CA, with 3 deals and 2 sites." No adjectives; nil when the page
  # has nothing to say yet (no role, place, deal or site), so a bare page stays bare.
  def company_summary(profile)
    return if profile.description.present?

    noun = profile.shown_roles.filter_map { |link| COMPANY_NOUNS[link.role.key] || COMPANY_NOUNS[link.role.parent&.key] }.first
    where = location(profile.hq_city, profile.hq_state, country: (profile.organization.country_code if profile.sourced?))
    sites = company_current_sites(profile).size
    deals = company_signed_deals(profile).size
    with = [ (pluralize(deals, "deal") if deals.positive?), (pluralize(sites, company_places_noun(profile)) if sites.positive?) ].compact.to_sentence(two_words_connector: " and ", last_word_connector: " and ")
    # Nothing beyond the title: a bare role noun, or "a company with 1 plant" (no role, no place), adds nothing.
    return if where.blank? && (noun.nil? || with.blank?)

    kind = noun ? "#{noun.match?(/\A(?:[aeio]|un(?!i))/i) ? "an" : "a"} #{noun}" : "a company"
    "#{profile.name} is #{kind}#{" in #{where}" if where}#{", with #{with}" if with.present? && where}#{" with #{with}" if with.present? && !where}."
  end

  # A page's description, for search results and link previews (meta and og read the same words). Bing wants at least 120
  # characters and cuts past 160, so: the facts that fit, in order, then, only while it's still short, the longest closing
  # line about the directory that fits. A fact is never cut in half to make room, and nothing ends in "…". The closing
  # lines don't talk about sourcing (Tosin, #249).
  DESCRIPTION_MIN = 120
  # The longest is for the shortest records ("ARC: Site." is 10 characters).
  CLOSINGS = [
    "Read more in Nuclear Directory, a reference to the companies, power plants and other facilities of the US nuclear industry.",
    "Read more in Nuclear Directory, a reference to the companies and facilities of the US nuclear industry.",
    "Read more in Nuclear Directory, a US nuclear industry reference.",
    "Read more in Nuclear Directory."
  ].freeze

  def page_description(head, facts = [])
    text = cut_at_word(head, PREVIEW_LIMIT)
    facts.compact.each { |fact| text = "#{text} #{fact}" if "#{text} #{fact}".length <= PREVIEW_LIMIT }
    return text if text.length >= DESCRIPTION_MIN

    closing = CLOSINGS.find { |line| "#{text} #{line}".length <= PREVIEW_LIMIT }
    closing ? "#{text} #{closing}" : text
  end

  # Whole words only, ending in a full stop, with no dangling "and", "the" or comma and no "…".
  def cut_at_word(text, limit)
    return text if text.length <= limit

    cut = text.truncate(limit - 1, separator: " ", omission: "")
    loop do
      shorter = cut.sub(/(?:[\s,;:(\-]+|\s+(?:and|or|the|a|an|of|in|for|to|with|on|at|by|its|as|from|that))\z/i, "")
      break if shorter == cut

      cut = shorter
    end
    cut.end_with?(".") ? cut : "#{cut}."
  end

  # A company's description: its one-line description when published (else what it is and where), then what the page counts
  # and its legal name. Never a sentence about a link: "Supplies X" or "Operates P" would state a relationship flat, and the
  # record may be an announced plan, a term sheet, a letter of intent or a lease (PM, 21 Nov). The page says what each link is.
  #   "Oklo: Develops advanced fission power plants. 1 plant, 1 deal, 1 investor. …"
  def company_description(profile)
    summary = company_summary(profile)
    lead = profile.description.presence
    head = if lead then "#{profile.name}: #{lead.end_with?('.') ? lead : "#{lead}."}"
    else summary
    end
    # A one-line description too long to fit gives way to the role and place, which fit whole.
    head = fallback_head(profile) || head if lead && head.length > PREVIEW_LIMIT
    head ||= bare_head(profile)

    investors = [ investors_of(profile).size, "investor" ]
    counts = if lead.nil? && summary
      counted(investors)
    else
      counted([ company_current_sites(profile).size, company_places_noun(profile) ], [ company_signed_deals(profile).size, "deal" ], investors)
    end
    # A legal name that ends in its own full stop ("Energy Fuels Inc.") keeps just that one (#999).
    legal = "Legal name: #{profile.legal_name.end_with?('.') ? profile.legal_name : "#{profile.legal_name}."}" if profile.legal_name.present? && profile.legal_name != profile.name
    # When the role and place stood in for a long description, the place is already said.
    place = company_place_fact(profile) if lead && head.include?(lead)
    page_description(head, [ counts_sentence(head, counts), place, legal ])
  end

  # As many counts as fit beside the head, in order, dropping from the end; nil when none does.
  def counts_sentence(head, counts)
    counts.size.downto(1).map { |n| "#{counts.first(n).join(', ')}." }.find { |sentence| "#{head} #{sentence}".length <= PREVIEW_LIMIT }
  end

  def company_role_and_place(profile)
    role = profile.shown_roles.first && role_label(profile.shown_roles.first.role)
    where = location(profile.hq_city, profile.hq_state, country: (profile.organization.country_code if profile.sourced?))
    [ role, where ]
  end

  # "Headquartered in Santa Clara, CA." after a one-line description, which rarely says where.
  def company_place_fact(profile)
    where = company_role_and_place(profile).last
    "Headquartered in #{where}." if where && !profile.description.to_s.include?(where.split(",").first)
  end

  def fallback_head(profile)
    text = company_role_and_place(profile).compact.join(" in ").presence
    text && "#{profile.name}: #{text.end_with?('.') ? text : "#{text}."}"
  end

  # With no sentence of its own: what it is and where; a role with no place as a sentence, not a bare label; and with
  # nothing published yet, still a plain line about the company.
  def bare_head(profile)
    return fallback_head(profile) if company_role_and_place(profile).last

    noun = profile.shown_roles.filter_map { |link| COMPANY_NOUNS[link.role.key] || COMPANY_NOUNS[link.role.parent&.key] }.first
    return "#{profile.name} is #{noun.match?(/\A(?:[aeio]|un(?!i))/i) ? 'an' : 'a'} #{noun}." if noun

    fallback_head(profile) || "#{profile.name}, a company in the US nuclear industry."
  end

  # The named owners hold only part of the plant: every one states a share and they total under 99% (South Texas Project:
  # Constellation, 44%). "Owned by" would read as sole ownership (DQ, #1067). With a share unstated, nothing is claimed.
  def part_owned?(profile)
    shares = profile.links.select { |link| link.relationship_type == "owns" && (link.started_on.nil? || link.started_on <= Date.current) }
      .group_by(&:organization).values.map { |own| (stated = own.map(&:ownership_pct).uniq).size == 1 ? stated.first : nil }
    shares.any? && shares.all? && shares.sum < 99
  end

  # A plant's description: what it is, where and how big, who owns and operates it, then how many deals. A long list of
  # owners becomes "<first> and <n> others"; the units and capacity, then owners, give way before anything is cut.
  #   "Plant Vogtle: Operating power plant in Waynesboro, Georgia. 4 operating units, 4,536 MWe.
  #    Owned by Georgia Power and 3 others; operated by Southern Nuclear."
  def plant_description(profile)
    what, size = plant_what_and_size(profile)
    owners = profile.current_companies_for("owns").map(&:name)
    operators = profile.current_companies_for("operates").map(&:name)
    # Lists as the site writes them, without a serial comma ("A, B and C").
    listed = ->(names) { names.to_sentence(last_word_connector: " and ") }
    owned_by = part_owned?(profile) ? "Co-owned by" : "Owned by"
    run_by = lambda do |owned|
      text = [ (owned && "#{owned_by} #{owned}"), (operators.any? && "operated by #{listed.call(operators)}") ].select(&:itself).join("; ").upcase_first.presence
      text && (text.end_with?(".") ? text : "#{text}.")
    end
    few_owners = owners.many? ? "#{owners.first} and #{pluralize(owners.size - 1, 'other')}" : owners.first
    sentence = ->(part) { part && (part.end_with?(".") ? part : "#{part}.") }
    head = what ? "#{profile.name}: #{sentence.call(what)}" : "#{profile.name}, a US nuclear site."
    size = sentence.call(size)
    deals = counts_sentence(head, counted([ plant_deal_companies(profile).size, "deal" ]))

    lines = [
      [ size, run_by.call(listed.call(owners).presence) ],
      [ size, run_by.call(few_owners) ],
      [ nil, run_by.call(few_owners) ],
      [ size, run_by.call(nil) ],
      [ nil, run_by.call(nil) ],
      [ size, nil ]
    ]
    facts = lines.find { |parts| [ head, *parts ].compact.join(" ").length <= PREVIEW_LIMIT } || []
    page_description(head, [ *facts, deals ])
  end

  # A link description that carries a stage or a condition: planned, announced, non-binding, a letter of intent or MOU, a term sheet, proposed,
  # subject to approvals, conditional. A short flat phrase can't carry it, so such a link isn't stated flat anywhere (card, preview).
  STAGE_WORDS = /\b(plans?|planned|announced|announces|propos(?:ed|al|als)|non-?binding|letters? of intent|LOI|MOU|memorand(?:um|a)|term sheets?|framework|options?|preliminary|intends?|intended|expects?|expected|targets?|targeted|subject to|conditional|conditions?|approvals?|selected|collaborat\w*|lease[ds]?)\b/i
  # A "supplies" link whose description doesn't speak of supply, fuel or services (a collaboration, a site lease) isn't a supply link either (DQ: Dominion and CFS).
  SUPPLY_WORDS = /suppl|fuel|service|provid|deliver|procure|offtak|purchase|sell|sale/i
  def qualified_link?(deal)
    text = deal.description.to_s
    text.match?(STAGE_WORDS) || (deal.relationship_type == "supplies" && text.present? && !text.match?(SUPPLY_WORDS))
  end

  # Companies that invest in this one (equity, invests_in), from the deals the
  # page shows and in effect today. Grants and awards (funds) aren't
  # investment (DATA.md).
  def investors_of(profile)
    today = Date.current
    profile.deals.select { |d| d.relationship_type == "invests_in" && d.to_organization_id == profile.organization.id &&
      (d.started_on.nil? || d.started_on <= today) && (d.ended_on.nil? || d.ended_on > today) && !qualified_link?(d) }
      .map { |d| d.from_organization.name }.uniq
  end

  def sentence_join(first, second)
    first = first.to_s.strip
    first.match?(/[.!?]\z/) ? "#{first} #{second}" : "#{first}. #{second}"
  end

  # Dates in data contexts are ISO; prose uses "October 2024".
  def data_date(date) = date&.to_date&.iso8601
  def prose_month(date) = date&.to_date&.strftime("%B %Y")

  # The URL if it's a web address we can safely link to, else nil. Source
  # URLs come from crawled and imported data, so anything that isn't plain
  # http(s) (e.g. "javascript:") is shown as text, never as a link.
  def safe_source_url(source)
    uri = URI.parse(source.url.to_s.strip)
    source.url.to_s.strip if %w[http https].include?(uri.scheme&.downcase) && uri.host.present?
  rescue URI::InvalidURIError
    nil
  end

  # The publisher of a news item for the Latest rows. A URL URI can't parse (e.g. a non-ASCII path) still gets its host as text; it just isn't linked.
  def news_publisher(item) = url_publisher(item.url)

  # The host of a source link as text ("federalregister.gov"), also for a URL URI can't parse (a non-ASCII path); "source" if none.
  def url_publisher(url)
    host = (URI.parse(url.to_s.strip).host rescue nil) || url.to_s[%r{\Ahttps?://([^/?#]+)}i, 1]
    host.to_s.downcase.delete_prefix("www.").presence || "source"
  end

  # "kairospower.com" for a source, from its domain or URL.
  # A URL with no host (a bad import such as "javascript:...") reads
  # "unlinked source", so chips and their labels are never blank.
  # A news item's headline for "Latest" (#137): its plain headline when it has one, else its title (an agency notice's
  # title can run long). try: the column comes with Data Quality's headline work.
  # NewsItem#display_title (#683) is the plain headline, at most 80 characters, else the title.
  def news_headline(item) = item.try(:display_title).presence || item.try(:headline).presence || item.title

  def source_domain(source)
    source.domain.presence || URI.parse(source.url.to_s).host.to_s.delete_prefix("www.").presence || "unlinked source"
  rescue URI::InvalidURIError
    "unlinked source"
  end

  # #200: append utm_source=nuclear-directory&utm_medium=referral (and
  # optionally utm_campaign) to outbound company website links at render
  # time, so companies can see in their own analytics that visitors came
  # from here. Only for company websites; source citations stay exactly as
  # cited. Preserves utm_* a URL already carries, and anything that isn't
  # plain http(s) is returned unchanged.
  def with_referral_utm(url, campaign: nil)
    return url if url.blank?

    uri = URI.parse(url.to_s.strip)
    return url unless %w[http https].include?(uri.scheme&.downcase) && uri.host.present?

    keys = uri.query.to_s.split("&").map { |pair| CGI.unescape(pair.split("=", 2).first.to_s.b).force_encoding(Encoding::UTF_8).scrub }
    added = []
    added << [ "utm_source", "nuclear-directory" ] unless keys.include?("utm_source")
    added << [ "utm_medium", "referral" ] unless keys.include?("utm_medium")
    added << [ "utm_campaign", campaign ] if campaign && !keys.include?("utm_campaign")
    return url if added.empty?

    # The existing query is kept byte for byte; only the missing tags are appended.
    uri.query = [ uri.query.presence, URI.encode_www_form(added) ].compact.join("&")
    uri.to_s
  rescue URI::InvalidURIError
    url
  end
end
