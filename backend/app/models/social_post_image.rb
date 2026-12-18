# The picture of an approved social post (#1062): a PNG, 4:5 (about 1080×1350), kept by its hash so the same bytes are one row, and served
# at /social-images/<hash>.png for Buffer to read. Never changed: a different picture is a different hash and needs a new approval.
class SocialPostImage < ApplicationRecord
  # Small on purpose: the database is shared and 1 GB. GTM exports optimised PNGs.
  MAX_BYTES = 2.megabytes
  # An unsent draft keeps its picture this long.
  DRAFT_KEEPS = 14.days
  SIGNATURE = "\x89PNG\r\n\x1a\n".b
  # 4:5, from 800 pixels wide up to double the usual 1080.
  WIDTHS = (800..2160)

  validates :sha256, format: { with: /\A\h{64}\z/ }

  def self.sha256(bytes) = Digest::SHA256.hexdigest(bytes)
  def self.path(sha256) = "/social-images/#{sha256}.png"
  def self.url(sha256) = "#{SocialAgent::SITE}#{path(sha256)}"

  scope :with_data, -> { where.not(data: nil) }

  # The picture's bytes are needed only while a post can still send it: Buffer takes its own copy when the post is sent. Cleared (the row keeps its hash, size and
  # when) once every post using it is sent and read back, or turned down, cancelled, failed, or a draft that is 14 days old and past its day. Run with the sync.
  def self.sweep(now: Time.current)
    today = now.in_time_zone(SocialAgent::ZONE).to_date
    live = SocialPost.where.not(image_sha256: nil).where(status: %w[sending queued unknown])
      .or(SocialPost.where.not(image_sha256: nil).where(status: "drafted").where("created_at > ? OR send_on >= ?", now - DRAFT_KEEPS, today))
    # A picture no post has taken up yet is kept for the day it is saved in.
    with_data.where.not(sha256: live.select(:image_sha256)).where("created_at < ?", now - 1.hour).update_all(data: nil, cleared_at: now, updated_at: now)
  end

  # What is wrong with these bytes as a post picture, or nil: { width:, height: } read from the PNG's own header.
  def self.problem(bytes)
    return "the image is empty" if bytes.blank?
    return "the image is over #{MAX_BYTES / 1.megabyte} MB (export an optimised PNG)" if bytes.bytesize > MAX_BYTES
    return "the image isn't a PNG" unless bytes.bytesize >= 24 && bytes.b.start_with?(SIGNATURE) && bytes.b[12, 4] == "IHDR"

    # The whole file is decoded, so a header with no picture behind it is refused too.
    begin
      Vips::Image.new_from_buffer(bytes.b, "", access: :sequential).avg
    rescue Vips::Error
      return "the image can't be read (is it a complete PNG?)"
    end
    width, height = dimensions(bytes)
    "the image must be 4:5 (about 1080×1350); this one is #{width}×#{height}" unless WIDTHS.cover?(width) && width * 5 == height * 4
  end

  def self.dimensions(bytes) = bytes.b[16, 8].unpack("NN")

  # The row for these bytes, kept once. Only bytes that passed `problem`.
  def self.store!(bytes)
    sha = sha256(bytes)
    width, height = dimensions(bytes)
    # One insert that skips a duplicate, never an error: two drafts (X and LinkedIn) saving the same picture at once can't abort each other's transaction.
    insert_all([ { sha256: sha, data: bytes.b, byte_size: bytes.bytesize, width:, height: } ], unique_by: :sha256)
    row = find_by!(sha256: sha)
    row.update_columns(data: bytes.b, cleared_at: nil, updated_at: Time.current) if row.data.nil?
    row
  end
end
