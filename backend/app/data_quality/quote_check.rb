# Whether a claim's quote is still in its page, for pages that list many claims (the owner's inbox, its field claims and
# companions): the same check as DataQuality::Review.in_source, without reading every page's stored text in.
# Infra, 1 Dec: /admin/inbox held 57 MB of page text and prod was killed out of memory.
#
# - A large page (LARGE_PAGE, its text in bytes) is never read in. Plain text (a PDF's, a file's) is checked in the
#   database, whitespace runs as one space as its visible text has them; a large HTML page isn't checked here at all, since
#   its visible text drops scripts and tags (Plugin#visible_text): its claim is decided on its own row, never ticked.
# - Small pages needed together are read in one query (prefetch).
# Approving a claim always checks its quote again in full (Review.approve_one).
module DataQuality::QuoteCheck
  LARGE_PAGE = 2 * 1024 * 1024
  # As Plugin#visible_text tells an HTML snapshot.
  HTML = /<(!doctype html|html|head|body|table)\b/i

  def self.in_source?(claim)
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

  # Reads the small pages these claims' checks will need, in one query.
  def self.prefetch(claims)
    Source.load_content(Array(claims).select { |claim| claim.quote.present? && claim.source && !(large?(claim.source) && default_check?(claim.source)) }.map(&:source))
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
