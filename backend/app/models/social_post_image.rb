# The picture of an approved social post (#1062): a PNG, 4:5 (about 1080×1350), kept by its hash so the same bytes are one row, and served
# at /social-images/<hash>.png for Buffer to read. Never changed: a different picture is a different hash and needs a new approval.
class SocialPostImage < ApplicationRecord
  MAX_BYTES = 5.megabytes
  SIGNATURE = "\x89PNG\r\n\x1a\n".b
  # 4:5, from 800 pixels wide up to double the usual 1080.
  WIDTHS = (800..2160)

  validates :sha256, format: { with: /\A\h{64}\z/ }, uniqueness: true
  validates :data, presence: true

  def self.sha256(bytes) = Digest::SHA256.hexdigest(bytes)
  def self.path(sha256) = "/social-images/#{sha256}.png"
  def self.url(sha256) = "#{SocialAgent::SITE}#{path(sha256)}"

  # What is wrong with these bytes as a post picture, or nil: { width:, height: } read from the PNG's own header.
  def self.problem(bytes)
    return "the image is empty" if bytes.blank?
    return "the image is over #{MAX_BYTES / 1.megabyte} MB" if bytes.bytesize > MAX_BYTES
    return "the image isn't a PNG" unless bytes.b.start_with?(SIGNATURE) && bytes.b[12, 4] == "IHDR"

    width, height = dimensions(bytes)
    "the image must be 4:5 (about 1080×1350); this one is #{width}×#{height}" unless WIDTHS.cover?(width) && width * 5 == height * 4
  end

  def self.dimensions(bytes) = bytes.b[16, 8].unpack("NN")

  # The row for these bytes, kept once. Only bytes that passed `problem`.
  def self.store!(bytes)
    sha = sha256(bytes)
    find_by(sha256: sha) || begin
      width, height = dimensions(bytes)
      create!(sha256: sha, data: bytes.b, byte_size: bytes.bytesize, width:, height:)
    rescue ActiveRecord::RecordNotUnique
      find_by!(sha256: sha)
    end
  end
end
