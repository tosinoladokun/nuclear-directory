# The link-preview image for a page (#245), in the site's look: a 1200×630
# off-white card with the wordmark on a black band, then a label with its
# icon, the name, and the facts. Design's spec, approved by Tosin 28 Dec 2026.
#
#   card = LinkCard.for_plant(PlantProfile.find("plant-vogtle"))
#   card.digest  # a hash of everything drawn: the card's URL and cache key
#   card.png     # rasterized from SVG outlines by libvips; no fonts, no browser
#
# Only published facts go on a card, and a missing one is left off (never 0
# or "unknown"). Text is drawn from glyph outlines exported from the site's
# fonts (script/build_og_glyphs.py), measured with their advance widths and
# kerning. Every size is the CSS size a page would use for the same text.
class LinkCard
  WIDTH, HEIGHT = 1200, 630
  # The light theme's tokens (tokens.css), which an image can't read. The paper is off-white, as on the social images.
  INK, PAPER, MUTED = "#0a0a0a", "#f7f7f5", "#525252"
  CATEGORY_COLORS = {
    "utilities" => "#07618f", "reactor-developers" => "#71448b", "fuel" => "#7b5100", "components" => "#4c5d6e",
    "waste-decommissioning" => "#5d600a", "services" => "#036966", "power-buyers" => "#8c395e", "investors" => "#2c6a31",
    "government-research" => "#4e5492"
  }.freeze
  BAND_HEIGHT = 116
  PAD_TOP, PAD_SIDE, PAD_BOTTOM = 46, 72, 50
  TEXT_WIDTH = WIDTH - 2 * PAD_SIDE
  NAME_SIZES = [ 168, 140, 118, 100, 82 ].freeze
  PLANT_NAME_SIZES = [ 160, *NAME_SIZES.drop(1) ].freeze # two lines of facts under it
  TAGLINE = "Who's behind the Nuclear Supply Chain" # Tosin's wording (#216), capitals included
  # Bumped when the layout changes, so every card is drawn again.
  VERSION = 2

  # icon: an icons/nd name and icon_color its colour; label: the line beside
  # it; name: up to max_lines lines in the display font; facts: the line at
  # the bottom; short_fact: a shorter first fact, drawn when the facts' first
  # doesn't fit whole (the alt text keeps facts); roles: who operates and owns
  # a plant ({ "Operated by" => names }), under the facts.
  # name_sizes: the steps tried for the name (the default card's is fixed).
  # alt: alt text to use instead of the card's own words.
  attr_reader :icon, :icon_color, :label, :name, :facts, :short_fact, :roles, :name_sizes, :max_lines

  def initialize(name:, icon: nil, icon_color: INK, label: nil, facts: nil, short_fact: nil, roles: {}, name_sizes: NAME_SIZES, max_lines: 2, alt: nil)
    @icon, @icon_color, @label, @name, @facts, @short_fact = icon, icon_color, label, name, facts, short_fact
    @roles, @name_sizes, @max_lines = roles.select { |_, names| names.any? }, name_sizes, max_lines
    @alt = alt
  end

  def self.helpers = ApplicationController.helpers

  def self.for_plant(profile)
    type = helpers.facility_type_label(profile.facility_type)
    # "Waynesboro, GA" when a source names the town (#225); otherwise the state's full name.
    where = profile.city.present? ? helpers.place(profile.city, profile.state) : US_STATES[profile.state.to_s] || profile.state.presence
    label = [ type, where ].compact.join(" · ").presence
    reactors = %w[power_reactor research_reactor].include?(profile.facility_type.to_s)
    capacity = "#{helpers.number_with_precision(profile.capacity_mw, precision: 2, strip_insignificant_zeros: true, delimiter: ",")} MWe" if profile.capacity_mw && profile.try(:shows_capacity?) != false
    noun = reactors ? "reactor" : "unit"
    statuses = profile.units.map(&:status)
    facts = [ helpers.units_summary(statuses, noun:), capacity ].compact.join(" · ").presence
    # "3 reactors, 2 operating" when the statuses don't fit the image whole.
    operating = statuses.count("operating")
    short = [ helpers.pluralize(statuses.size, noun), ("#{operating} operating" if operating.positive?) ].compact.join(", ") if statuses.any?
    roles = { "Operated by" => profile.current_companies_for("operates").map(&:name), "Owned by" => profile.current_companies_for("owns").map(&:name) }
    # A power plant keeps the plain plant icon; any other site has the one its page and lists show.
    icon = profile.facility_type.to_s == "power_reactor" ? "site-plant" : helpers.site_icon_name(profile.facility_type, status: profile.status)
    new(icon:, label:, name: profile.name, facts:, short_fact: short, roles:, name_sizes: PLANT_NAME_SIZES)
  end

  def self.for_company(profile)
    # The role behind its first bucket ("Reactor designer", not "Molten salt
    # coolant"). A bucket it's in through its links has no such role, so the
    # bucket's own name stands in ("Power plant owners and operators"), never a role
    # from a bucket it isn't in. With no bucket, its first role.
    bucket = profile.category
    keys = bucket&.role_keys.to_a
    role = profile.shown_roles.map(&:role).find { |r| ([ r.key, r.parent&.key ] & keys).any? }
    kind = if role then helpers.role_label(role)
    elsif bucket then bucket.name
    else profile.shown_roles.first&.role&.then { |r| helpers.role_label(r) }
    end
    # Only what the page shows: HQ when a source backs the company (CompanyProfile).
    place = helpers.location(profile.hq_city, profile.hq_state, country: (profile.try(:organization)&.country_code if profile.try(:sourced?) != false))
    label = [ kind, place ].compact.join(" · ").presence
    # Present tense, so only links in effect today (as on a plant's card).
    current = ->(link) { (link.started_on.nil? || link.started_on <= Date.current) && (link.ended_on.nil? || link.ended_on > Date.current) }
    # "Operates" only counts a plant that is operating today (a plant not operating, shut down or being decommissioned isn't "operated"; Holtec's Palisades).
    running = ->(link) { link.relationship_type != "operates" || link.facility.status.nil? || link.facility.status == "operating" }
    # A planned site isn't one it has yet (Commonwealth Fusion's Fall Line; DQ).
    links = ->(type) { profile.plant_links.select { |link| link.relationship_type == type && (link.facility.status || link.facility.parent&.status) != "planned" && current.call(link) && running.call(link) } }
    places = ->(type) { links.call(type).map { |link| link.facility.parent || link.facility }.uniq }
    operates, owns, deals = places.call("operates").size, places.call("owns").size, profile.signed_deals.size # signed deals, as the page's descriptions count them (#910)
    # "plant" only when every one is a power plant, else "site" (a fuel facility isn't a plant; the og text and the page say the same).
    noun = ->(type) { places.call(type).all? { |place| place.facility_type == "power_reactor" } ? "plant" : "site" }
    # "Owns" when no ownership link is a part share; "stakes in" once one is (an ownership_pct under 100; Energy Northwest owns Columbia outright; DQ).
    stakes = links.call("owns").any? { |link| link.ownership_pct && link.ownership_pct < 100 }
    facts = [ ("Operates #{helpers.pluralize(operates, noun.call('operates'))}" if operates.positive?),
              ("Owns #{'stakes in ' if stakes}#{helpers.pluralize(owns, noun.call('owns'))}" if owns.positive?),
              (helpers.pluralize(deals, "deal") if deals.positive?) ].compact.first(2).join(" · ").presence
    new(**category_icon(bucket), label:, name: profile.name, facts:)
  end

  def self.for_category(category, count)
    noun = category.plants ? helpers.pluralize(count, "plant or site", plural: "plants and sites") : helpers.pluralize(count, "company", plural: "companies")
    new(**category_icon(category), label: "Category", name: category.name, facts: noun)
  end

  def self.default
    new(name: TAGLINE.tr("'", "’"), facts: "Companies · plants and sites · deals", name_sizes: [ 102 ], max_lines: 3, alt: TAGLINE)
  end

  # No category, no icon. Plants and sites has no colour of its own.
  def self.category_icon(category)
    return {} unless category

    { icon: category.plants ? "site-plant" : "bucket-#{category.key}", icon_color: CATEGORY_COLORS.fetch(category.key, INK) }
  end
  private_class_method :category_icon

  def to_h = { v: VERSION, icon:, icon_color:, label:, name:, facts:, short_fact:, roles:, name_sizes:, max_lines: }

  def digest = @digest ||= Digest::SHA256.hexdigest(to_h.to_json)[0, 16]

  # "Plant Vogtle: Power plant · Georgia. 4 reactors · 4,530 MWe." The default card gives its own.
  def alt
    return @alt if @alt

    # Every name, as alt text isn't cut to a width.
    parties = roles.map { |role, names| "#{role} #{names.to_sentence(last_word_connector: ' and ')}" }.join(" · ")
    [ [ name, label ].compact.join(": "), parties, facts ].compact_blank.map { |part| part.end_with?(".") ? part : "#{part}." }.join(" ")
  end

  def png
    require "vips"
    # Active Storage blocks libvips's untrusted loaders, SVG among them, for
    # uploads. This SVG is drawn here from our own glyphs, so only the
    # in-memory SVG loader is allowed again; file loaders stay blocked.
    Vips.block("VipsForeignLoadSvgBuffer", false)
    Vips::Image.svgload_buffer(svg).write_to_buffer(".png", compression: 9)
  end

  def svg
    parts = [ %(<rect width="#{WIDTH}" height="#{HEIGHT}" fill="#{PAPER}"/>), %(<rect width="#{WIDTH}" height="#{BAND_HEIGHT}" fill="#{INK}"/>) ]
    draw_wordmark(parts)
    draw_label(parts)
    draw_name(parts)
    draw_bottom(parts)
    %(<svg xmlns="http://www.w3.org/2000/svg" width="#{WIDTH}" height="#{HEIGHT}" viewBox="0 0 #{WIDTH} #{HEIGHT}">#{parts.join}</svg>)
  end

  # The role line as drawn: as many names as fit, then "+ N".
  def role_text
    @role_text ||= fit_roles(roles) if roles.any?
  end

  private
    LABEL = { font: :text, size: 38 }.freeze
    NAME = { font: :display, tracking: -0.018 }.freeze
    NAME_LEADING = 1.02
    NAME_OUTDENT = 4 # the display font's capitals start a little inside their box
    NAME_MARGIN = 24 # at least, above and below the name
    FACTS = { font: :text, size: 42 }.freeze
    ROLE = { font: :text, size: 36 }.freeze
    ROLE_GAP = 12 # between the facts and the role line
    NO_FACTS_HEIGHT = 60 # kept free under a name with no facts
    ICON_SIZE, ICON_GAP = 60, 20
    WORDMARK_WIDTH = 420
    LABEL_TOP = BAND_HEIGHT + PAD_TOP
    BOTTOM = HEIGHT - PAD_BOTTOM

    WORDMARK = Rails.root.join("app/views/shared/_wordmark.html.erb")
    ICONS = Rails.root.join("app/assets/images/icons/nd")
    private_constant(*%i[LABEL NAME FACTS ROLE WORDMARK ICONS])

    # The header's own wordmark, centred in the band.
    def draw_wordmark(parts)
      _, width, height, outline = WORDMARK.read.match(/viewBox="0 0 (\d+) (\d+)".*?<path [^>]*?\bd="([^"]+)"/m).to_a
      scale = WORDMARK_WIDTH / width.to_f
      top = (BAND_HEIGHT - height.to_i * scale) / 2
      parts << %(<path transform="translate(#{PAD_SIDE} #{top.round(2)}) scale(#{scale.round(6)})" fill="#{PAPER}" d="#{outline}"/>)
    end

    def draw_label(parts)
      x = PAD_SIDE
      if icon
        parts << ICONS.join("#{icon}.svg").read.strip
          .sub("<svg ", %(<svg x="#{x}" y="#{LABEL_TOP}" width="#{ICON_SIZE}" height="#{ICON_SIZE}" color="#{icon_color}" ))
        x += ICON_SIZE + ICON_GAP
      end
      return unless label

      draw_text(parts, Font.fit(label, PAD_SIDE + TEXT_WIDTH - x, **LABEL), x, LABEL_TOP + ICON_SIZE / 2.0, INK, LABEL)
    end

    # The name, centred between the label and the facts.
    def draw_name(parts)
      size, lines = name_lines
      line_height = size * NAME_LEADING
      top = name_top + (name_bottom - name_top - lines.size * line_height) / 2
      lines.each_with_index { |line, i| draw_text(parts, line, PAD_SIDE - NAME_OUTDENT, top + line_height * (i + 0.5), INK, NAME.merge(size:)) }
    end

    # The facts, and the role line under them, ending at the bottom margin.
    def draw_bottom(parts)
      top = name_bottom
      bottom_lines.each do |text, style|
        height = Font.line_height(**style)
        draw_text(parts, text, PAD_SIDE, top + height / 2.0, MUTED, style)
        top += height + ROLE_GAP
      end
    end

    def draw_text(parts, text, x, center, fill, style)
      parts << Font.path(text, x, Font.centered_baseline(center, **style), fill:, **style)
    end

    def bottom_lines = [ ([ facts_drawn, FACTS ] if facts), ([ role_text, ROLE ] if role_text) ].compact

    # The space the name is centred in. A card with no label (the default) has the label's space too.
    def name_top = label || icon ? LABEL_TOP + ICON_SIZE : LABEL_TOP

    def name_bottom
      heights = bottom_lines.map { |_, style| Font.line_height(**style) }
      BOTTOM - (heights.any? ? heights.sum + ROLE_GAP * (heights.size - 1) : NO_FACTS_HEIGHT)
    end

    # The facts as drawn. Whole facts are dropped from the end before one is
    # cut ("Operates 1 plant", not "Operates 1 plant · Owns stakes in 2…"); a
    # first fact too long to fit whole gives way to short_fact ("3 reactors,
    # 2 operating").
    def facts_drawn
      shown = facts.split(" · ")
      shown[0] = short_fact if short_fact && Font.width(shown.first, **FACTS) > TEXT_WIDTH
      shown.pop while shown.size > 1 && Font.width(shown.join(" · "), **FACTS) > TEXT_WIDTH
      Font.fit(shown.join(" · "), TEXT_WIDTH, **FACTS)
    end

    # The largest step at which the name fits its lines and keeps NAME_MARGIN
    # above and below. At the smallest, the last line is cut with "…".
    def name_lines
      room = name_bottom - name_top - 2 * NAME_MARGIN
      name_sizes.each do |size|
        lines = Font.wrap(name, TEXT_WIDTH, **NAME, size:)
        return [ size, Font.balance(lines, **NAME, size:) ] if lines && lines.size <= max_lines && (lines.size * size * NAME_LEADING <= room || size == name_sizes.last)
      end
      size = name_sizes.last
      style = NAME.merge(size:)
      lines = Font.wrap(name, TEXT_WIDTH, hard: true, **style)
      # A word wider than a line is cut too; a single word has no second line.
      shown = lines.first(max_lines).map { |line| Font.fit(line, TEXT_WIDTH, **style) }
      shown[-1] = Font.fit(lines[(max_lines - 1)..].join(" "), TEXT_WIDTH, force_ellipsis: true, **style) if lines.size > max_lines
      [ size, shown ]
    end

    # "Operated by Southern Nuclear · Owned by Georgia Power + 3": every
    # name if they fit, else fewer with the rest counted. If one name each
    # is still too long, the longest is shortened with "…"; the counts stay.
    def fit_roles(roles)
      roles = roles.transform_values(&:dup)
      shown = roles.transform_values(&:size)
      done = []
      line = -> { roles.map { |role, names| [ "#{role} #{names.first(shown[role]).join(', ')}", ("+ #{names.size - shown[role]}" if shown[role] < names.size) ].compact.join(" ") }.join(" · ") }
      until Font.width(line.call, **ROLE) <= TEXT_WIDTH
        role = shown.select { |_, count| count > 1 }.max_by { |_, count| count }&.first
        if role
          shown[role] -= 1
        else
          # A word at a time from whichever name is longest now, each kept to
          # its first word at the least, until the whole line fits.
          longest = roles.keys.reject { |key| done.include?(key) }.max_by { |key| Font.width(roles[key].first, **ROLE) }
          # Each name down to one word and still too long: letters go,
          # from the widest name, down to one letter each.
          unless longest
            widest = roles.keys.max_by { |key| Font.width(roles[key].first, **ROLE) }
            letters = roles[widest].first.delete_suffix(Font::ELLIPSIS)
            break if letters.length <= 1

            roles[widest][0] = "#{letters[0...-1].rstrip}#{Font::ELLIPSIS}"
            next
          end

          words = roles[longest].first.delete_suffix(Font::ELLIPSIS).split
          next done << longest if words.size < 2

          roles[longest][0] = "#{words[0...-1].join(' ').sub(/[[:punct:]]+\z/, '')}#{Font::ELLIPSIS}"
        end
      end
      line.call
    end

  US_STATES = {
    "AL" => "Alabama", "AK" => "Alaska", "AZ" => "Arizona", "AR" => "Arkansas", "CA" => "California", "CO" => "Colorado",
    "CT" => "Connecticut", "DE" => "Delaware", "DC" => "District of Columbia", "FL" => "Florida", "GA" => "Georgia",
    "HI" => "Hawaii", "ID" => "Idaho", "IL" => "Illinois", "IN" => "Indiana", "IA" => "Iowa", "KS" => "Kansas",
    "KY" => "Kentucky", "LA" => "Louisiana", "ME" => "Maine", "MD" => "Maryland", "MA" => "Massachusetts",
    "MI" => "Michigan", "MN" => "Minnesota", "MS" => "Mississippi", "MO" => "Missouri", "MT" => "Montana",
    "NE" => "Nebraska", "NV" => "Nevada", "NH" => "New Hampshire", "NJ" => "New Jersey", "NM" => "New Mexico",
    "NY" => "New York", "NC" => "North Carolina", "ND" => "North Dakota", "OH" => "Ohio", "OK" => "Oklahoma",
    "OR" => "Oregon", "PA" => "Pennsylvania", "PR" => "Puerto Rico", "RI" => "Rhode Island", "SC" => "South Carolina",
    "SD" => "South Dakota", "TN" => "Tennessee", "TX" => "Texas", "UT" => "Utah", "VT" => "Vermont", "VA" => "Virginia",
    "WA" => "Washington", "WV" => "West Virginia", "WI" => "Wisconsin", "WY" => "Wyoming"
  }.freeze
end
