# Whether a claim's quote is still in its page, for pages that list many claims (the owner's inbox, its field claims and
# companions): the same check as DataQuality::Review.in_source, without reading every page's stored text in.
# Infra, 1 Dec: /admin/inbox held 57 MB of page text and prod was killed out of memory.
#
# - A large page (LARGE_PAGE, its text in bytes) is never read in. Plain text (a PDF's, a file's) is checked in the
#   database, whitespace runs as one space as its visible text has them; a large HTML page isn't checked here at all, since
#   its visible text drops scripts and tags (Plugin#visible_text): its claim is decided on its own row, never ticked.
# - Small pages a page checks together are read in slices of at most BATCH_BYTES (check_all), each slice's text released
#   once its quotes are checked, so however many claims wait, at most a slice of text is held at once.
# Approving a claim always checks its quote again in full (Review.approve_one).
module DataQuality::QuoteCheck
  LARGE_PAGE = 2 * 1024 * 1024
  # As Plugin#visible_text tells an HTML snapshot.
  HTML = /<(!doctype html|html|head|body|table)\b/i

  BATCH_BYTES = 8 * 1024 * 1024

  def self.in_source?(claim)
    return claim.instance_variable_get(:@quote_in_source) if claim.instance_variable_defined?(:@quote_in_source)
    return false if claim.quote.blank?

    source = claim.source
    if large?(source) && default_check?(source)
      return false if html?(source)

      return quotes_in_large_page(source.id, [ claim.quote.squish ]).any?
    end
    check = DataQuality::Review.in_source(claim) || ->(quote) { source.content_text.to_s.include?(quote.to_s) }
    check.call(claim.quote)
  end

  # Checks these claims' quotes, each answer kept on its claim for in_source?. Small pages loaded without their text are
  # read a slice at a time (with_text) and released after their claims are checked (Copilot, #1056). A large plain-text
  # page is checked in the database once for all its claims' quotes, not once a claim (Copilot).
  def self.check_all(claims)
    claims = Array(claims).reject { |claim| claim.instance_variable_defined?(:@quote_in_source) }
    large, claims_left = claims.partition { |claim| claim.quote.present? && in_database?(claim.source) }
    large.group_by(&:source_id).each do |source_id, group|
      found = quotes_in_large_page(source_id, group.map { |claim| claim.quote.squish }.uniq)
      group.each { |claim| claim.instance_variable_set(:@quote_in_source, found.include?(claim.quote.squish)) }
    end
    reads, rest = claims_left.partition { |claim| needs_text?(claim) }
    rest.each { |claim| remember(claim) }
    with_text(reads) { |slice| slice.each { |claim| remember(claim) } }
    claims
  end

  # Yields these claims a slice at a time (BATCH_BYTES of page text, at least one page), each slice's light-loaded pages
  # read in one uncached query and released after the block, so at most a slice of text is held at once.
  def self.with_text(claims)
    slices(Array(claims).group_by(&:source_id)).each do |slice|
      group = slice.flat_map(&:last)
      sources = group.map(&:source)
      Source.load_content(sources)
      yield group
      Source.forget_content(sources)
    end
  end

  # Which of these quotes a large page holds, whitespace runs as one space: one query, the page's text read once.
  def self.quotes_in_large_page(source_id, quotes)
    sql = Source.sanitize_sql_array([ "SELECT q FROM unnest(ARRAY[?]::text[]) AS q WHERE strpos((SELECT regexp_replace(content_text, " \
      "'[[:space:]]+', ' ', 'g') FROM sources WHERE id = ?), q) > 0", quotes, source_id ])
    Source.uncached { Source.connection.select_values(sql) }.to_set
  end

  # A large page checked in the database: plain text, read by a plug-in that reads a page's text as it is.
  def self.in_database?(source) = large?(source) && default_check?(source) && !html?(source)

  def self.remember(claim) = claim.instance_variable_set(:@quote_in_source, in_source?(claim))

  # A claim whose check reads its page's text, not yet in memory: a light-loaded page that isn't checked in the database.
  def self.needs_text?(claim)
    source = claim.source
    claim.quote.present? && source && source.has_attribute?(:content_bytes) && !source.instance_variable_defined?(:@content_text) &&
      !(large?(source) && default_check?(source))
  end

  # [[source_id, claims], …] slices of at most BATCH_BYTES of text (a larger page is a slice on its own).
  def self.slices(by_source)
    by_source.each_with_object([ [] ]) do |(id, group), slices|
      bytes = group.first.source.content_bytes.to_i
      slices << [] if slices.last.any? && slices.last.sum { |_, g| g.first.source.content_bytes.to_i } + bytes > BATCH_BYTES
      slices.last << [ id, group ]
    end.reject(&:empty?)
  end

  # { claim => block's answer } for every claim. A claim a hold reads its page for (Plugin.holds_by_text?;
  # Recommendations.source_hold?) is answered a slice of pages at a time, each slice's text let go after; the rest
  # without reading any page (Copilot, #1056).
  def self.map_with_holds(claims, &block)
    holds = Hash.new { |kinds, kind| kinds[kind] = holds_by_text?(kind) }
    held, rest = Array(claims).partition { |claim| claim.status_needs_review? && claim.source && holds[claim.source.source_kind] }
    answers = rest.index_with(&block)
    with_text(held) { |slice| slice.each { |claim| answers[claim] = block.call(claim) } }
    Array(claims).index_with { |claim| answers[claim] }
  end

  def self.holds_by_text?(kind)
    DataQuality::Plugin.for(kind).class.holds_by_text?
  rescue DataQuality::Plugin::UnknownSourceKind
    false
  end

  # A large HTML page: its quote isn't checked here, so its claim is decided on its own.
  def self.unchecked?(claim) = large?(claim.source) && default_check?(claim.source) && html?(claim.source)

  # Loaded without its text (Source.without_content), with its size.
  def self.large?(source) = source&.has_attribute?(:content_bytes) && source.content_bytes.to_i > LARGE_PAGE

  def self.html?(source) = source.has_attribute?(:content_head) && source.content_head.to_s.match?(HTML)

  # Plug-ins that read a page's text as it is; one with its own quote check reads its page as before.
  def self.default_check?(source)
    DataQuality::Plugin.for(source.source_kind).method(:quote_in_source?).owner == DataQuality::Plugin
  rescue DataQuality::Plugin::UnknownSourceKind
    false
  end
end
