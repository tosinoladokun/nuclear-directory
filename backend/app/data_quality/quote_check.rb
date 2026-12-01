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

      return Source.where(id: source.id)
        .where("strpos(regexp_replace(sources.content_text, '[[:space:]]+', ' ', 'g'), ?) > 0", claim.quote.squish).exists?
    end
    check = DataQuality::Review.in_source(claim) || ->(quote) { source.content_text.to_s.include?(quote.to_s) }
    check.call(claim.quote)
  end

  # Checks these claims' quotes, each answer kept on its claim for in_source?. Small pages loaded without their text are
  # read a slice at a time (BATCH_BYTES, at least one page) and released after their claims are checked (Copilot, #1056).
  def self.check_all(claims)
    claims = Array(claims).reject { |claim| claim.instance_variable_defined?(:@quote_in_source) }
    reads, rest = claims.partition { |claim| needs_text?(claim) }
    rest.each { |claim| remember(claim) }
    slices(reads.group_by(&:source_id)).each do |slice|
      sources = slice.flat_map { |_, group| group.map(&:source) }
      Source.load_content(sources)
      slice.each { |_, group| group.each { |claim| remember(claim) } }
      Source.forget_content(sources)
    end
    claims
  end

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
