# Where a candidate disagrees with a value a human verified on its record.
# Verify sends such candidates to review; the admin shows both values before
# a human approves one (approving applies the source's value).
#
#   DataQuality::Differences.with_human_verified(candidate, record, directory:)
#   # => { "state" => ["NJ", "DE"] }   # [verified, this source]
module DataQuality::Differences
  # Compared per kind. Names aren't: spelling and legal-form variants are
  # expected, and aliases cover them.
  COMPARED = {
    # sec_cik: a company matched by name whose stored CIK differs from the
    # source's goes to review, not through as a conflict only approval would
    # see (#402). Equivalent CIKs ("320193" and "0000320193") compare equal.
    # eia_utility_id likewise (#382): a second EIA utility for one company
    # goes to review, never over the stored one.
    "organization" => %w[domain sec_cik eia_utility_id],
    # thermal_power_kw (#721): a research reactor's licensed power, kW thermal, compared as a number.
    # reactor_type, capacity_mw and the coordinates (#243): shown whatever the size; verify asks worth_review how much counts.
    "facility" => %w[nrc_docket eia_plant_id facility_type status city state country_code thermal_power_kw reactor_type capacity_mw latitude longitude],
    # A link's type and ends say which link it is; these are its details.
    "relationship" => %w[description started_on ended_on],
    "facility_relationship" => %w[ownership_pct description started_on ended_on],
    # Its link, type and external ID say which term it is; these are its values.
    "deal_term" => %w[amount_usd amount_offered_usd capacity_mw firm_mw term_years signed_on starts_on ends_on agreement conditions round status],
    # Its owner, docket and stage say which stage it is; these are its details (#650).
    "licensing_stage" => %w[design_name effective_on expires_on]
  }.freeze

  # The scale these are stored at (db/schema.rb), so 33.142 and 33.142000 are the same.
  SCALES = { "capacity_mw" => 2, "latitude" => 6, "longitude" => 6 }.freeze
  COORDINATES = %w[latitude longitude].freeze
  # A smaller change than this to a facility isn't a disagreement with what a person approved (Data Quality, 28 Dec 2026):
  # 1 MW, or 0.01 degrees (about 1 km) either way. Always against the published value, so small steps add up.
  WORTH_REVIEW = { "capacity_mw" => 1, "latitude" => BigDecimal("0.01"), "longitude" => BigDecimal("0.01") }.freeze

  # Values stored by key whose history is recorded under their column
  # (FactWriter writes the row it looks up: a facility's technology is
  # recorded as technology_id).
  AUDITED_AS = { "technology" => "technology_id", "role" => "role_id" }.freeze

  # record: a DirectoryClient::Record (or nil). Only a record a human
  # verified counts; anything else has no human value to protect.
  def self.with_human_verified(candidate, record, directory:)
    return {} unless record && record.verification_status == "verified" && record.verified_by.to_s.start_with?("human:")

    both = COMPARED.fetch(candidate.kind, []).each_with_object({}) do |name, values|
      stored = comparable(name, record.values ? record.values[name] : record.public_send(name), directory:)
      incoming = comparable(name, incoming_value(candidate, name), directory:)
      values[name] = [ stored, incoming ] unless stored.blank? || incoming.blank?
    end
    differing = both.reject { |name, (stored, incoming)| stored == incoming || rounds_to?(name, stored, incoming_value(candidate, name)) }.keys
    # A place is its two coordinates: when one differs, both are shown.
    differing |= COORDINATES if differing.intersect?(COORDINATES)
    both.slice(*(both.keys & differing))
  end

  # The differences big enough to go to a person as a disagreement: a facility's capacity or place that moved
  # less than WORTH_REVIEW is left to the verifier's recommendation, which still shows both values (#243).
  def self.worth_review(differences, candidate)
    return differences unless candidate.kind == "facility"

    small = WORTH_REVIEW.keys.select { |name| differences[name] && small?(name, *differences[name]) }
    small -= COORDINATES unless (COORDINATES & differences.keys - small).empty?
    differences.except(*small)
  end

  # A source that gives fewer decimals than are stored (EIA's 33.142 for 33.142011) agrees when ours rounds to
  # its precision, as FactWriter#confirm has it. Never for a difference worth a review ("33" for 33.142011).
  # incoming: as the claim gives it, since "33.000" is more precise than "33".
  def self.rounds_to?(name, stored, incoming)
    return false unless SCALES.key?(name) && small?(name, stored, incoming)

    places = incoming.to_s.strip[/\.(\d+)\z/, 1].to_s.length
    BigDecimal(stored).round(places) == BigDecimal(incoming.to_s)
  end

  # Whether two values are numbers closer than WORTH_REVIEW. A value that isn't a number ("N/A") never is, so a person sees it.
  def self.small?(name, stored, incoming)
    numbers = [ stored, incoming ].map { |value| BigDecimal(value.to_s, exception: false) }
    numbers.all? && (numbers.first - numbers.last).abs < WORTH_REVIEW.fetch(name)
  end

  # The differences, unless every value the candidate would change is one
  # the pipeline wrote from the candidate's own kind of source: then {}
  # (Data Quality, 17 Oct). Every field approval would write counts, not
  # only the compared ones: coordinates, a company's description, and a
  # clear (a key with no value) too, so a value a person set or cleared
  # stays theirs. A field it can't compare keeps the conflict. A field counts as the pipeline's
  # when the latest event that changed it is an approval of a candidate
  # from the same kind of source, not edited first. Any other writer makes
  # it a person's: a seed, an admin edit, a repair, a merge, an edited
  # approval, another source. A blank no one ever wrote is no one's. One
  # person's field keeps them all, so a mixed claim stays a conflict.
  # Identity keys: a different one is a different company, or a second ID
  # for one, so it always goes to a person, whoever wrote the first (#382).
  IDENTITY_KEYS = %w[sec_cik eia_utility_id].freeze

  def self.written_by_person(differences, candidate, record, directory:)
    return differences if differences.empty?

    identity = differences.slice(*IDENTITY_KEYS)
    return identity if identity.any?

    # A difference may be in a field the payload names another way (a
    # domain from a website), so the differences count too.
    # A coordinate shown only beside the other one that changed isn't a change (#243).
    changed = differences.reject { |_, (stored, incoming)| stored == incoming }
    pipeline_written?(candidate, record, directory:, also: changed.transform_values(&:first)) ? {} : differences
  end

  # Whether every field approving the candidate would change was last
  # written by the pipeline from its own kind of source (the rule above).
  # also: more fields to count, { name => stored value }.
  def self.pipeline_written?(candidate, record, directory:, also: {})
    fields = changing(candidate, directory.fact(type: record.type, id: record.id)&.values, directory:) or return false
    # Newest first, so find gives each field's latest write.
    history = directory.verification_history(type: record.type, id: record.id)
    evidence = directory.evidence(type: record.type, id: record.id)
    also.merge(fields).all? do |name, stored|
      column = AUDITED_AS.fetch(name, name)
      index = history.index { |event| event.changed_values.to_h.key?(column) }
      index ? pipeline_write?(history[index], history.first(index), candidate, evidence) : stored.blank?
    end
  end

  # What approving the candidate would change on its record:
  # { name => [stored, incoming] }, or nil when a field can't be compared.
  def self.changes(candidate, record, directory:)
    fields = changing(candidate, directory.fact(type: record.type, id: record.id)&.values, directory:) or return
    fields.to_h { |name, stored| [ name, [ stored, candidate.payload[name] ] ] }
  end

  # Each field approving the candidate would change: { name => stored value },
  # from every key DirectoryClient#write_fact writes. A key left out isn't
  # written; a key with no value clears the field. A matched record keeps
  # its name, and aliases are only ever added. nil when a field can't be
  # compared (it isn't one the record stores).
  def self.changing(candidate, stored, directory:)
    return unless stored

    # A matched record keeps its name, except for Data Quality's name proposal (#1000), whose name is the change (Copilot).
    kept = directory.respond_to?(:proposed_name?) && directory.proposed_name?(candidate) ? [ "aliases" ] : [ "name", "aliases" ]
    written = candidate.payload.except(*DataQuality::DirectoryClient::WRITE_SKIPPED, *kept)
    # On a deal term the verb names its link, as its ends do; it's never written (DirectoryClient#write_fact).
    written.delete("relationship_type") if candidate.kind == "deal_term"
    written.each_with_object({}) do |(name, incoming), fields|
      return unless stored.key?(name)
      next if same?(name, stored[name], incoming, directory:)

      fields[name] = stored[name]
    end
  end

  # Numbers compare as numbers (40.123 is 40.123000), the rest as compared above.
  def self.same?(name, stored, incoming, directory:)
    if stored.is_a?(Numeric) && (number = BigDecimal(incoming.to_s, exception: false))
      return BigDecimal(stored.to_s) == number
    end

    comparable(name, stored, directory:) == comparable(name, incoming, directory:)
  end

  # An unedited approval of a claim from the candidate's kind of source.
  # Approvals record whether they were edited; older ones are told by their
  # evidence, and only when it can still be read as theirs: it has a
  # confidence (an edited approval stored none) and their run, and no later
  # approval used the same source and quote (it would have replaced both).
  def self.pipeline_write?(event, newer, candidate, evidence)
    context = event.context.to_h
    writer = context["candidate_id"] && Candidate.includes(:source).find_by(id: context["candidate_id"])
    return false unless writer && writer.source.source_kind == candidate.source.source_kind
    return context["edited"] == false if context.key?("edited")

    row = evidence.find { |item| item.source_id == writer.source_id && item.quote == writer.quote }
    return false unless row&.confidence && context["crawl_run_id"] && row.crawl_run_id == context["crawl_run_id"]

    later = newer.filter_map { |e| e.context.to_h["candidate_id"] }
    Candidate.where(id: later, source_id: writer.source_id, quote: writer.quote).none?
  end

  # "human-verified state is NJ; this source says DE"
  def self.describe(differences)
    differences.map do |name, (stored, incoming)|
      "human-verified #{DataQuality::Claim::LABELS.fetch(name) { name.humanize(capitalize: false) }} is #{stored}; this source says #{incoming}"
    end
      .join("; ")
  end

  # An organization's domain may arrive as domain or only as website.
  def self.incoming_value(candidate, name)
    name == "domain" ? candidate.payload["domain"].presence || candidate.payload["website"] : candidate.payload[name]
  end

  # Values compare as the directory stores them: text stripped, country
  # codes upcased, domains as hosts ("https://WWW.TerraPower.com/news" is
  # "terrapower.com"), percentages as numbers (40 is 40.0), CIKs normalized
  # to 10 zero-padded digits ("320193" is "0000320193", #402).
  def self.comparable(name, value, directory:)
    if %w[ownership_pct amount_usd amount_offered_usd capacity_mw thermal_power_kw firm_mw term_years].include?(name) && (number = BigDecimal(value.to_s, exception: false))
      number = number.round(SCALES[name]) if SCALES.key?(name)
      return number.to_s("F").delete_suffix(".0")
    end
    if COORDINATES.include?(name) && (number = BigDecimal(value.to_s, exception: false))
      return number.round(SCALES[name]).to_s("F").delete_suffix(".0")
    end
    return value.to_s.strip.upcase if name == "country_code"
    return directory.normalize_cik(value).to_s if name == "sec_cik"
    return directory.normalize_eia_utility_id(value).to_s if name == "eia_utility_id"
    return value.to_s.strip unless name == "domain" && value.present?

    text = value.to_s.strip
    host = URI.parse(text.match?(%r{\A[a-z][a-z0-9+.-]*://}i) ? text : "https://#{text}").host
    host.to_s.downcase.delete_prefix("www.")
  rescue URI::InvalidURIError
    text.downcase.delete_prefix("www.")
  end
  private_class_method :changing, :same?, :pipeline_write?, :incoming_value, :comparable, :rounds_to?, :small?
end
