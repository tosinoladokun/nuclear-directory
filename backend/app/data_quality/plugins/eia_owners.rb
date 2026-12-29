# Who owns each nuclear plant, from EIA's annual Form EIA-860 (#382): the
# generator file's ownership code and Schedule 4, "Ownership of Generators",
# read from the same yearly zip as EiaPlants (OwnerFile says how).
# - One "owns" claim per owner per plant, on the site found by EIA plant ID,
#   with the owner's share as ownership_pct, when every owner has the same
#   share of every unit. Where a share differs between units (Catawba), the
#   claims go on each unit instead, held for a person.
# - Each owner is a company claim too, found by EIA utility ID first, then
#   by name. A new owner is proposed under EIA's name, never published on its
#   own; Data Quality sets its brand name in review.
# - Held for a person, whatever the verifier says: a plant whose shares
#   don't add up to 100% ± 1, per-unit claims, and a new owner on a plant
#   that already has published owners. A change to a share a person set
#   goes to review as a difference, and an owner that leaves the file as a
#   dropped claim, as for every source.
#
# One source per yearly file, the zip's own address with "#owners" on the
# end, so it has its own snapshot, validators and once-a-day fetch.
class DataQuality::Plugins::EiaOwners < DataQuality::Plugin
  Plants = DataQuality::Plugins::EiaPlants
  ANCHOR = "#owners"
  # The shares at a plant may add up to this much off 100% and still be
  # published without a person (rounding in EIA's file).
  TOLERANCE = BigDecimal("1")
  # A first read would bring every plant's owners at once: at most this many
  # plants not proposed before are added a night (DQ, 19 Nov), the next ones
  # on later nights; plants proposed before are always read again.
  PLANTS_PER_NIGHT = 25
  # How Data Quality closes a copy of a claim (#996).
  DUPLICATE = /\A(?:Data Quality closed it: )?duplicate of claim/i

  def initialize(fetcher: DataQuality::Fetcher.new, directory: DataQuality::DirectoryClient.new, plants_per_night: PLANTS_PER_NIGHT)
    @fetcher = fetcher
    @directory = directory
    @plants_per_night = plants_per_night
  end

  def crawl(run)
    index = Source.find_or_create_by!(url: Plants::INDEX_URL) do |new_source|
      new_source.source_kind = Plants::INDEX_SOURCE_KIND
      new_source.title = "EIA-860 annual electric generator data page"
    end
    # Reported, so a failed fetch that falls back on an earlier copy still
    # shows on Today (as EiaPlants does).
    index_read = DataQuality::Snapshot.take(index, fetcher: @fetcher).to_s
    # Kept on the run even if it fails further on (SourceCatalog::HELPERS).
    run.update!(stats: run.stats.merge("index" => index_read))
    raise "EIA-860 page: #{index.status_reason || index.crawl_status}" unless index.crawl_ok? && index.content_text.present?

    file = Plants.latest_file_url(index.content_text) or raise "EIA-860 page: no yearly zip link found; the page may have changed"
    source = Source.find_or_create_by!(url: "#{file}#{ANCHOR}") do |new_source|
      new_source.source_kind = source_kind
      new_source.title = "EIA-860 annual generator ownership, #{year(file)}"
    end
    result = DataQuality::Snapshot.take(source, fetcher: @fetcher, binary: true, max_bytes: Plants::MAX_BYTES) do |bytes|
      OwnerFile.to_csv(OwnerFile.rows(bytes))
    end
    stats = { "index" => index_read, "file" => file, "snapshot" => result.to_s, "rows" => [ CSV.parse(source.reload.content_text.to_s).size - 1, 0 ].max,
      "superseded" => (supersede_older_files(source) if source.crawl_ok?), "copies_closed" => close_copies.nonzero? }.compact
    # Plants still waiting for their first night: read again tomorrow.
    if source.crawl_ok? && source.extracted_sha256.present?
      waiting = shares(source).keys - proposed_plants(shares(source)).to_a
      if waiting.any?
        source.update!(extracted_sha256: nil, extracted_rows_sha256: nil)
        stats["plants_waiting"] = waiting.size
      end
    end
    stats
  rescue OwnerFile::Unreadable => error
    source.update!(crawl_status: "needs_human", status_reason: "Couldn't read EIA-860's ownership: #{error.message}")
    { "index" => index_read, "file" => file, "snapshot" => "needs_human" }
  end

  def source_facts(source)
    return unless source.source_kind == source_kind

    "This is who owns each nuclear generator in EIA's annual Form EIA-860 file, kept to nuclear power plants in the " \
      "US. Every row is one generator and one of its owners. Columns, in order: #{OwnerFile::COLUMNS.values.join(', ')}. " \
      "Ownership is EIA's code: S means the owner named is the utility that reports the generator, and owns it alone " \
      "(100%), so Percent Owned is blank; J (jointly owned) and W (wholly owned by another company) rows come from " \
      "EIA-860 Schedule 4, where Percent Owned is the owner's share as a fraction (0.3 is 30%). When an owner has the " \
      "same share of every generator at a plant, that is its share of the plant."
  end

  def extract(source, _run)
    all = shares(source)
    done = proposed_plants(all)
    plants = all.select { |id, _| done.include?(id) }.merge(all.reject { |id, _| done.include?(id) }.sort_by { |id, _| id.to_i }.first(@plants_per_night).to_h)
    owners = plants.values.flat_map { |plant| plant[:rows] }.group_by { |row| row["owner_eia_utility_id"] }
    owners.map { |_, rows| owner_candidate(rows.first) } + plants.values.flat_map { |plant| link_candidates(plant) }
  end

  # Its hold reads the stored text (Plugin.holds_by_text?).
  def self.holds_by_text? = true

  # A person decides a claim whose shares don't add up, one on a unit, and a
  # new owner on a plant that already has published owners.
  def hold_for_review(candidate)
    return unless candidate.kind == "facility_relationship"

    facility = candidate.payload["facility"].to_h
    plant = shares(candidate.source).values.find do |each|
      each[:eia_plant_id] == facility["eia_plant_id"] || each[:units].key?(facility["name"])
    end
    return unless plant

    unless facility["eia_plant_id"]
      return "EIA gives this plant's owners different shares for each unit, so this claim is on the unit " \
        "(#{facility['name']}). Check that the unit matched is the one EIA means."
    end
    total = plant[:total]
    if (total - 100).abs > TOLERANCE
      return "The owners' shares at #{plant[:name]} add up to #{format_pct(total)}% in EIA's file, not 100%: " \
        "#{plant[:owners].map { |owner| "#{owner[:name]} #{format_pct(owner[:pct])}%" }.join(', ')}."
    end
    new_owner_reason(candidate)
  end

  # Each year's file is a source of its own; earlier years are earlier
  # editions of this one (Plugin#earlier_editions).
  def earlier_editions(source)
    current = year(source.url.delete_suffix(ANCHOR)).to_i
    Source.where(source_kind:).where.not(id: source.id).select { |other| year(other.url.delete_suffix(ANCHOR)).to_i < current }
      .sort_by { |other| year(other.url.delete_suffix(ANCHOR)).to_i }.map(&:id)
  end

  # An owns claim for a plant the directory doesn't have yet (Kemmerer)
  # waits indefinitely; it can't hide a dropped owner, so it doesn't stop the
  # dropped check. A company still being matched does.
  def blocks_dropped_check?(candidate)
    return true unless candidate.kind == "facility_relationship" && candidate.subject_id.nil?

    facility = candidate.payload["facility"].to_h
    if facility["eia_plant_id"].present?
      @directory.facility(eia_plant_id: facility["eia_plant_id"]).present?
    else
      facility["name"].blank? || @directory.facility(name: facility["name"]).present?
    end
  end

  # A row EIA's file repeats every night isn't proposed again while its claim
  # is open, or once it's rejected: a person's decision wins over a later read
  # (DQ, 27 Nov), except a copy closed as a duplicate, whose kept claim blocks
  # instead.
  # - An owns claim is the same when it says exactly the same. A published one
  #   (merged, confirmed) is read again, which is how it stays confirmed.
  # - An owner the directory can't place yet waits as one company claim
  #   (#996): the same EIA utility ID, or when either has none, the same name
  #   as the directory normalises it. One matched to a company goes on to
  #   Match, which keeps one per fact and replaces a quote the file no longer
  #   has (Match#settle).
  def earlier_claims(source)
    # Never a "dropped" item: it repeats an old claim to ask about its absence, and isn't a read of the row.
    source.candidates.where(kind: %w[organization facility_relationship], status: %w[new matched needs_review rejected])
      .where("candidates.review_origin IS DISTINCT FROM 'dropped'")
  end

  def waiting_claim(attrs, earlier_claims)
    kind = attrs[:kind].to_s
    payload = attrs[:payload].to_h
    earlier_claims.find do |claim|
      next false unless claim.kind == kind && claim.status.in?(%w[new matched needs_review rejected])
      next false if claim.status_rejected? && claim.notes.to_s.match?(DUPLICATE)

      kind == "organization" ? claim.subject_id.nil? && same_owner?(payload, claim.payload.to_h) : claim.payload == payload
    end
  end

  private
    def same_owner?(one, other)
      ids = [ one["eia_utility_id"], other["eia_utility_id"] ]
      return ids.first.to_s == ids.last.to_s if ids.all?(&:present?)

      names = [ one["name"], other["name"] ].map { |name| @directory.normalize_organization_name(name) }
      names.first.present? && names.first == names.last
    end

    def year(file) = file[Plants::FILE_LINK, 1]

    # Each plant in the source's rows: { plant id => { eia_plant_id:, name:,
    # rows:, owners: [{ id:, name:, pct:, rows: }], total:, per_unit:,
    # units: { "Catawba 1" => [{ id:, name:, pct:, row: }] } } }. Cached per snapshot.
    def shares(source)
      @shares ||= {}
      @shares[[ source.id, source.content_sha256 ]] ||= begin
        rows = CSV.parse(source.content_text.to_s, headers: true).map(&:to_h)
        rows.group_by { |row| row["eia_plant_id"] }.transform_values { |plant_rows| plant(plant_rows) }
      end
    end

    # EIA plant IDs this kind has already proposed owners for. A claim on a unit
    # (Catawba) carries the unit's name and no plant ID.
    def proposed_plants(plants)
      facilities = Candidate.joins(:source).where(sources: { source_kind: }, kind: "facility_relationship")
        .pluck(Arel.sql("COALESCE(candidates.payload->'facility'->>'eia_plant_id', candidates.payload->'facility'->'identify'->>'eia_plant_id'), " \
          "candidates.payload->'facility'->>'name'"))
      ids = facilities.filter_map(&:first).to_set
      units = facilities.filter_map { |id, name| name unless id }.to_set
      ids.merge(plants.filter_map { |id, plant| id if plant[:units].keys.any? { |unit| units.include?(unit) } })
    end

    # Copies of an open owns claim that earlier nights added (each read of a
    # per-unit plant made another). One stays for a person; the rest are closed.
    # Each source is locked before its claims, as a decision is, and read again
    # under the lock.
    def close_copies
      open = { kind: "facility_relationship", subject_id: nil, status: "needs_review" }
      Source.where(source_kind:, id: Candidate.where(open).select(:source_id)).order(:id).pluck(:id).sum do |id|
        Candidate.transaction do
          source = Source.lock.find(id)
          claims = source.candidates.where(open).order(:id).lock.to_a
          acted = DqAction.where(candidate_id: claims.map(&:id)).pluck(:candidate_id).to_set
          claims.group_by(&:payload).values.sum { |copies| close_group(source, copies, acted) }
        end
      end
    end

    # Never a copy a person or Data Quality has looked at, and one of those is
    # the one kept, else the first. If the file no longer has the kept claim's
    # quote (a column outside the claim was corrected), it takes a copy's.
    def close_group(source, copies, acted)
      return 0 if copies.size < 2

      seen, untouched = copies.partition { |c| c.reviewed_by || c.reopenings.present? || c.dq_recommendation || acted.include?(c.id) }
      kept = seen.first || untouched.shift
      unless quote_in_source?(source, kept.quote)
        current = untouched.reverse.find { |copy| quote_in_source?(source, copy.quote) }
        kept.update!(quote: current.quote, crawl_run_id: current.crawl_run_id) if current
      end
      untouched.each do |copy|
        copy.update!(status: "rejected", notes: "Duplicate of claim #{kept.id}: the same EIA-860 owner row, re-added by each daily crawl")
      end
      untouched.size
    end

    # An owner's share of the plant is its share of each unit when that's the
    # same for every unit; when it isn't (Catawba), the claims are per unit.
    def plant(rows)
      first = rows.first
      units_of_plant = rows.map { |row| row["generator_id"] }.uniq
      by_owner = rows.group_by { |row| row["owner_eia_utility_id"] }
      fraction = ->(row) { row["ownership"] == OwnerFile::SOLE ? BigDecimal("1") : BigDecimal(row["percent_owned"].presence || "0") }
      share_of = by_owner.transform_values { |owner_rows| owner_rows.to_h { |row| [ row["generator_id"], fraction.(row) ] } }
      per_unit = share_of.values.any? { |by_unit| units_of_plant.map { |unit| by_unit.fetch(unit, 0) }.uniq.size > 1 }
      owners = by_owner.map do |id, owner_rows|
        { id:, name: owner_rows.first["owner_name"], rows: owner_rows, pct: (share_of[id].values.first * 100).round(2) }
      end
      units = rows.group_by { |row| "#{row['plant_name']} #{row['generator_id']}" }.transform_values do |unit_rows|
        unit_rows.map { |row| { id: row["owner_eia_utility_id"], name: row["owner_name"], pct: (fraction.(row) * 100).round(2), row: } }
      end
      { eia_plant_id: first["eia_plant_id"], name: first["plant_name"], rows:, owners:, total: owners.sum { |owner| owner[:pct] },
        per_unit:, units: }
    end

    def owner_candidate(row)
      name = row["owner_name"]
      display = name == name.upcase ? name.titleize : name
      { kind: "organization", quote: line(row),
        payload: { "name" => display, "eia_utility_id" => row["owner_eia_utility_id"], "aliases" => ([ name ] if display != name) }.compact }
    end

    def link_candidates(plant)
      unless plant[:per_unit]
        facility = { "eia_plant_id" => plant[:eia_plant_id], "name" => plant[:name] }
        return plant[:owners].map { |owner| link(owner, facility, owner[:pct], owner[:rows].map { |row| line(row) }.join("\n")) }
      end

      plant[:units].flat_map do |unit_name, owners|
        owners.select { |owner| owner[:pct].positive? }.map { |owner| link(owner, { "name" => unit_name }, owner[:pct], line(owner[:row])) }
      end
    end

    def link(owner, facility, pct, quote)
      { kind: "facility_relationship", quote:,
        payload: { "organization" => { "name" => owner[:name], "eia_utility_id" => owner[:id] }, "facility" => facility,
          "relationship_type" => "owns", "ownership_pct" => pct.to_s("F").sub(/\.0\z/, "") } }
    end

    # A stored row as it reads in the source: the quote.
    def line(row) = row.values.to_csv.chomp

    def format_pct(value) = value.round(2).to_s("F").sub(/\.0\z/, "")

    # An owner not already among a plant's published owners, on a plant that
    # has some, is a person's call (a sale, or a new co-owner).
    def new_owner_reason(candidate)
      link = candidate.subject_id && @directory.fact(type: "FacilityRelationship", id: candidate.subject_id) or return
      return if @directory.published?(type: "FacilityRelationship", id: candidate.subject_id)

      owners = @directory.published_owner_ids(facility_id: link.values["facility_id"]) - [ link.values["organization_id"] ]
      return if owners.empty?

      "A new owner for a plant that already has published owners: approving adds #{candidate.payload.dig('organization', 'name')} " \
        "beside them. Check whether it bought a share, or a name changed."
    end

    # Once a newer yearly file is read, the older file's undecided claims are
    # withdrawn, and those waiting for a person are warned, as EiaPlants does.
    def supersede_older_files(source)
      older = Source.where(id: earlier_editions(source)).to_a
      return 0 if older.empty?

      Candidate.transaction do
        waiting = Candidate.where(source_id: older.map(&:id))
        waiting.where(status: "needs_review").where.not("notes LIKE ?", "%#{Plants::NEWER_FILE}%")
          .update_all([ "notes = COALESCE(notes || '. ', '') || ?, updated_at = ?", "#{Plants::NEWER_FILE}: #{source.title}", Time.current ])
        waiting.where(status: %w[new matched])
          .update_all(status: "rejected", notes: "Superseded by the newer #{source.title}", updated_at: Time.current)
      end
    end
end
