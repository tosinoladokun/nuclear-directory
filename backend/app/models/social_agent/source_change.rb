# Gives an approved post that is waiting for its day another source page, because the server can't open the one it has (#1112 did
# three by hand). GTM asks (POST /api/social/approved_drafts/:id/source); nothing but the address changes, and the old one is kept.
# The hashes the graders approved don't cover the source, so Data Quality's yes is asked for separately: a PASS of .approval_hash,
# which names this exact wording and this exact address. The page is opened here, by the live server, as the send will.
class SocialAgent::SourceChange
  Result = Data.define(:post, :errors, :codes)
  MAX = 2_000

  # What Data Quality records (POST /api/dq/social_approvals) to approve an address for a post: SHA-256 of the post's approved_sha256,
  # a line break, and the address exactly as GTM will send it.
  def self.approval_hash(approved_sha256, source_url) = Digest::SHA256.hexdigest("#{approved_sha256}\n#{source_url}")

  def self.call(...) = new(...).call
  class << self
    # nil: a new fetcher each time (one kept would remember a robots.txt it once couldn't read); tests set a stand-in.
    attr_accessor :fetcher
  end

  def initialize(post:, source_url:, by:)
    @post, @url, @by = post, source_url.to_s.strip, by
  end

  def call
    refusal = refused
    return result(refusal) if refusal
    # Outside the lock: a slow page never holds the row the morning run needs.
    problem = unreachable
    return result([ "source_unreachable", "the server can't open that page: #{problem}" ]) if problem

    # The clock is read again too: the page may have been slow enough for the post's day to come (Copilot).
    result(@post.with_lock { refused || change })
  end

  private
    def unreachable
      SocialAgent.source_problem(@post.dup.tap { |copy| copy.source_url = @url }, self.class.fetcher || DataQuality::Fetcher.new)
    rescue StandardError => error
      # An answer the fetcher can't read (not even HTTP): the send couldn't read it either (Copilot).
      Rails.error.report(error, context: { social_post: @post.id, step: "source change" })
      "it answered with something that can't be read"
    end

    # [code, message], or nil when the change is allowed.
    def refused
      return [ "not_waiting", "only an approved post waiting for its day can change its source (this one is #{@post.status})" ] unless @post.graded? && @post.status == "drafted" && @post.send_on
      return [ "too_late", "its day (#{@post.send_on}) has come: a source can be changed until the day before" ] unless @post.send_on > Time.current.in_time_zone(SocialAgent::ZONE).to_date
      return [ "source_url", "source_url must be a full https address" ] unless https?
      return [ "same_source", "that is already its source" ] if @url == @post.source_url
      return if SocialApproval.exists?(platform: @post.platform, slug: @post.subject.try(:slug).to_s, sha256: self.class.approval_hash(@post.approved_sha256, @url))

      [ "dq_approval", "Data Quality has not recorded a PASS for this address on this post (POST /api/dq/social_approvals, sha256 of approved_sha256 + line break + source_url)" ]
    end

    def change
      @post.update!(source_url: @url, source_changes: @post.source_changes + [ { "from" => @post.source_url, "to" => @url, "by" => @by, "at" => Time.current.utc.iso8601 } ])
      nil
    end

    def https?
      uri = URI.parse(@url)
      uri.is_a?(URI::HTTPS) && uri.host.present? && uri.userinfo.nil? && @url.length <= MAX
    rescue URI::InvalidURIError
      false
    end

    def result(error) = Result.new(post: @post, errors: [ error&.last ].compact, codes: [ error&.first ].compact)
end
