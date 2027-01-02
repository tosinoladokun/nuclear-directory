# A page's link-preview image (#245). The address carries the card's digest
# (a hash of everything drawn), so browsers and link previewers may cache it
# for a year, and a page whose facts change gets a new address. (Cloudflare
# doesn't keep these, so each request comes here.) An old digest answers with the current card itself, not a redirect:
# an approved LinkedIn post carries the address its card had when it was graded,
# and Buffer may not follow one. A hidden or unknown page is "Not found", as its
# page is. Drawn once per digest, then cached.
class LinkCardsController < ApplicationController
  def show
    # A category that became a tag page (#281) had its own card; its tag page
    # uses the default one, so an old image address moves there.
    if params[:kind] == "categories" && DirectoryController::CATEGORY_TAGS.key?(params[:key])
      return redirect_to(self.class.url_for_card(LinkCard.default, "default"), status: :moved_permanently)
    end

    card = find_card or raise ActiveRecord::RecordNotFound
    png = Rails.cache.fetch([ "link_card", card.digest ]) { card.png }
    # Only the card's own address never changes; an old one is asked for again within the hour.
    card.digest == params[:digest] ? expires_in(1.year, public: true, immutable: true) : expires_in(1.hour, public: true)
    send_data png, type: "image/png", disposition: "inline"
  end

  # The path of a card, for a page's og:image. Built here rather than with the
  # route helpers, so a page drawn under other routes (tests) still has one.
  def self.url_for_card(card, kind, key = nil)
    [ "", "cards", kind, (ERB::Util.url_encode(key) if key), "#{card.digest}.png" ].compact.join("/")
  end

  private
    def find_card
      case params[:kind]
      when "default" then LinkCard.default
      when "plants" then (profile = PlantProfile.find(params[:key])) && LinkCard.for_plant(profile)
      when "companies" then (profile = CompanyProfile.find(params[:key])) && LinkCard.for_company(profile)
      when "categories"
        category = Category.find(params[:key]) or return
        LinkCard.for_category(category, DirectoryListing.category_counts.fetch(category.key))
      end
    end
end
