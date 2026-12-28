require "test_helper"

# Fonts (Tosin, 27 Oct): the real fonts always show, so the two text fonts swap in, and metric-matched local
# fallbacks (size-adjust and the ascent, descent and line-gap overrides) keep the swap from moving the page.
class FontsTest < ActionView::TestCase
  test "every web font is font-display: swap, never optional" do
    html = render("shared/fonts")

    [ "Libertinus Serif", "Public Sans" ].each { |family| assert_match(/font-family: "#{family}"[^}]*font-display: swap/, html) }
    assert_not_includes html, "font-display: optional"
  end

  test "each text font has local fallbacks with its metrics, and the stacks name them after the real font" do
    html = render("shared/fonts")

    fallbacks = { "Libertinus Serif" => %w[Georgia Times DejaVu Noto], "Public Sans" => %w[Arial Roboto Noto DejaVu] }
    fallbacks.flat_map { |font, locals| locals.map { |local| "#{font} #{local}" } }.each do |family|
      faces = html.scan(/@font-face \{ font-family: "#{family}"[^}]*\}/)
      assert_equal family.start_with?("Public Sans") ? 2 : 1, faces.size, "#{family}: a regular face, and a bold one for the text font"
      faces.each do |face|
        assert_match(/src: local\(/, face)
        %w[size-adjust ascent-override descent-override line-gap-override].each { |descriptor| assert_includes face, descriptor, "#{family} #{descriptor}" }
      end
    end
    tokens = Rails.root.join("app/assets/tailwind/design_system/tokens.css").read
    assert_match(/--font-display: "Libertinus Serif", "Libertinus Serif Georgia", "Libertinus Serif Times", "Libertinus Serif DejaVu", "Libertinus Serif Noto", Georgia, serif;/, tokens)
    assert_match(/--font-text: "Public Sans", "Public Sans Arial", "Public Sans Roboto", "Public Sans Noto", "Public Sans DejaVu", Arial, sans-serif;/, tokens)
  end
end
