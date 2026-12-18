# An approved post's picture (#1062), at an address that carries its hash: Buffer reads it once to take its own copy, and it never changes,
# so it is cached for a year. Only while a post can still send it: after that its bytes are cleared and the address is not found.
class SocialImagesController < ApplicationController
  def show
    image = SocialPostImage.with_data.find_by(sha256: params[:sha256]) or raise ActiveRecord::RecordNotFound
    expires_in 1.year, public: true, immutable: true
    send_data image.data, type: "image/png", disposition: "inline"
  end
end
