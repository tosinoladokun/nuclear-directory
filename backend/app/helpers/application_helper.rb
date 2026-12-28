module ApplicationHelper
  # The browser bar colour on phones: --nd-band from tokens.css, so the bar joins the band, light and
  # dark. Meta tags can't read CSS custom properties, so it's repeated here
  # (and in public/manifest.webmanifest).
  THEME_COLORS = { light: "#0a0a0a", dark: "#000000" }.freeze

  # public/ files are cached for a year and the icons keep their names, so
  # the links carry a version. Bump it, and the ?v= in
  # public/manifest.webmanifest, whenever the icon changes.
  SITE_ICON_VERSION = 2

  def site_icon_path(file)
    "/#{file}?v=#{SITE_ICON_VERSION}"
  end
end
