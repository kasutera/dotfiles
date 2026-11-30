#!/usr/bin/env -S uv run --script
# /// script
# dependencies = ["fonttools==4.69.1"]
# ///
"""Add Sarasa Term J glyphs to the original Terminal Extended Local faces."""
import argparse
from pathlib import Path

from fontTools import subset
from fontTools.ttLib import TTFont
from fontTools.ttLib.tables._c_m_a_p import CmapSubtable

# Match Iosevka's visual weight: Herdr uses Light for normal text and Medium for bold.
FACES = {
    "Light": "Light", "Regular": "Regular", "Medium": "Regular", "Bold": "SemiBold",
    "LightItalic": "LightItalic", "Italic": "Italic", "MediumItalic": "Italic", "BoldItalic": "SemiBoldItalic",
}

# Standard Japanese blocks, plus JIS X 0213 characters in supplementary planes.
JAPANESE_BLOCKS = (
    (0x3000, 0x30FF), (0x31F0, 0x31FF), (0x3200, 0x33FF),
    (0x3400, 0x4DBF), (0x4E00, 0x9FFF), (0xF900, 0xFAFF),
    (0xFE30, 0xFE4F), (0xFF00, 0xFFEF), (0x1AFF0, 0x1B16F),
)
JIS_SUPPLEMENT = {
    ord(char)
    for plane in (b'', b'\x8f')
    for row in range(0xA1, 0xFF)
    for cell in range(0xA1, 0xFF)
    for char in (plane + bytes((row, cell))).decode('euc_jis_2004', errors='ignore')
    if ord(char) > 0xFFFF
}


def is_japanese(cp):
    return cp in JIS_SUPPLEMENT or any(start <= cp <= end for start, end in JAPANESE_BLOCKS)


def combine(base, source):
    assert source['head'].unitsPerEm == base['head'].unitsPerEm
    # The full Iosevka ligature set alone takes most of the TrueType glyph slots.
    # Keep every mapped character and non-ligature shaping used by Workbench.
    options = subset.Options(glyph_names=True, name_IDs=['*'], name_languages=['*'])
    options.layout_features = ['ccmp', 'locl', 'mark', 'mkmk', 'kern']
    sub = subset.Subsetter(options=options)
    sub.populate(unicodes=base.getBestCmap())
    sub.subset(base)
    original = base.getBestCmap()
    extra = {cp: name for cp, name in source.getBestCmap().items() if cp not in original and is_japanese(cp)}
    glyphs, metrics = base['glyf'], base['hmtx']
    source_glyphs, source_metrics = source['glyf'], source['hmtx']
    order = base.getGlyphOrder().copy()
    imported = {}

    def copy_glyph(name):
        if name in imported:
            return imported[name]
        renamed = imported[name] = f'sarasa.{name}'
        glyph = source_glyphs[name]
        # The primary face keeps its hinting tables; Sarasa instructions refer to different tables.
        glyph.removeHinting()
        if glyph.isComposite():
            for component in glyph.components:
                component.glyphName = copy_glyph(component.glyphName)
        glyphs[renamed] = glyph
        metrics[renamed] = source_metrics[name]
        order.append(renamed)
        return renamed

    extra = {cp: copy_glyph(name) for cp, name in extra.items()}
    assert len(order) <= 65535, 'TrueType glyph limit exceeded'
    base.setGlyphOrder(order)
    for cmap in base['cmap'].tables:
        if cmap.isUnicode() and cmap.format in (4, 12):
            cmap.cmap = {**cmap.cmap, **{cp: name for cp, name in extra.items() if cmap.format == 12 or cp < 0xFFFF}}
    if any(cp >= 0xFFFF for cp in extra) and not any(t.format == 12 and t.isUnicode() for t in base['cmap'].tables):
        cmap = CmapSubtable.newSubtable(12)
        cmap.platformID, cmap.platEncID, cmap.language = 3, 10, 0
        cmap.cmap = {**original, **extra}
        base['cmap'].tables.append(cmap)
    for name in base['name'].names:
        if name.nameID in (1, 3, 4, 6, 16, 21):
            name.string = name.toUnicode().replace('Terminal Extended Local', 'Terminal Extended J').replace('TerminalExtendedLocal', 'TerminalExtendedJ')
    base.recalcTimestamp = False


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('original', type=Path, help='directory containing TerminalExtendedLocal-*.ttf')
    parser.add_argument('sarasa', type=Path, help='directory containing SarasaTermJ-*.ttf (1.0.44)')
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    for style, source_style in FACES.items():
        filename = f'TerminalExtendedLocal-{style}.ttf'
        with TTFont(args.original / filename) as font, TTFont(args.sarasa / f'SarasaTermJ-{source_style}.ttf') as sarasa:
            combine(font, sarasa)
            font.save(args.output / filename)


if __name__ == '__main__':
    main()
