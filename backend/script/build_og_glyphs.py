"""Export the glyph outlines the link-preview cards are drawn with (#245).

Each page's card is laid out by LinkCard (app/models/link_card.rb) as SVG
paths and rasterized with libvips, so the server needs no fonts and no
browser. This writes, for each face, its units per em, ascent and descent;
for each character, its advance width and its outline as SVG path data in
font units (y up); and the kerning between each two characters. The faces
are the site's own fonts (app/assets/fonts), whose licenses (OFL-*.txt)
beside them cover glyphs.json too.

Needs fonttools with woff2 support (pip install "fonttools[woff]==4.54.1").
From backend/:
  python script/build_og_glyphs.py app/assets/fonts lib/link_card/glyphs.json
Run it again when the fonts change. The same inputs give the same file.
"""
import json
import sys
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer
from fontTools.pens.svgPathPen import SVGPathPen

src, out = sys.argv[1], sys.argv[2]

# Printable ASCII, Latin-1 (accented names) and the punctuation cards use.
CHARS = [chr(c) for c in range(0x20, 0x7F)] + [chr(c) for c in range(0xA0, 0x100)] + list("‘’“”–—…•")

# Each face with its size-adjust (app/views/shared/_fonts.html.erb): the units per em are
# divided by it, so a card's font size means what the same CSS size does on a page.
FACES = {
    "display": (TTFont(f"{src}/libertinus-serif-400-latin.woff2"), 1.17),
    "text": (instancer.instantiateVariableFont(TTFont(f"{src}/public-sans-latin.woff2"), {"wght": 400}), 0.97),
}


def kerning(font, names):
    """{"Vo": -80}: what the font's kern feature adds to the first character's advance."""
    gpos = font["GPOS"].table
    indices = {i for record in gpos.FeatureList.FeatureRecord if record.FeatureTag == "kern" for i in record.Feature.LookupListIndex}
    found = {}
    for index in sorted(indices):
        subtables = [getattr(table, "ExtSubTable", table) for table in gpos.LookupList.Lookup[index].SubTable]
        for first, left in names.items():
            covering = [table for table in subtables if table.LookupType == 2 and left in table.Coverage.glyphs]
            for second, right in names.items():
                # The first subtable that has the pair decides, as in a browser.
                value = next((value for value in (pair_value(table, left, right) for table in covering) if value is not None), 0)
                if value:
                    found[first + second] = found.get(first + second, 0) + value
    return found


def pair_value(table, left, right):
    if table.Format == 1:
        records = table.PairSet[table.Coverage.glyphs.index(left)].PairValueRecord
        value = next((record.Value1 for record in records if record.SecondGlyph == right), None)
        return None if value is None else getattr(value, "XAdvance", 0)
    second_class = table.ClassDef2.classDefs.get(right, 0)
    if second_class == 0:
        return None
    value = table.Class1Record[table.ClassDef1.classDefs.get(left, 0)].Class2Record[second_class].Value1
    return getattr(value, "XAdvance", 0) if value else 0


def export(font, adjust):
    glyphs, cmap = font.getGlyphSet(), font.getBestCmap()
    names = {char: cmap[ord(char)] for char in CHARS if ord(char) in cmap}
    found = {}
    for char, name in names.items():
        pen = SVGPathPen(glyphs)
        glyphs[name].draw(pen)
        found[char] = [glyphs[name].width, pen.getCommands()]
    hhea = font["hhea"]
    return {"upm": round(font["head"].unitsPerEm / adjust, 4), "ascent": hhea.ascent, "descent": hhea.descent,
            "glyphs": found, "kern": kerning(font, names)}


with open(out, "w") as file:
    json.dump({name: export(*face) for name, face in FACES.items()}, file, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
print("ok")
