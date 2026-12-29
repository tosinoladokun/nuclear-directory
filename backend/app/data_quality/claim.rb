# A candidate as a plain-English claim, for the verifier model to check
# against its source and for the admin to show. Visitors' words (VOICE.md):
# company, not organization; plant, not facility.
#   facility: "There is a plant named "Vogtle 3", with NRC docket 05200025,
#              plant type power reactor, and status operating."
#   facility_relationship: "Southern Nuclear Operating Co. operates the
#              plant Vogtle 3 (NRC docket 05200025)."
module DataQuality::Claim
  RELATIONSHIP_VERBS = {
    "supplies" => "supplies", "invests_in" => "invests in", "funds" => "funds",
    "offtake_with" => "has an offtake agreement with", "subsidiary_of" => "is a subsidiary of", "co_owns" => "co-owns",
    "owns" => "owns", "operates" => "operates", "vendor_for" => "is a vendor for", "offtakes_from" => "offtakes from"
  }.freeze
  # Roles in visitors' words (VOICE.md), each with its article: the same
  # phrases as the directory's review labels (Directory::Lookup; a test keeps
  # them in step). The article isn't guessed from the first letter, which
  # would say "an utility". Other roles read "has the role <name>".
  ROLE_PHRASES = {
    "fuel" => "a fuel supplier", "mining" => "a uranium miner", "conversion" => "a uranium converter",
    "enrichment" => "a uranium enricher", "fabrication" => "a fuel fabricator", "fuel_recycling" => "a nuclear fuel recycler",
    "reactor_vendor" => "a reactor developer", "reactor_services" => "a repair and services company",
    "utility" => "a utility", "operator" => "an operator", "data_center_offtaker" => "a power buyer",
    "coolant" => "a coolant supplier", "molten_salt" => "a molten salt coolant supplier",
    "water" => "a light water coolant supplier", "helium" => "a helium coolant supplier",
    "sodium" => "a sodium coolant supplier", "lead" => "a lead coolant supplier",
    "heavy_water" => "a heavy water supplier", "regulatory_consultant" => "a regulatory consultant",
    "venture_capital" => "a venture capital investor", "government_agency" => "a government agency",
    "national_lab" => "a national lab", "waste_decommissioning" => "a waste and decommissioning company",
    "components" => "a nuclear equipment manufacturer"
  }.freeze
  # Microreactor or SMR (Tosin, 27 Dec: the EIA's line; docs/DATA.md, Technology): said to every model that picks or checks one.
  REACTOR_SIZES = "microreactor and smr go by the electric output of ONE reactor, never of a plant with several: 20 MW or less is " \
    "microreactor; above 20 and up to about 300 MW is smr, whatever the source calls it (a \"20 MWe SMR\" is microreactor, not smr). " \
    "When no electric output of one reactor is given, go by the source's own word: microreactor, or small modular reactor (SMR). " \
    "Heat output (MWt, MWth) isn't electric output. A company with reactors of both sizes has both.".freeze
  LABELS = { "exchange" => "stock exchange", "ticker" => "ticker", "nrc_docket" => "NRC docket", "facility_type" => "plant type", "ownership_pct" => "ownership",
    "hq_city" => "headquarters city", "hq_state" => "headquarters state", "capacity_mw" => "capacity", "thermal_power_kw" => "thermal power",
    "amount_usd" => "amount", "amount_offered_usd" => "amount offered", "external_id" => "external ID", "link_name" => "belongs to",
    "sec_cik" => "SEC CIK", "parent_name" => "site" }.freeze
  # A plant link that ended, in its own words (#930): "Energy Harbor stopped operating the plant Davis-Besse on 1 Mar 2024".
  ENDED_VERBS = { "operates" => "operating", "owns" => "owning", "offtakes_from" => "buying power from" }.freeze
  # A Form D round's fields in its own words (#129): what it sold, and when it first sold.
  ROUND_LABELS = { "amount_usd" => "amount sold", "starts_on" => "first sale on", "external_id" => "filing" }.freeze

  # One sentence: a value that ends in its own full stop ("…: DENE0009054.")
  # doesn't get a second one.
  def self.describe(candidate) = sentence(candidate).sub(/([.!?])\.\z/, '\1')

  def self.sentence(candidate)
    payload = candidate.payload

    case candidate.kind
    when "organization"
      # Bookkeeping (#760: which claim a field came with) isn't a fact the source states.
      "There is a company named “#{payload['name']}”#{details(payload.except('name', DataQuality::DirectoryClient::REPLACES, *DataQuality::FieldEvidence::KEYS))}."
    when "news_item"
      about = Array(payload["about"]).map { |entry| entry["name"] }.compact
      "News: “#{payload['title']}”#{" (#{payload['publisher']}, #{payload['published_on']})" if payload['publisher'] || payload['published_on']}" \
        "#{", about #{about.to_sentence}" if about.any?}." \
        "#{" Headline: “#{payload['headline']}”" if payload['headline'].present?}" \
        "#{" Summary: “#{payload['summary']}”" if payload['summary'].present?}"
    when "organization_alias"
      "#{name_of(payload['organization'])} is also known as “#{payload['alias']}”."
    # Enrichment (EIA) names an existing unit in "identify" and sets values on it.
    when "facility"
      if (unit = payload["identify"]).is_a?(Hash)
        values = details(payload.except("identify")).delete_prefix(", with ")
        values.empty? ? "#{unit_name(unit)} is listed." : "#{unit_name(unit)} has #{values}."
      else
        "There is a plant named “#{payload['name']}”#{details(payload.except('name'))}."
      end
    # Links carry every detail approval would publish (ownership %, dates,
    # description), so nothing is published that the verifier didn't check.
    when "facility_relationship"
      # A link that ends (#930): said as an end, so neither the verifier nor Tosin reads it as the link going on.
      if (ended = (Date.iso8601(payload["ended_on"].to_s) rescue nil))
        doing = ENDED_VERBS.fetch(payload["relationship_type"].to_s) { "its #{verb(payload['relationship_type'])} link to" }
        rest = details(payload.except("organization", "facility", "relationship_type", "ended_on"))
        return "#{name_of(payload['organization'])} stopped #{doing} the plant #{facility_name(payload['facility'])} on #{ended.strftime('%-d %b %Y')}#{rest}."
      end
      "#{name_of(payload['organization'])} #{verb(payload['relationship_type'])} the plant " \
        "#{facility_name(payload['facility'])}#{details(payload.except('organization', 'facility', 'relationship_type'))}."
    when "relationship"
      "#{name_of(payload['from_organization'])} #{verb(payload['relationship_type'])} #{name_of(payload['to_organization'])}" \
        "#{details(payload.except('from_organization', 'to_organization', 'relationship_type'))}."
    when "organization_role"
      role = payload["role"].to_s
      phrase = ROLE_PHRASES[role]
      phrase ? "#{name_of(payload['organization'])} is #{phrase}." : "#{name_of(payload['organization'])} has the role #{humanize(role)}."
    when "organization_technology"
      "#{name_of(payload['organization'])} works on #{humanize(payload['technology'])}."
    # A company's own funding round (#396): every value approval would publish.
    when "deal_term"
      # A deal under a link (#256): both parties, then its terms.
      if payload["link_type"] != "Organization" && payload["relationship_type"]
        party = payload["from_organization"] || payload["organization"]
        other = payload["to_organization"] ? name_of(payload["to_organization"]) : "the plant #{facility_name(payload['facility'])}"
        values = payload.except("from_organization", "to_organization", "organization", "facility", "link_type", "term_type", "relationship_type")
        term = humanize(payload["term_type"])
        return "#{name_of(party)} #{verb(payload['relationship_type'])} #{other}: #{term.match?(/\A[aeiou]/i) ? 'an' : 'a'} #{term}#{details(values)}."
      end
      values = payload.except("organization", "link_type", "term_type", "round")
      values = values.transform_keys { |key| ROUND_LABELS.fetch(key, key) } if payload["term_type"] == "funding_round"
      "#{name_of(payload['organization'])} has a #{humanize(payload['term_type'])}#{" (#{payload['round']})" if payload['round'].present?}" \
        "#{details(values)}."
    # A developer's stage with the NRC before any plant exists (#650).
    when "licensing_stage"
      project = " for #{payload['design_name']}" if payload["design_name"].present?
      since = (Date.iso8601(payload["effective_on"].to_s).strftime(" since %-d %b %Y") rescue nil)
      # The expiry too, so the checker sees every value approval would write.
      til = (Date.iso8601(payload["expires_on"].to_s).strftime(", until %-d %b %Y") rescue nil) if payload["expires_on"].present?
      "#{name_of(payload['organization'])} is at the NRC's #{payload['stage'].to_s.tr('_', '-')} stage#{project} " \
        "(docket #{payload['nrc_docket']})#{since}#{til}."
    else
      "#{candidate.kind.humanize}: #{payload.to_json}"
    end
  end

  # "$37,000,000": whole dollars as the filing states them, never rounded to millions.
  def self.dollars(value)
    amount = BigDecimal(value.to_s, exception: false) or return value.to_s
    "$#{ActiveSupport::NumberHelper.number_to_delimited(amount.round(2).to_s('F').delete_suffix('.0'))}"
  end

  def self.details(attributes)
    pairs = attributes.compact_blank.map { |key, value| "#{LABELS.fetch(key) { key.humanize(capitalize: false) }} #{value_text(key, value)}" }
    pairs.empty? ? "" : ", with #{pairs.to_sentence}"
  end

  def self.value_text(key, value)
    case key
    when "facility_type", "status" then humanize(value)
    when "ownership_pct" then "#{value}%"
    when "capacity_mw" then "#{value} MW"
    when "thermal_power_kw" then "#{value} kW thermal"
    when "amount_usd", "amount_offered_usd", "amount sold" then dollars(value)
    else value.to_s
    end
  end

  def self.name_of(ends) = ends.is_a?(Hash) ? (ends["name"] || ends["domain"]).to_s : ends.to_s

  def self.facility_name(ends)
    docket = ends.is_a?(Hash) && ends["nrc_docket"]
    docket ? "#{name_of(ends)} (NRC docket #{docket})" : name_of(ends)
  end

  # "Surry unit 1 (VA, EIA plant 3806)"
  def self.unit_name(unit)
    where = [ unit["state"], ("EIA plant #{unit['eia_plant_id']}" if unit["eia_plant_id"].present?) ].compact_blank
    "The plant “#{unit['name']}”#{" unit #{unit['unit']}" if unit['unit'].present?}" \
      "#{" (#{where.join(', ')})" if where.any?}"
  end

  def self.verb(type) = RELATIONSHIP_VERBS.fetch(type.to_s, humanize(type))
  def self.humanize(value) = value.to_s.humanize(capitalize: false)
  private_class_method :sentence, :details, :value_text, :name_of, :facility_name, :unit_name, :verb, :humanize
end
