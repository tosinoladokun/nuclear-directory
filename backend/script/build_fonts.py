"""Subset the site's fonts to Latin woff2 and draw the wordmark as SVG (#90; the v2 look's fonts, Dec 2026).

Sources (SIL Open Font License, licences in app/assets/fonts/OFL-*.txt), from
https://github.com/google/fonts: ofl/libertinusserif/LibertinusSerif-Regular.ttf, and
ofl/publicsans/PublicSans[wght].ttf and PublicSans-Italic[wght].ttf saved as
PublicSans.ttf and PublicSans-Italic.ttf.

Needs fonttools with woff2 support and HarfBuzz (pip install "fonttools[woff]==4.54.1" uharfbuzz).
Usage, from backend/:
  python script/build_fonts.py <source dir> app/assets/fonts <wordmark.svg>
then paste the SVG into app/views/shared/_wordmark.html.erb. Timestamps are
kept from the source fonts, so the same inputs give the same files.
"""
import io
import sys
import uharfbuzz as hb
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer
from fontTools import subset
from fontTools.pens.boundsPen import BoundsPen
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen

src, out, wordmark_out = sys.argv[1], sys.argv[2], sys.argv[3]

# Google Fonts' "latin" range.
LATIN = ("U+0000-00FF,U+0131,U+0152-0153,U+02BB-02BC,U+02C6,U+02DA,U+02DC,U+0304,U+0308,U+0329,"
         "U+2000-206F,U+20AC,U+2122,U+2191,U+2193,U+2212,U+2215,U+FEFF,U+FFFD")


def subset_to_woff2(font, path):
    # Round-trip through bytes so the subsetter sees a freshly compiled font.
    buffer = io.BytesIO()
    font.save(buffer)
    buffer.seek(0)
    font = TTFont(buffer, recalcTimestamp=False)
    options = subset.Options()
    options.flavor = "woff2"
    options.layout_features = ["kern", "liga", "calt", "tnum", "lnum", "pnum", "onum", "case", "ccmp", "locl", "mark", "mkmk"]
    options.name_IDs = ["*"]
    options.notdef_outline = True
    sub = subset.Subsetter(options)
    sub.populate(unicodes=subset.parse_unicodes(LATIN))
    sub.subset(font)
    font.flavor = "woff2"
    font.save(path)


# Libertinus Serif: 400 only, for titles.
subset_to_woff2(TTFont(f"{src}/LibertinusSerif-Regular.ttf", recalcTimestamp=False), f"{out}/libertinus-serif-400-latin.woff2")

# Public Sans, upright and italic: 400 to 700 stay variable. It has tabular figures ("tnum"), kept by the subset.
for source, name in (("PublicSans", "public-sans"), ("PublicSans-Italic", "public-sans-italic")):
    font = TTFont(f"{src}/{source}.ttf", recalcTimestamp=False)
    subset_to_woff2(instancer.instantiateVariableFont(font, {"wght": (400, 700)}), f"{out}/{name}-latin.woff2")

# The wordmark: "Nuclear Directory" in Libertinus Serif 400, kerned, with -0.018em tracking. The box is the capital
# height: the "l" and "d" rise a little above it and the "y" hangs below, so the SVG needs overflow: visible.
path = f"{src}/LibertinusSerif-Regular.ttf"
serif = TTFont(path)
glyphs = serif.getGlyphSet()
order = serif.getGlyphOrder()
upm = serif["head"].unitsPerEm
cap = serif["OS/2"].sCapHeight
tracking = -0.018 * upm
buffer = hb.Buffer()
buffer.add_str("Nuclear Directory")
buffer.guess_segment_properties()
hb.shape(hb.Font(hb.Face(open(path, "rb").read())), buffer, {"kern": True, "liga": False})


def draw(pen, x, top):
    for info, position in zip(buffer.glyph_infos, buffer.glyph_positions):
        # Flip y (fonts draw upwards) and move each glyph along the line.
        glyphs[order[info.codepoint]].draw(TransformPen(pen, (1, 0, 0, -1, x + position.x_offset, top)))
        x += position.x_advance + tracking


bounds = BoundsPen(glyphs)
draw(bounds, 0, 0)
left, _, right, _ = bounds.bounds
pen = SVGPathPen(glyphs, ntos=lambda value: str(round(value)))
draw(pen, -left, cap)
width = round(right - left)
svg = (f'<svg class="nd-wordmark__svg" viewBox="0 0 {width} {cap}" aria-hidden="true" focusable="false" '
       f'xmlns="http://www.w3.org/2000/svg"><path fill="currentColor" d="{pen.getCommands()}"/></svg>')
open(wordmark_out, "w").write(svg)
print(f"upm={upm} cap={cap} width={width} ratio={width / cap:.4f} cap/upm={cap / upm:.4f}")
