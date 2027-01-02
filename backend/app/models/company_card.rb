# One card per pending new company in Today (#1065): every open claim about it,
# as one row per value a Create writes. Where sources disagree, one is picked
# first by source and Tosin can pick another. Create writes the picked and
# corrected values and closes the rest; No closes everything.
class CompanyCard
  # Every company fact a claim can carry has a row here, so none is written without a pick.
  TEXT_FIELDS = %w[name website description short_description hq legal_name ticker founded_year country_code short_name status sec_cik eia_utility_id].freeze
  # Shown even when no claim states them.
  ALWAYS = %w[name website description hq].freeze
  LABELS = { "name" => "Name", "website" => "Website", "description" => "Description",
    "short_description" => "Short description", "hq" => "HQ", "legal_name" => "Legal name",
    "ticker" => "Ticker", "founded_year" => "Founded", "country_code" => "Country", "short_name" => "Short name",
    "status" => "Status", "sec_cik" => "SEC CIK", "eia_utility_id" => "EIA utility ID",
    "role" => "Roles", "technology" => "Technology" }.freeze
  # A row's field => the payload and record keys that hold it.
  KEYS = { "hq" => %w[hq_city hq_state], "ticker" => %w[exchange ticker] }.freeze
  # Payload keys that say which company a claim is about, not a fact to pick.
  IDENTITY = %w[name aliases replaces field_of].freeze
  # A claim closed by a Create that didn't pick it. Never starts with OwnerInbox::SAID_NO, which declines a company.
  LEFT_OUT = "Left out of the company's Create in Today".freeze
  NONE = "none".freeze

  Choice = Data.define(:key, :value, :claims) do
    def claim = claims.first
  end
  Row = Data.define(:field, :choices, :picked) do
    def label = LABELS.fetch(field)
    def multiple? = %w[role technology].include?(field)
    def split? = !multiple? && choices.size > 1
  end
  Outcome = Data.define(:errors) do
    def ok? = errors.empty?
  end

  # { company id => its open claims }, in one query for the companies given.
  def self.open_claims(company_ids)
    open = Candidate.where(status: DataQuality::Recommendations::OPEN).where("candidates.payload->>'lead' IS DISTINCT FROM 'true'")
    roles = OrganizationRole.where(organization_id: company_ids).pluck(:id, :organization_id).to_h
    technologies = OrganizationTechnology.where(organization_id: company_ids).pluck(:id, :organization_id).to_h
    claims = open.where(kind: "organization", subject_type: "Organization", subject_id: company_ids)
      .or(open.where(kind: "organization_role", subject_type: "OrganizationRole", subject_id: roles.keys))
      .or(open.where(kind: "organization_technology", subject_type: "OrganizationTechnology", subject_id: technologies.keys))
      .order(:id).to_a
    Source.preload_light(claims)
    claims.group_by { |c| { "Organization" => { c.subject_id => c.subject_id }, "OrganizationRole" => roles, "OrganizationTechnology" => technologies }.fetch(c.subject_type)[c.subject_id] }
  end

  # Locks a card's pages, then its claims, then the company: the order every decision takes them
  # (Review.lock_for_decision, then the record), so two at once can't deadlock (Infra, #1070).
  def self.lock(company_id)
    claims = open_claims([ company_id ]).fetch(company_id, [])
    Source.where(id: claims.map(&:source_id)).order(:id).lock.pluck(:id)
    Candidate.where(id: claims.map(&:id)).order(:id).lock.pluck(:id)
    Organization.where(id: company_id).lock.pluck(:id)
  end

  def self.find(company_id)
    company = Organization.find_by(id: company_id, verification_status: "pending") or return
    claims = open_claims([ company.id ]).fetch(company.id, [])
    # Unchecked field claims alone are no card: there is nothing on it to decide.
    card = new(company, claims) if claims.any?
    card if card&.claims&.any?
  end

  attr_reader :company, :claims, :held

  def initialize(company, claims, directory: DataQuality::DirectoryClient.new)
    @company = company
    @directory = directory
    # A field claim is written only once checked against its own page (Review): until then it stays with Data Quality.
    @all = claims
    # A field claim's quote is checked a slice of pages at a time, so no page's text stays in memory (1 Dec).
    DataQuality::QuoteCheck.check_all(claims.select { |c| c.payload["field_of"].present? && c.status_matched? && c.ai_recommendation == "recommend_publish" })
    # So does a description that doesn't say the company's nuclear work (Tosin, 27 Dec).
    ready, held = claims.partition { |c| !DataQuality::NuclearWork.held?(c) && (c.payload["field_of"].blank? || DataQuality::FieldEvidence.ready?(c, company.id)) }
    @claims, @held = ready, held.size
  end

  # The claim the card is filed under: the one that proposed the company, else the first.
  def primary = claims.find { |c| c.kind_organization? && c.proposed_subject } || claims.find(&:kind_organization?) || claims.first

  def rows
    @rows ||= (TEXT_FIELDS.filter_map { |field| text_row(field) } + %w[role technology].filter_map { |field| list_row(field) })
      .sort_by { |row| LABELS.keys.index(row.field) }
  end

  def sources = claims.map(&:source).uniq(&:id)
  def found_on = claims.map { |c| c.created_at.to_date }.minmax

  # What the page showed, so a decision on a card that changed since does nothing.
  def fingerprint
    # Held claims too (No closes them), and the checker's and Data Quality's words, which change what is picked.
    # Which are ready to write: a page read again can hold back a field that was shown.
    Digest::SHA256.hexdigest([ claims.map(&:id), @all.map { |c| [ c.id, c.status, c.payload, c.quote, c.dq_recommendation, c.dq_reason, c.ai_recommendation, c.ai_reason, overruled?(c) ] },
      TEXT_FIELDS.flat_map { |field| keys(field).map { |key| company[key] } } ].to_json)
  end

  # Data Quality's no on a claim, or a checker's different value: said on the card, never picked first. Data Quality's
  # yes after the checker's answer, with its reason, settles that one (29 Dec): picked, with both said (#overruled).
  # Only here, where Tosin sees each value and both reasons before Create; never for a bulk yes (OwnerInbox.judged?).
  def doubt(claim)
    return "Data Quality says no: #{claim.dq_reason.presence || 'no reason given'}" if claim.dq_recommendation == "reject"
    "The checker found a different value: #{claim.ai_reason}" if DataQuality::Review.contradicted?(claim) && !overruled?(claim)
  end

  # Both sides of each checker's different value among these claims that Data Quality overruled. Asked of every claim
  # behind a value, not only the one quoted: a Create writes them all (Copilot).
  def overruled(claims)
    claims.select { |claim| overruled?(claim) }.flat_map do |claim|
      [ "The checker found a different value: #{claim.ai_reason}", "Data Quality checked it and says yes: #{claim.dq_reason}" ]
    end.uniq
  end

  # picks: { field => choice key or NONE }; edits: { field => typed text }; dropped: ["role:<key>", …].
  # All or nothing: returns why not, and changes nothing.
  def create(by:, picks: {}, edits: {}, dropped: [])
    values = rows.reject(&:multiple?).to_h do |row|
      # A status has no typed correction: left out, the record keeps its own.
      out = row.field == "status" && row.choices.any? { |choice| dropped.include?("status:#{choice.key}") }
      [ row.field, (final_value(row, picks[row.field], edits[row.field]) unless out) ]
    end
    TEXT_FIELDS.each { |field| values[field] = edits[field].to_s.squish if !values.key?(field) && edits[field].present? }
    problem = TYPED.keys.filter_map { |field| typed_problem(field, edits[field]) }.first
    problem ||= "give the company a name" if values["name"].blank?
    return Outcome.new([ problem ]) if problem

    errors = []
    Candidate.transaction(requires_new: true) do
      errors = decide_claims(values, dropped, by:)
      errors = write_values(values, by:) if errors.empty?
      raise ActiveRecord::Rollback if errors.any?
    end
    Outcome.new(errors)
  end

  # Every open claim on the card as it was read, shown or held.
  def every_open_id = @all.map(&:id)

  private
    # Whether the claim has a row besides the name's, where its reasons are said. One that only names the company has
    # none, so Data Quality's yes doesn't settle the checker's no on it unseen.
    def beside_a_value?(claim) = !claim.kind_organization? || TEXT_FIELDS.without("name").any? { |field| stated(claim.payload, field) }

    def overruled?(claim)
      DataQuality::Review.contradicted?(claim) && beside_a_value?(claim) && claim.dq_recommendation == "approve" && claim.dq_reason.present? &&
        DataQuality::Recommendations.current?(claim) && claim.dq_at.present? && claim.ai_checked_at.present? && claim.dq_at > claim.ai_checked_at
    end

    def keys(field) = KEYS.fetch(field, [ field ])

    def stated(payload, field)
      return payload.values_at("hq_city", "hq_state").compact_blank.join(", ").presence if field == "hq"
      return payload.values_at("exchange", "ticker").compact_blank.join(": ") if field == "ticker" && payload["ticker"].present?
      return if field == "ticker"

      value = payload[field].to_s.squish.presence
      return @directory.normalize_cik(value).to_s.presence if field == "sec_cik" && value

      value
    end

    def record_value(field) = stated(company.attributes, field)

    # What a claim states for a field. A city and a state often come from separate lines: a claim with one of them
    # takes the other from the card's claims when they all give the same one.
    def claimed(claim, field)
      return stated(claim.payload, field) unless field == "hq"

      own = claim.payload.values_at("hq_city", "hq_state").map(&:presence)
      return if own.compact.empty?

      own.zip(only_city_and_state).map { |value, shared| value || shared }.compact.join(", ")
    end

    def only_city_and_state
      @only_city_and_state ||= %w[hq_city hq_state].map do |key|
        # Never a doubted claim's: it would ride on a good claim's value, unshown.
        values = claims.select { |c| c.kind_organization? && !doubt(c) }.filter_map { |c| c.payload[key].to_s.squish.presence }.uniq(&:downcase)
        values.first if values.one?
      end
    end

    def normal(field, value)
      text = value.to_s.unicode_normalize(:nfkc).squish.downcase
      return text unless field == "website"

      text.sub(%r{\Ahttps?://}, "").sub(/\Awww\./, "").chomp("/")
    end

    def text_row(field)
      choices = field == "name" ? name_choices : claimed_choices(field)
      # Every record has a status, so it is a row only when a claim states one.
      choices = [ Choice.new(key: "record", value: record_value(field), claims: []) ] if choices.empty? && record_value(field) && field != "status" && !held_value?(field)
      return if choices.empty? && !ALWAYS.include?(field)

      first = choices.first
      # A company needs its name, so the record's own stays picked; a doubted new name doesn't.
      doubted = first&.claim && doubt(first.claim) && !(field == "name" && normal(field, first.value) == normal(field, company.name))
      Row.new(field:, choices:, picked: (first.key if first && !doubted))
    end

    # The record's own description when it came from a claim that is held: not shown, and not published by a Create.
    # A claim since turned down leaves its description on the record too.
    def held_value?(field)
      return false unless field == "description"

      turned_down = Candidate.where(subject: company, kind: "organization", status: "rejected").where("candidates.payload->>'description' IS NOT NULL")
      (@all + turned_down.to_a).any? { |c| DataQuality::NuclearWork.held?(c) && normal(field, c.payload[field]) == normal(field, record_value(field)) }
    end

    def claimed_choices(field)
      by_value = claims.select { |c| c.kind_organization? && claimed(c, field) }.group_by { |c| normal(field, claimed(c, field)) }
      by_value.map do |value, list|
        list = list.sort_by { |c| shown_first(c) }
        Choice.new(key: Digest::SHA256.hexdigest(value).first(12), value: claimed(list.first, field), claims: list)
      end.sort_by { |choice| [ choice.claims.all? { |c| doubt(c) } ? 1 : 0, rank(choice.claim).first, -choice.claims.size,
        choice.claims.any? { |c| c.quote.to_s.include?("©") } ? 0 : 1, choice.claims.map(&:id).min ] }
    end

    # The name: Data Quality's proposal when one is live (#1000), else the record's; other spellings are aliases.
    def name_choices
      proposal = claims.select { |c| c.kind_organization? && @directory.proposed_name?(c) }.last
      value = proposal ? proposal.payload["name"] : company.name
      backing = proposal ? [ proposal ] : claims.select { |c| c.kind_organization? && normal("name", c.payload["name"]) == normal("name", value) }
      # Shown with a quote that uses the name, where one does.
      [ Choice.new(key: "name", value:, claims: backing.sort_by { |c| [ doubt(c) ? 1 : 0, c.quote.to_s.downcase.include?(value.to_s.downcase) ? 0 : 1, rank(c) ] }) ]
    end

    # A filing first, then the company's own site, then news and the rest.
    def rank(claim)
      source = claim.source
      tier = if source.source_kind.to_s.start_with?("sec_") || host(source.url).to_s.end_with?("sec.gov") then 0
      elsif source.source_kind == "company_pages" || own_hosts.include?(host(source.url)) then 1
      else 2
      end
      [ tier, claim.id ]
    end

    def shown_first(claim) = [ doubt(claim) ? 1 : 0, rank(claim) ]

    def own_hosts
      @own_hosts ||= [ company.website, *claims.map { |c| c.payload["website"] } ].filter_map { |url| host(url) }.to_set
    end

    def host(url) = url.to_s[%r{\A(?:https?://)?(?:www\.)?([^/?#]+)}i, 1]&.downcase

    def list_row(field)
      grouped = claims.select { |c| c.kind == "organization_#{field}" }.group_by { |c| c.payload[field].to_s }.except("")
      return if grouped.empty?

      choices = grouped.map { |value, list| Choice.new(key: value, value:, claims: list.sort_by { |c| shown_first(c) }) }
      Row.new(field:, choices:, picked: nil)
    end

    def final_value(row, pick, edit)
      shown = row.choices.find { |choice| choice.key == row.picked }&.value
      # A typed value is a correction only when it differs from what the field was filled with.
      return edit.to_s.squish.presence if !edit.nil? && edit.to_s.squish != shown.to_s && !row.split?
      return if pick == NONE

      (row.choices.find { |choice| choice.key == pick } || row.choices.find { |choice| choice.key == row.picked })&.value
    end

    # Only what he typed is held to the format; a source may state just a city.
    TYPED = {
      "hq" => [ /\A[^,]+, [A-Z]{2}\z/, "write the HQ as “City, ST”" ],
      "ticker" => [ /\A[^:]+: [A-Z0-9.\-]+\z/, "write the ticker as “EXCHANGE: TICKER”" ],
      "founded_year" => [ /\A(1[89]|20)\d\d\z/, "write the year founded as four digits" ],
      "country_code" => [ /\A[A-Z]{2}\z/, "write the country as two capital letters, like US" ],
      "sec_cik" => [ /\A\d{1,10}\z/, "write the SEC CIK as digits" ],
      "eia_utility_id" => [ /\A\d+\z/, "write the EIA utility ID as digits" ]
    }.freeze

    def typed_problem(field, typed)
      value = typed.to_s.squish.presence
      return if value.nil? || value == rows.find { |row| row.field == field }&.choices&.first&.value

      format, message = TYPED.fetch(field)
      message unless value.match?(format)
    end

    # The doubted claims that are still needed: for a value being written that no undoubted claim states. Its doubt
    # is on the card, since a choice shows an undoubted claim whenever it has one.
    def doubted_but_needed(values, dropped)
      rows.flat_map do |row|
        written = row.choices.select do |choice|
          next dropped.exclude?("#{row.field}:#{choice.key}") if row.multiple?

          normal(row.field, choice.value) == normal(row.field, values[row.field])
        end
        written.product(keys(row.field)).filter_map do |choice, key|
          backers = choice.claims.select { |claim| claim.payload[key].present? }
          backers.first if backers.all? { |claim| doubt(claim) }
        end
      end
    end

    # Each claim on the card: written with what was picked, or closed. Returns the errors. A doubted claim is
    # published only when it's the card's own or still needed, so Create never publishes the rest's quotes and names.
    def decide_claims(values, dropped, by:)
      left_out = []
      needed = doubted_but_needed(values, dropped)
      errors = claims.flat_map do |claim|
        if doubt(claim) && claim != primary && needed.exclude?(claim)
          left_out << claim.id
          []
        elsif claim.kind_organization?
          stale = TEXT_FIELDS.without("name").select { |field| claimed(claim, field) && normal(field, claimed(claim, field)) != normal(field, values[field]) }
          # A website left out takes its domain with it.
          strip = stale.flat_map { |field| field == "website" ? %w[website domain] : keys(field) } & claim.payload.keys
          # Nothing left that he picked: closed, except the claim that proposed the company.
          if strip.any? && (claim.payload.keys - strip - IDENTITY).empty? && claim != primary
            left_out << claim.id
            next []
          end
          result = strip.any? ? DataQuality::Review.approve_without(claim.id, keys: strip, by:, reason: "Created in Today") : DataQuality::Review.approve([ claim.id ], by:, reason: "Created in Today").first
          result.errors
        else
          field = claim.kind.delete_prefix("organization_")
          next (left_out << claim.id) && [] if dropped.include?("#{field}:#{claim.payload[field]}")

          DataQuality::Review.approve([ claim.id ], by:, reason: "Created in Today").flat_map(&:errors)
        end
      end
      return errors if errors.any?

      DataQuality::Review.reject(left_out, by:, reason: LEFT_OUT).flat_map(&:errors)
    end

    # What the claims didn't write as picked, and his corrections, onto the record, which publishes it.
    def write_values(values, by:)
      company.reload
      changes = values.each_with_object({}) do |(field, value), attributes|
        next if normal(field, value) == normal(field, record_value(field))
        # Every record has a status: none picked leaves it as it is.
        next if field == "status" && value.blank?

        if field == "hq"
          city, state = value.to_s.split(", ", 2)
          attributes.merge!("hq_city" => city, "hq_state" => state)
        elsif field == "ticker"
          exchange, ticker = value.to_s.split(": ", 2)
          attributes.merge!("exchange" => exchange, "ticker" => ticker)
        else
          attributes[field] = value
          # The domain came from the website: it goes with it, or domain lookups keep matching the wrong site.
          attributes["domain"] = nil if field == "website" && value.blank?
        end
      end
      return [] if changes.empty? && company.verification_status == "verified"

      DataQuality::Review.approve_fact(type: "Organization", id: company.id, by:, reason: "Created in Today", attributes: changes).errors
    end
end
