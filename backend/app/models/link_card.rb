# The link-preview image for a page (#245), in the site's look: a 1200×630
# off-white card with the wordmark on a black band, then one short line with
# its icon, and the name. Nothing else: as little text as possible (Tosin,
# 28 Dec 2026).
#
#   card = LinkCard.for_plant(PlantProfile.find("plant-vogtle"))
#   card.digest  # a hash of everything drawn: the card's URL and cache key
#   card.png     # rasterized from SVG outlines by libvips; no fonts, no browser
#
# Only published facts go on a card, and a missing one is left off. Text is
# drawn from glyph outlines exported from the site's fonts
# (script/build_og_glyphs.py), measured with their advance widths and kerning.
# Every size is the CSS size a page would use for the same text.
class LinkCard
  WIDTH, HEIGHT = 1200, 630
  # The light theme's tokens (tokens.css), which an image can't read. The paper is off-white, as on the social images.
  INK, PAPER = "#0a0a0a", "#f7f7f5"
  CATEGORY_COLORS = {
    "utilities" => "#07618f", "reactor-developers" => "#71448b", "fuel" => "#7b5100", "components" => "#4c5d6e",
    "waste-decommissioning" => "#5d600a", "services" => "#036966", "power-buyers" => "#8c395e", "investors" => "#2c6a31",
    "government-research" => "#4e5492"
  }.freeze
  BAND_HEIGHT = 116
  PAD_TOP, PAD_SIDE, PAD_BOTTOM = 46, 72, 50
  TEXT_WIDTH = WIDTH - 2 * PAD_SIDE
  NAME_SIZES = [ 168, 140, 118, 100, 82 ].freeze
  TAGLINE = "Who's behind the Nuclear Supply Chain" # Tosin's wording (#216), capitals included
  # Bumped when the layout changes, so every card is drawn again.
  VERSION = 3

  # line: the words over the name; icon: an icons/nd name and icon_color its
  # colour, drawn beside the line and never without it; name: in the display
  # font; name_sizes: the steps tried for it (the default card's is fixed);
  # alt: alt text to use instead of the card's own words.
  attr_reader :line, :icon, :icon_color, :name, :name_sizes

  def initialize(name:, line: nil, icon: nil, icon_color: INK, name_sizes: NAME_SIZES, alt: nil)
    @line, @name, @name_sizes, @alt = line, name, name_sizes, alt
    @icon, @icon_color = icon, icon_color if line
  end

  def self.helpers = ApplicationController.helpers

  def self.for_plant(profile)
    type = helpers.facility_type_label(profile.facility_type)
    # "Waynesboro, GA" when a source names the town (#225); otherwise the state's full name.
    where = profile.city.present? ? helpers.place(profile.city, profile.state) : US_STATES[profile.state.to_s] || profile.state.presence
    line = [ type, where ].compact.join(" · ").presence
    # A power plant keeps the plain plant icon; any other site has the one its page and lists show.
    icon = profile.facility_type.to_s == "power_reactor" ? "site-plant" : helpers.site_icon_name(profile.facility_type, status: profile.status)
    new(icon:, line:, name: profile.name)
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
    line = [ kind, place ].compact.join(" · ").presence
    new(**category_icon(bucket), line:, name: profile.name)
  end

  def self.for_category(category, count)
    line = category.plants ? helpers.pluralize(count, "plant or site", plural: "plants and sites") : helpers.pluralize(count, "company", plural: "companies")
    new(**category_icon(category), line:, name: category.name)
  end

  def self.default
    new(name: TAGLINE.tr("'", "’"), name_sizes: [ 102 ], alt: TAGLINE)
  end

  # No category, no icon. Plants and sites has no colour of its own.
  def self.category_icon(category)
    return {} unless category

    { icon: category.plants ? "site-plant" : "bucket-#{category.key}", icon_color: CATEGORY_COLORS.fetch(category.key, INK) }
  end
  private_class_method :category_icon

  def to_h = { v: VERSION, line:, icon:, icon_color:, name:, name_sizes: }

  def digest = @digest ||= Digest::SHA256.hexdigest(to_h.to_json)[0, 16]

  # What the image shows: "Plant Vogtle: Power plant · Waynesboro, GA." The default card gives its own.
  def alt
    return @alt if @alt

    text = [ name, line ].compact.join(": ")
    text.end_with?(".") ? text : "#{text}."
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
    draw_line(parts) if line
    draw_name(parts)
    %(<svg xmlns="http://www.w3.org/2000/svg" width="#{WIDTH}" height="#{HEIGHT}" viewBox="0 0 #{WIDTH} #{HEIGHT}">#{parts.join}</svg>)
  end

  private
    LINE = { font: :text, size: 38 }.freeze
    LINE_HEIGHT = 60 # the icon's
    ICON_SIZE, ICON_GAP = 60, 20
    NAME = { font: :display, tracking: -0.018 }.freeze
    NAME_LEADING = 1.12 # a g's or y's tail clears an h or a slash on the line below
    NAME_OUTDENT = 4 # the display font's capitals start a little inside their box
    NAME_LIFT = 6 # with no line over it, the name sits this much above the middle
    NAME_MARGIN = 22 # at least, above and below the name
    WORDMARK_WIDTH = 420
    TOP = BAND_HEIGHT + PAD_TOP
    BOTTOM = HEIGHT - PAD_BOTTOM

    WORDMARK = Rails.root.join("app/views/shared/_wordmark.html.erb")
    ICONS = Rails.root.join("app/assets/images/icons/nd")
    private_constant(*%i[LINE NAME WORDMARK ICONS])

    # The header's own wordmark, centred in the band.
    def draw_wordmark(parts)
      _, width, height, outline = WORDMARK.read.match(/viewBox="0 0 (\d+) (\d+)".*?<path [^>]*?\bd="([^"]+)"/m).to_a
      scale = WORDMARK_WIDTH / width.to_f
      top = (BAND_HEIGHT - height.to_i * scale) / 2
      parts << %(<path transform="translate(#{PAD_SIDE} #{top.round(2)}) scale(#{scale.round(6)})" fill="#{PAPER}" d="#{outline}"/>)
    end

    def draw_line(parts)
      x = PAD_SIDE
      if icon
        parts << ICONS.join("#{icon}.svg").read.strip
          .sub("<svg ", %(<svg x="#{x}" y="#{TOP}" width="#{ICON_SIZE}" height="#{ICON_SIZE}" color="#{icon_color}" ))
        x += ICON_SIZE + ICON_GAP
      end
      draw_text(parts, Font.fit(line, PAD_SIDE + TEXT_WIDTH - x, **LINE), x, TOP + LINE_HEIGHT / 2.0, LINE)
    end

    # The name, centred in the space left under the line.
    def draw_name(parts)
      size, lines = name_lines
      line_height = size * NAME_LEADING
      center = (name_top + BOTTOM) / 2.0 - (line ? 0 : NAME_LIFT)
      top = center - lines.size * line_height / 2
      lines.each_with_index { |text, i| draw_text(parts, text, PAD_SIDE - NAME_OUTDENT, top + line_height * (i + 0.5), NAME.merge(size:)) }
    end

    def draw_text(parts, text, x, center, style)
      parts << Font.path(text, x, Font.centered_baseline(center, **style), fill: INK, **style)
    end

    def name_top = line ? TOP + LINE_HEIGHT : TOP

    # The largest step at which the name fits two lines and keeps NAME_MARGIN
    # clear above and below, else three lines at the smallest. Only a name
    # longer than that is cut, with "…".
    def name_lines
      room = BOTTOM - name_top - 2 * NAME_MARGIN
      name_sizes.each do |size|
        lines = Font.wrap(name, TEXT_WIDTH, **NAME, size:)
        next unless lines && lines.size <= (size == name_sizes.last ? 3 : 2) && lines.size * size * NAME_LEADING <= room

        return [ size, Font.balance(lines, **NAME, size:) ]
      end
      size = name_sizes.last
      style = NAME.merge(size:)
      lines = Font.wrap(name, TEXT_WIDTH, hard: true, **style)
      # A word wider than a line is cut too.
      shown = lines.first(3).map { |text| Font.fit(text, TEXT_WIDTH, **style) }
      shown[-1] = Font.fit(lines[2..].join(" "), TEXT_WIDTH, force_ellipsis: true, **style) if lines.size > 3
      [ size, shown ]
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
