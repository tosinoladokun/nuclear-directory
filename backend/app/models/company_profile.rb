# Everything the company page shows (#42), published and sourced facts only
# (VOICE.md: if we can't source it, we don't publish it). Published means each
# model's .published scope (#87, #98): verified, and what it hangs on is
# published too, so unpublishing a company, partner or plant hides its facts
# here. Deals count only when the other company is published; plant links
# only when the plant is public (DirectoryListing#public_facilities). Fields stored on the company
# record (description, website, headquarters...) show only when the record
# has evidence of its own.
#
# Sources are numbered once, in reading order (description, key facts, deals,
# then plants), so chips and the source list agree.
class CompanyProfile
  # Lists longer than this collapse behind "Show all" (#90).
  VISIBLE_ITEMS = 6

  attr_reader :organization, :citations

  # nil unless the company exists and is published.
  def self.find(slug)
    organization = Organization.published.find_by(slug:)
    new(organization) if organization
  end

  def initialize(organization)
    @organization = organization
    @citations = CitationIndex.new
    @cited = {}
    number_sources
  end

  # "Latest" (#137): up to three approved news items about it, newest first. No news page: each links out.
  LATEST = 3
  def latest = @latest ||= NewsItem.latest_for(organization).limit(LATEST).to_a

  delegate :name, :slug, :verified_at, to: :organization

  # The record's own fields, only when a source backs them.
  def sourced? = defined?(@sourced) ? @sourced : (@sourced = organization.evidence.any?)
  %i[description website hq_city hq_state founded_year legal_name exchange ticker sec_cik].each do |field|
    define_method(field) { organization.public_send(field) if sourced? }
  end

  # A public company's listing (#874), shown only with a ticker, its exchange and its SEC CIK, each backed by evidence that covers
  # that field: a quote scoped to it, or an older record-wide one (fields nil). Evidence about another fact (an HQ, a description)
  # doesn't support a listing.
  LISTING_FIELDS = %w[exchange ticker sec_cik].freeze
  def listing? = LISTING_FIELDS.all? { |field| public_send(field).present? && field_sourced?(field) }

  def field_sourced?(field) = organization.evidence.any? { |row| row.fields.nil? || row.fields.include?(field) }

  # [[number, source], ...] for a fact on this page.
  def citations_for(fact) = @cited.fetch(fact) { [] }

  def roles
    @roles ||= sourced_only(organization.organization_roles.published.includes(:role, evidence: :source)).sort_by { |r| r.role.name }
  end

  # Roles to show: a general role is left out when a more specific one under
  # it is there too ("Molten salt coolant", not "Coolant, Molten salt coolant").
  def shown_roles
    parent_ids = roles.map { |r| r.role.parent_id }.compact
    roles.reject { |r| parent_ids.include?(r.role_id) }
  end

  def technologies
    @technologies ||= sourced_only(organization.organization_technologies.published.includes(:technology, evidence: :source)).sort_by { |t| t.technology.name }
  end

  # Deals in both directions, with the other company published (the scope
  # needs both ends published), except "subsidiary of" and "co-owns", which the key facts
  # show as the parent company, the co-owners and the joint ventures.
  def deals
    @deals ||= Relationship.published
      .where(from_organization: organization).or(Relationship.published.where(to_organization: organization))
      .where.not(relationship_type: %w[subsidiary_of co_owns])
      .includes(:from_organization, :to_organization, { deal_terms: { evidence: :source } }, evidence: :source).to_a
      .select { |deal| deal.evidence.any? }
      .sort_by { |deal| [ -(deal_date(deal)&.jd || 0), deal.relationship_type, other_party(deal).name ] }
  end

  # The short "what" of a deal row (#556): from its stored terms, else the
  # sourced phrase kept on the link, else nothing. Never guessed or cut from a description.
  def deal_line(deal)
    DealLine.for_terms(terms_of(deal), company: organization) || deal.short_phrase
  end

  # When the deal was signed or started: its newest term's date, else the link's own.
  def deal_date(deal)
    terms_of(deal).filter_map { |term| term.signed_on || term.starts_on }.max || deal.started_on
  end

  # The deals counted as deals: a framework or other non-binding one is
  # listed with its stage, never counted (#487).
  def counted_deals = deals.reject(&:stage)

  # How a description that isn't a signed deal starts (the connections map's rule, #363).
  NOT_SIGNED_DEAL = [ "MOU", "Framework", "Term sheet", "Binding term sheet", "Letter of intent", "Non-binding", "Preorder", "Option",
    "Conditional", "Announced plan", "Agreement to explore", "Partnership", "Strategic agreement", "Prepayment" ].freeze

  # The deals a count calls deals (DATA.md: a deal is a signed power deal): signed supply and power deals, as the
  # connections map counts arrows. A power deal with verified terms is signed when a term counts (agreement, status and
  # conditions say so), else its words must say "Signed"; any other deal unless it starts with an earlier stage or is
  # pending. A framework or MOU, an announced or conditional one, and any investment or funding (counted as investors) are
  # not. The page's descriptions and its card image all read this, so they never disagree (#910).
  def signed_deals
    @signed_deals ||= counted_deals.select do |deal|
      next false unless %w[supplies offtake_with].include?(deal.relationship_type)

      terms = deal.deal_terms.select { |term| term.verification_status == "verified" }
      text = deal.description.to_s.strip
      if deal.relationship_type == "offtake_with"
        terms.any? ? terms.any?(&:counted?) : text.match?(/\ASigned\b/i)
      else
        NOT_SIGNED_DEAL.none? { |label| text.match?(/\A#{Regexp.escape(label)}\b/i) } && !text.match?(/\bpending\b/i)
      end
    end
  end

  def parents
    @parents ||= Relationship.published.subsidiary_of.where(from_organization: organization)
      .includes(:to_organization, evidence: :source).select { |link| link.evidence.any? }
  end

  def subsidiaries
    @subsidiaries ||= Relationship.published.subsidiary_of.where(to_organization: organization)
      .includes(:from_organization, evidence: :source).select { |link| link.evidence.any? }
  end

  # The companies that own this joint venture together, and the joint ventures this company holds part of, as of today:
  # key facts show no dates, so a share sold or not yet held is left out (the connections map's rule).
  def co_owners
    @co_owners ||= Relationship.published.co_owns.where(to_organization: organization)
      .includes(:from_organization, evidence: :source).select { |link| held_today?(link) && link.evidence.any? }.sort_by { |link| link.from_organization.name }
  end

  def joint_ventures
    @joint_ventures ||= Relationship.published.co_owns.where(from_organization: organization)
      .includes(:to_organization, evidence: :source).select { |link| held_today?(link) && link.evidence.any? }.sort_by { |link| link.to_organization.name }
  end

  # Never a link that has ended: the page would list a plant under "as operator" years after its license moved.
  # One that hasn't started yet stays, as on a planned plant.
  def plant_links
    @plant_links ||= begin
      organization.facility_relationships.published
        .where(facility_id: DirectoryListing.new.public_facilities.select(:id))
        .where("facility_relationships.ended_on IS NULL OR facility_relationships.ended_on > ?", Date.current)
        .includes({ facility: [ { evidence: :source }, { parent: { evidence: :source } } ] }, { deal_terms: { evidence: :source } }, evidence: :source).to_a
        .select { |link| link.evidence.any? }
        .sort_by { |link| [ link.relationship_type, link.facility.name ] }
    end
  end

  # A plant's own type, status and place show beside a link only when the
  # plant is verified and has a source, which is then cited too.
  def plant_facts?(facility) = facility.verified? && facility.evidence.any?

  # The link's sources plus those of the plant facts shown with it.
  def plant_link_citations(link)
    site = link.facility.parent || link.facility
    [ link, link.facility, site ].uniq.flat_map { |fact| citations_for(fact) }.uniq(&:first)
  end

  # A link's published terms, loaded once for every deal on the page.
  def terms_of(link)
    @terms ||= DealTerm.published.includes(evidence: :source).where(link_type: "Relationship", link_id: Relationship.published
      .where(from_organization: organization).or(Relationship.published.where(to_organization: organization)).select(:id))
      .select { |term| term.evidence.any? }.group_by(&:link_id)
    @terms.fetch(link.id, [])
  end

  # The first category of each deal's other company, looked up once for the page.
  def partner_category(company)
    @partner_categories ||= Bucket.firsts(deals.map { |deal| other_party(deal) })
    @partner_categories[company.id]
  end

  # A deal's sources: its own, then those of the terms that supply its short line or date.
  def deal_citations(deal)
    ([ deal ] + terms_of(deal)).flat_map { |fact| citations_for(fact) }.uniq(&:first)
  end

  def other_party(deal) = deal.from_organization_id == organization.id ? deal.to_organization : deal.from_organization

  def aliases
    return [] unless sourced?

    @aliases ||= organization.aliases.map(&:alias).reject { |name| OrganizationAlias.normalize(name) == OrganizationAlias.normalize(organization.name) }
  end

  # Every bucket the company is in (#281), by the same rules as the
  # directory (Bucket), in display order.
  def buckets = @buckets ||= Bucket.for(organization)

  # Its first bucket, where only one label fits: the breadcrumb, its link card.
  def category = buckets.first

  # Fields DESIGN.md marks "must" that this company doesn't have yet.
  def missing_fields
    [ ("One-line description" if description.blank?), ("Headquarters" if hq_city.blank? && hq_state.blank?) ].compact
  end

  # The record's own evidence backs its description and headquarters.
  def description_citations = description.present? ? citations_for(organization) : []

  # The facts the line under the key facts may name (#407): of :headquarters
  # and :legal_name, those shown that one of the record's own quotes states.
  # Checked as the page is drawn, so a value edited since stops being named.
  def quoted_facts
    @quoted_facts ||= begin
      quotes = sourced? ? organization.evidence.map(&:quote).compact : []
      [ (:headquarters if Directory::QuoteBacking.place?(quotes, city: hq_city, state: hq_state)),
        (:legal_name if Directory::QuoteBacking.contains?(quotes, legal_name)) ].compact
    end
  end

  private
    def held_today?(link)
      (link.started_on.nil? || link.started_on <= Date.current) && (link.ended_on.nil? || link.ended_on > Date.current)
    end

    # The company record's own evidence backs its description and the key
    # facts stored on it (website, aliases, legal name, headquarters, founded).
    def number_sources
      # The record's own evidence with its sources, in one query rather than one per quote.
      ActiveRecord::Associations::Preloader.new(records: [ organization ], associations: { evidence: :source }).call
      cite(organization) if description.present? || website.present? || aliases.any? || legal_name.present?
      shown_roles.each { |role| cite(role) }
      technologies.each { |technology| cite(technology) }
      cite(organization) if hq_city.present? || hq_state.present? || founded_year.present? || listing?
      (parents + subsidiaries + co_owners + joint_ventures).each { |link| cite(link) }
      deals.each do |deal|
        cite(deal)
        terms_of(deal).each { |term| cite(term) }
      end
      plant_links.each do |link|
        cite(link, also: link.stage ? link.deal_terms.select(&:verified?).flat_map(&:evidence) : [])
        [ link.facility, link.facility.parent ].compact.each { |facility| cite(facility) if plant_facts?(facility) }
      end
    end

    def sourced_only(records) = records.select { |record| record.evidence.any? }

    def cite(fact, also: [])
      @cited[fact] = citations.cite(fact.evidence.to_a + also, checked: fact.try(:verified_at))
    end
end
