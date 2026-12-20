# Changelog

`runa` follows [semantic versioning](https://semver.org) on a
best-effort basis: breaking changes bump the major, new features
bump the minor, bug fixes bump the patch.

Pre-1.0 (i.e. all `0.x` releases) breaking changes are allowed but
must be flagged in a `### Breaking changes` section per release.
Source-compatible additions (new procs, new defaulted parameters,
new optional features) live under `### Added` / `### Changed`.

## Unreleased

## 1.7.0 — 2026-12-20

### Changed

- **Emoji sequences pick their font as a whole (UTS #51).** The font was
  chosen per codepoint, so a sequence was split wherever the text font
  covered one of its parts: with Inter + an emoji font, "❤️" drew Inter's
  black heart, "❤️‍🔥" and "👨‍❤️‍👨" came out in pieces, and a keycap "1️⃣"
  never formed. A grapheme cluster that asks for emoji presentation
  (U+FE0F, a skin tone, a ZWJ sequence, a flag, or an Emoji_Presentation
  base such as ⬜ ⚡ 😀) now goes whole to the first colour font in the stack
  that has its base. U+FE0E still asks for the text glyph; a bare ❤ © ™ or
  digit keeps the text font; a stack with no colour font is unchanged.
  Visible change: a symbol Unicode draws as an emoji by default (⚡ in a
  code font) becomes the colour glyph; write U+FE0E after it for the old one.
  New `itemize.emoji_cluster_len`, `is_emoji_presentation`,
  `is_emoji_modifier`.

- **Wrapping: the space after a word no longer needs room.** In
  `layout_paragraph` with `max_width`, a space counted against the width, so
  "alpha beta" was split at a width it fits in, and a space could start a
  line or sit on a line by itself. Spaces (U+0020) now hang: a space never
  causes a break and stays on the line it follows. At a soft wrap the line's
  trailing spaces get `x_advance = 0`; the glyphs and their clusters stay, and
  `Line.width` is still the sum of the advances. The last line, and a line
  ended by a hard break, keep their trailing space's width ("abc " measures
  with it) unless it does not fit. This moves line breaks: over a sweep of
  widths about a quarter of wrapped paragraphs change, always by keeping a
  word that fits; a paragraph never takes more lines than before.

### Fixed

- **A joiner or soft hyphen inside a right-to-left word no longer swaps its
  halves.** A boundary-neutral character (ZWNJ, ZWJ, soft hyphen, U+200B)
  kept the paragraph's level and split the word in two. It now takes the
  level of the character before it (UAX #9 5.2). Ordinary Persian spelling
  in a left-to-right paragraph hit this.

- **`measure_text_cached` no longer returns a width shaped for another
  script.** The shape cache key now includes script and language, so the
  same characters in the same font under two scripts are cached apart.

- **Font fallback keeps a grapheme together when one face covers it.**
  Combining marks and joiners reach the shaper with their base. Emoji
  prefer a colour face covering the whole cluster. Text keycaps without
  VS16 keep their text base. An emoji followed by a mark no colour face
  has keeps its colour. When no eligible face covers the cluster, fallback
  still chooses per codepoint. (#5)

- **Attached marks are drawn on their letter, not one letter to the right.**
  In left-to-right text a mark placed by GPOS kept the base's advance in its
  offset: Hindi in fonts that attach their vowel signs, Thai, and any accent
  with no precomposed letter (x + U+0323) were wrong. Positioning now reads
  GDEF and follows the OpenType model: a mark's base is the nearest non-mark,
  a later attachment replaces an earlier one, marks take no width (Indic
  keeps its spacing marks), lookups run in LookupList order with their flags
  honoured (kerning across vowel marks in Hebrew and Arabic), and `abvm`,
  `blwm` and `dist` are applied. Text without marks is unchanged. Fonts with
  no GDEF glyph classes keep the old behaviour.
- **One letter with thousands of combining marks shapes in linear time.**
  GPOS mark-to-base and mark-to-ligature attachment scanned back to the base,
  and summed the advances forward again, for every mark: quadratic, about 3 s
  for a 32 KB "zalgo" string. Each mark now reuses the previous mark's scan
  (8,000 marks: 923 ms to 10 ms). Glyph positions are unchanged.
- **A line may break after an emoji or ligature of several codepoints.** The
  break opportunity after a glyph was looked up at "its codepoint + 1", which
  is inside a ZWJ sequence, a skin-toned emoji or a flag, so the break was
  missed and lines of emoji wrapped early. It is now asked at the next
  glyph's codepoint. The same fix stops a break inside a ligature ("->"
  allows one after the hyphen) from counting as a break after it.
- **A word wider than the line is cut on a character boundary.** The forced
  cut fell before whichever glyph overflowed, so it could land inside a
  character ("नमस्|ते") or leave combining marks at the start of a line. It
  now steps back to the last grapheme cluster boundary and never splits
  glyphs that share a `cluster`; a single character wider than the line
  stays whole and overflows.
- **A long word after a short one no longer overflows the line.** After a
  soft wrap, the start of the long word carried down could already be too
  wide with the next glyph, and nothing re-checked it. The width check now
  repeats until the glyph fits or no legal cut is left.
- **`measure_text` and `measure_text_cached` agree with `layout_paragraph`
  for complex scripts.** They shaped without splitting by script, so Arabic
  was measured unjoined and Indic text without its features ("مرحبا بالعالم"
  measured 105 px at 16 px but laid out at 78). All three now shape the same
  runs, from one shared splitter.

## 1.6.0 — 2026-12-16

### Added

- **Retry-safe atlas dirty snapshots.** `atlas_dirty_snapshot` returns pending
  page rectangles and write generations without clearing them. `atlas_dirty_ack`
  conditionally clears the entries submitted by a renderer, preserving writes
  made after the snapshot even when the dirty rectangle is unchanged. Snapshot
  metadata uses the caller's allocator; pixel storage stays atlas-owned. The
  existing `atlas_flush_dirty` API and behavior are unchanged. (#2)
- **`parse.Affine`** (2×3 transform in Affine2x3 order) with
  `AFFINE_IDENTITY`, `affine_multiply`, `affine_apply` and `affine_invert`,
  and the `transformed` / `glyph_transform` / `brush_transform` fields on
  `Colr_Brush_Layer` (layers without transforms have `transformed = false`).
  Code that builds a `Colr_Brush_Layer` with a positional literal
  (`{gid, brush, mode}`) no longer compiles; named fields
  (`{glyph_id = …, brush = …}`) are unaffected.

### Changed

- **`parse.PAINT_ROTATE*` and `parse.PAINT_SKEW*` take their spec values**
  (24–27 and 28–31; they were 20–27, overlapping PaintScaleUniform's 20–23).
  Comparisons against format bytes read from a font are now correct; code
  that relied on the old numbers themselves sees the new ones.

### Fixed

- **Indic text: every glyph names its own text position again.** After a
  conjunct, half form or other join in Devanagari, Bengali, Tamil and the
  other Indic scripts, the glyphs that followed carried the wrong `cluster`
  (in "क्ष a b" the space said byte 3, not 9), so carets, clicks and
  selections landed letters away for the rest of the run. The Indic feature
  loop trimmed the cluster array from its end; it now removes the joined
  entries, as the main GSUB stage does. Drawing was unaffected.
- **Indic clusters never run backwards.** A reordered reph or left-side
  vowel sign kept its logical cluster, so "हि" came out as byte 3 then
  byte 0. The reordered range now shares its lowest cluster, as in HarfBuzz.
- **A left-side vowel sign stays with its word.** A space or Latin letter
  before an Indic syllable was folded into that syllable, so in "कि कि" the
  second ि was drawn in front of the space. A non-Indic character is now a
  syllable of its own.
- **A joiner inside a conjunct no longer drops the next letter.** With ZWJ
  or ZWNJ in an Indic syllable the "invisible" flag slid onto a neighbouring
  glyph: "क्‍ष" lost its ष and drew the joiner. The flags now move and
  shrink with the glyphs.
- **COLRv1 transform paints are applied.** PaintTransform, PaintTranslate,
  PaintScale, PaintRotate, PaintSkew and their around-centre and variable
  forms were walked through but their matrices ignored, so every layer drew
  untransformed. Fonts that place gradients through transforms — Segoe UI
  Emoji does it for nearly every face — rendered with gradients in the wrong
  place (brown and purple faces instead of yellow). The paint walker now
  composes the transforms: those above a PaintGlyph place its outline
  (`Colr_Brush_Layer.glyph_transform`), those above the fill place the
  brush (`brush_transform`), and `rasterize_colr_brush_layers` applies both.
  Variable forms read their default values (no variations yet).
- **Skew and uniform-scale paints no longer drop their subtree.** The
  `PAINT_*` constants for formats 20–31 were shifted by four (rotate was
  numbered 20, skew 24), so PaintSkew (28–31) fell through as unknown and
  everything under it was skipped. They now follow the spec, and
  PaintScaleUniform (20–23) is handled.
- **COLRv1-only glyphs are colour glyphs.** `colr_is_base` (and so
  `font_has_color_layers`) only looked at version 0 records, so a font that
  ships its colour glyphs only in the COLRv1 BaseGlyphList — Noto Color
  Emoji's COLRv1 build — was rasterized in monochrome.

## 1.5.3 — 2026-10-25

### Added

- **`FEAT_TNUM` / `FEAT_PNUM` / `FEAT_LNUM`** figure-feature tag constants, beside
  `FEAT_ONUM`.

### Changed

- **`parse.tag` and `feature` are now `contextless`**, so `feature(...)` works at
  global scope (e.g. a package-level feature list). A non-4-byte tag returns
  `Tag(0)` rather than asserting.

## 1.5.2 — 2026-10-25

### Fixed

- **Hard line-break controls no longer draw a `.notdef` box.** LF / CR / NEL /
  LS / PS (and VT / FF) have no glyph, so the cmap maps them to .notdef — and
  many fonts ship a *drawable* .notdef box (SF Compact, Roboto, Inter …), so a
  renderer painted a visible box at every hard break. They're now blanked like a
  default-ignorable: kept in the cluster stream as a zero-advance space, never
  drawn. Line breaking and source clusters are unchanged. Reported by
  @samanshaiza004 (#1).
- **Other non-printing controls no longer box either.** A TAB the font leaves
  unmapped now renders as a space (a font's own tab glyph is respected; true
  tab-stop expansion stays the caller's job); the C0 / C1 / DEL controls (NUL,
  BEL, …) are blanked to a zero-advance space. Genuinely missing *printable*
  glyphs are still .notdef — that box is the correct "missing glyph" signal.

## 1.5.1 — 2026-10-20

### Fixed

- **`NO_LIGATURES` can now be sliced.** It was a constant array, so the
  documented `features = runa.NO_LIGATURES[:]` didn't compile (a constant has no
  address). It's now `@(rodata)`.

### Changed

- **`final_hyphen_demerits` defaults to `1e6`** (was 5000). Against runa's
  demerit scale a loose line's own demerits dwarf 5000, so the old default let a
  last-full-line hyphen through. It's a strong nudge, not a prohibition — a
  catastrophically loose alternative can still outweigh it. Also documented the
  demerit-field convention (0 → default, negative disables).
- **API.md documents the 1.5.0 line-breaking + features-by-tag API** and drops
  Knuth–Plass from "Known gaps" (it shipped in 1.5.0).

## 1.5.0 — 2026-10-15

### Added

- **Total-fit line breaking (Knuth–Plass).** `break_lines` chooses every break
  in a paragraph together to even the lines, over a box/glue/penalty item stream
  the caller measures (each word shaped once, its advances summed). Handles
  per-line widths (first-line indent, drop-cap lines, hanging markers), a
  tolerance and line/flagged/fitness demerits, caps on consecutive and last-line
  hyphens, a ragged-right mode, and soft-hyphen breaks drawn only where broken.
  Falls back to a greedy fit (`break_greedy`) when no total-fit solution exists.
  A chapter (~500 paragraphs) reflows in single-digit ms. `break_text` is the
  single-font convenience (break opportunities from runa's UAX #14 engine, so it
  wraps every script incl. CJK/Thai); multi-style callers call `break_lines`.
- **Turn OpenType features on (and off) by tag.** `Paragraph_Opts.features` (and
  a `features` argument on `shape_text` / `shape_text_cached`) take a HarfBuzz-
  style `[]Feature_Setting` — a tag plus an on/off value — so a caller can enable
  `smcp`, `c2sc`, `onum`, `dlig`, `case`, a stylistic set, or turn `kern` off for
  letter-spaced runs. Build one with `feature("smcp")` / `feature("kern", false)`;
  `NO_LIGATURES` is the ready-made ligatures-off set. Known tags apply in canonical
  order, any other after. An unknown tag is a silent no-op, as in HarfBuzz.
- **`font_has_feature(font, "smcp", …)`** reports whether a font actually carries a
  GSUB feature, so a caller can fake small capitals where it doesn't.

### Fixed

- **Extension lookups (GSUB type 7, GPOS type 9) now execute.** A font wraps its
  lookups this way once the layout tables outgrow 16-bit offsets, which is common
  — so most real kerning and many features were silently skipped. Inter keeps its
  main kerning behind an extension lookup, for one: `AVA`, `To`, `Yo` now kern.
  Each extension subtable is resolved to its real type and dispatched through the
  normal path.

### Deprecated

- **`disable_features`** (the `bit_set[Feature]`) in favour of `features`, which
  reaches any tag, not just the three ligature ones. It still works and is folded
  into the same resolution (a `features` entry for the same tag wins); prefer
  `features` with `NO_LIGATURES`.

## 1.4.0 — 2026-10-12

### Added

- **CID-keyed CFF1 fonts now render.** A CID font (Top DICT with ROS) takes each
  glyph's local subrs from an FDArray chosen per-glyph by FDSelect, not from one
  top-level Private DICT — so every glyph that called a local subr previously
  came out blank. This is most of Noto Sans CJK / Source Han: CJK rendered with
  holes. The FDArray/FDSelect path CFF2 already had is now shared with CFF1.
- **`font_load_face(data, index)`** loads one face from a TTC (TrueType
  Collection); `font_num_faces` reports the count. `font_load` still rejects a
  `.ttc`. CJK commonly ships as collections, which this unblocks.

## 1.3.5 — 2026-09-26

### Fixed

- **A default-ignorable no longer becomes a `.notdef` box on a font with no
  space glyph.** Ignorables (variation selectors, ZWJ, soft hyphen, …) were
  blanked by substituting the font's space glyph at zero advance — but an emoji
  font typically ships no space glyph, so `❤️` (U+2764 U+FE0F) drew the emoji
  followed by a box (the VS16 routes to the emoji fallback). When the run's font
  has no space glyph the ignorable is now dropped outright (HarfBuzz's
  `REMOVE_DEFAULT_IGNORABLES`); fonts that have one are unchanged. Regressions:
  `test_default_ignorable_dropped_when_no_space_glyph`,
  `test_emoji_variation_selector_no_notdef_box`.

## 1.3.4 — 2026-09-23

### Fixed

- **A ligature no longer shifts every later glyph's cluster by one.** After a
  ligature substitution the parallel cluster / ignorable arrays were re-synced
  by truncating from the right, but the deletion happens in the *middle* of the
  buffer — so every glyph past a ligature named the previous codepoint. Line
  breaking landed mid-word, and control-byte detection mislabelled (a `\n` drawn
  as a box, the next character dropped). GSUB now records each deletion and the
  shaper replays it, keeping clusters exact — nested (type-6 → type-4) routes
  included. Also realigns the `ignorable` array (default-ignorable zero-advance).
  Regression: `test_ligature_keeps_later_clusters`.

## 1.3.3 — 2026-09-22

### Fixed

- **Varied glyphs no longer keep the default instance's bounding box.**
  `glyf_outline_var` copied the glyph header's box (the default instance) and
  never recomputed it after applying gvar deltas — so a heavier variable-weight
  glyph (Inter grows rightward with weight) was clipped on the right at raster
  time, and fed stale x-height / cap-height to the hinter. The box is now
  recomputed from the varied points. Regression:
  `test_varied_glyph_bbox_tracks_points`.

## 1.3.2 — 2026-09-18

### Fixed

- **Variable CFF2 fonts no longer drop whole glyphs.** The charstring operand
  stack was 48 (Type 2's limit); CFF2 allows 513, because one `blend` carries a
  glyph's coordinates *and* their per-region deltas at once, so a font with a
  couple of regions exceeds 48 on ordinary letters. Past 48 the stack silently
  dropped operands and the glyph came back `.Invalid_Table` — missing, no error
  (Cantarell's `i j o O Q 0 6 9`; ~20 glyphs in Source Code VF). The stack is now
  513 and an overflow refuses the glyph rather than drawing it short. Resolves
  the CFF2 gap noted under 1.2.4. Regression:
  `test_cff2_no_missing_glyphs_from_operand_stack`.
- **CFF flex operators are drawn.** `flex` / `hflex` / `hflex1` / `flex1`
  (two-byte `12 34`–`37`) were skipped, silently dropping the shallow stem
  curves; they now emit their cubics.

## 1.3.1 — 2026-09-13

### Changed

- **The Thai word-break dictionary is now opt-in — behaviour change.** It used
  to compile into every binary and build its trie (~60 MB transient) on the
  first wrapped paragraph of *any* app, Thai or not, and it embedded the
  CC-BY-SA PyThaiNLP corpus into every consumer's binary. It's now **off by
  default**: build `-define:RUNA_THAI_DICT=true` for dictionary word-breaking
  (and then honour the corpus's CC-BY-SA attribution + share-alike). Without
  it, Thai falls back to grapheme-cluster breaks — no corpus in the binary, no
  startup cost. When enabled, the trie now also builds lazily, only once Thai
  text actually appears.

## 1.3.0 — 2026-09-12

### Added

- **Per-call OpenType feature control.** `Paragraph_Opts` / `Shape_Run_Opts`
  gain `disable_features: bit_set[Feature]`, and `shape_text` /
  `shape_text_cached` a defaulted `disable_features` param. `Feature` covers
  the discretionary features — `Ligatures` (liga), `Contextual_Ligatures`
  (clig), `Contextual_Alternates` (calt); the mandatory ccmp/locl/rlig are
  always applied and can't be switched off. `{}` = unchanged behaviour. Main
  use is turning ligatures off in a code editor. The set feeds layout and
  measurement, and the shape cache keys on it, so widths match what's drawn.

## 1.2.4 — 2026-09-08

### Fixed

- **Variable composite glyphs no longer vanish off the default instance.**
  `font_glyph_outline` flattened a composite (e.g. Inter's `i`, `j`, `,`)
  and then applied its gvar deltas to the flattened points — but a
  composite's deltas move its *component offsets* (+4 phantoms), not the
  points, so the counts mismatched and every composite returned
  `.Invalid_Table` at any non-default axis. Outlines are now varied while
  parsing: a simple glyph gets its own point deltas, a composite varies
  each component's placement and recurses. Regression:
  `test_variable_composite_glyph_outline`.

- **Implemented IUP (interpolation of untouched points).** Tuples carrying
  a sparse point list previously moved only their explicit points, subtly
  distorting glyphs that rely on the spec's inferred-delta interpolation
  for the rest of each contour. Untouched points now interpolate from
  their nearest touched neighbours along the contour.

### Known gaps surfaced while fixing the above

- **CFF2 outlines fail for some glyphs even at the default instance.**
  ~20 glyphs in Source Code VF return `.Invalid_Table` from
  `font_glyph_outline` with no axis set — a CFF2 charstring parse gap, not
  a variation bug (the gvar fix above is glyf-only). Repro: sweep
  `font_glyph_outline` over `tests/fonts/SourceCodeVF.otf`; the failures
  are identical at the default instance and at wght=600.
- **COLR layers are not varied.** `raster/color.odin` / `color_brush.odin`
  render COLR base-glyph layers through the static `glyf_outline`, so a
  variable COLR font's layers stay at their default instance. (COLRv1
  varies its paints via an ItemVariationStore — a separate path from gvar.)

## 1.2.3 — 2026-07-25

### Fixed

- **A single combining mark severed Arabic cursive joining.** Any harakat
  broke the chain, so all vocalised Arabic rendered as disconnected
  isolated forms — `بَب` shaped to three isolated BEHs.

  `ArabicShaping.txt` omits `Joining_Type=T` characters by design,
  defining them as the unlisted Mn/Me/Cf codepoints. runa returned its
  non-joining sentinel for everything unlisted, which the state machine
  treats as chain-breaking. `joining_type` now derives the Transparent
  set from General_Category, still consulting the explicit listing first
  — ZWJ and ZWNJ are both `Cf` but listed `C` / `U`.

  `بب`, `بَب`, `بَبَب` and `مُحَمَّد` now match HarfBuzz glyph-for-glyph.
  `test_transparent_table_matches_ucd` sweeps the whole codepoint space
  against the vendored UCD so a bad table regeneration cannot pass
  silently.

- **Default-ignorables no longer paint.** U+061C ARABIC LETTER MARK
  rendered as a visible 0.6 em glyph mid-word; LRM / RLM / soft hyphen /
  variation selectors were likewise drawn. They now emit a zero-advance
  space, matching HarfBuzz, while still doing their job in the joining
  and bidi passes — ZWNJ continues to break the cursive chain.
  Regression: `test_default_ignorables_do_not_paint`.

### Known gaps

- **Ligatures do not skip marks.** `لَا` still fails to form the lam-alef
  ligature: HarfBuzz `[291, 704]`, runa `[47, 291, 667]`. GSUB matching is
  adjacency-only and never consults `Lookup_Info.flag`, so
  `LOOKUP_FLAG_IGNORE_MARKS` is ignored and the fatha blocks the match.
  Needs a GDEF parser. The joining fix is a prerequisite for this, not a
  substitute.
- **`shape_run` does not normalize.** Quranic Arabic depends on it
  (ALEF + MADDAH), and it also shows up in Hebrew nikud: `שָׁלוֹם` shapes
  with two combining marks in the opposite order to HarfBuzz
  (`… 100 79 96` vs `… 79 100 96`) because the canonical reordering
  pass is missing. The `normalize` package implements NFC/NFD/NFKC/NFKD
  at 100 % conformance; the shaper just does not call it.
- **Malayalam diverges from HarfBuzz on common words** — `കാര്യം`
  (*kāryaṃ*) shapes to `[23 64 148 49 6]` against HarfBuzz's
  `[23 64 50 160 6]`. Devanagari NGA conjuncts (`कङ्क`) likewise. Common
  Devanagari is unaffected (`नमस्ते`, `हिन्दी` match). README's script
  table now states this rather than claiming byte-for-byte parity across
  all 13 scripts.

## 1.2.2 — 2026-07-25

### Fixed

- **Indic reph reordering corrupted glyph order before punctuation.** A
  Devanagari word ending in RA + VIRAMA followed by any non-Indic
  character — space, comma, digit, Latin letter, or the danda `।` —
  emitted that character *ahead of* the syllable: `कर् क` shaped to
  `[ka, space, reph, ka]`. Bengali, Kannada, Gujarati and Odia share the
  code path.

  When a reph leads a syllable with no base after it, `identify_base`
  fell back to an index pointing past the syllable, at the next
  syllable's first glyph, which `reorder_reph` then rotated into the
  cluster. Same defect as the 1.2.1 crash — that fix guarded the crash
  site, which only fires when the index runs off the whole buffer, so
  with a following character it corrupted silently instead of panicking.

  1.2.2 fixes the root, and recognises an independent vowel as a base
  candidate: the OpenType vowel-based syllable `[Ra H] V …` is
  spec-sanctioned, so `र्अ` must keep emitting the reph after its vowel.

### Known gaps surfaced while fixing the above

Pre-existing, none introduced by this release:

- ~~Arabic combining marks resolve to `Joining_Type=X`, so a single fatha
  severs cursive joining: vocalised Arabic renders disconnected.~~
  **Fixed in 1.2.3.**
- `rphf` is applied buffer-wide with no positional gate, so runa forms a
  reph where HarfBuzz declines to (no base present). The 1.2.2 tests pin
  the *ordering*, which HarfBuzz agrees with, not this composition.
- Cluster indices desync after ligation (`resize` truncates from the
  right; GSUB removes from the middle), so glyphs after a ligature report
  an earlier byte offset.
- The Indic v1-script-tag retry fires whenever a v2 feature matched
  nothing, applying v1-only lookups to fonts that ship v2.
- GPOS mark attachment omits the base's `hmtx` advance; `abvm` / `blwm` /
  `dist` are never applied; `Lookup_Info.flag` is ignored.
- Cursive joining is gated on `script == "arab"`, so Syriac never gets
  init / medi / fina.

## 1.2.1 — 2026-05-26

### Fixed

- **Indic shaper out-of-bounds crash on a lone reph.** A Devanagari
  cluster ending in RA + Virama with no following base consonant (e.g.
  `र्`) made `reorder_reph` compute `base_idx == len` and index past the
  glyph buffer — a panic, and a denial-of-service vector for anything
  shaping untrusted text. The reorder now bails when the reph has no
  base consonant. Regression: `test_devanagari_lone_reph`.

- **Glyph-bitmap allocation is now bounded.** `raster_glyph` accepted any
  positive size, and the bitmap dimensions (`bbox × size`) were unbounded —
  so a pathological size, or a malicious font with an absurd glyph bbox,
  could drive an enormous allocation (OOM). `raster_glyph` now rejects
  non-finite / non-positive / absurd sizes, and bitmap allocation refuses
  dimensions past `RASTER_MAX_DIM` (4096) for both alpha and COLR paths.
  Regression: `test_bitmap_make_dimension_cap`.

Both found by fuzzing the engine (font parse + shape + raster) under
AddressSanitizer / MemorySanitizer.

## 1.2.0 — 2026-05-22

Headline: **`runa.Cache` is now bounded.** v1.x shipped an unbounded
shape cache — the `(font, size, axis_state, text)` → glyphs map
grew without limit. Static-text UIs (cookbooks, chat windows with
a finite peer list) never noticed. High-churn UIs hit a real heap
leak: Skald measured ~100 MB / minute / 100 unique-strings-per-tick
in a stress test, which matches the math for typical body text
(~900 bytes per cache entry × cache misses without eviction).

The cache now evicts the least-recently-used entry once it holds
`max_entries` distinct keys. Default cap is `4096` entries (roughly
4-8 MB on body text). High-churn workloads — code editors, log
viewers, animated tickers, file managers — now have bounded memory
without changing call sites.

### Added

- `cache_size(c)`, `cache_capacity(c)`, `cache_set_capacity(c, n)`
  for monitoring + runtime tuning. Useful for editor apps that
  want to grow the cap as the document gets bigger, or debug
  overlays that surface cache pressure.
- `cache_make` now accepts `max_entries: int = 4096`. Pass `0` to
  disable eviction entirely — restores the v1.0 unbounded
  behaviour, suitable for short-lived caches or workloads with a
  known finite key set.

### Changed

- `runa.Cache` internals: replaced the `map[Shape_Key]Cache_Entry`
  with a slot-pool + intrusive doubly-linked list + key→index map.
  O(1) per hit (with LRU move-to-head), O(1) per miss-with-evict.
  The `Cache` struct is documented as opaque so the field rename
  doesn't break source compatibility.
- `cache_make()` (no args) now caps the cache at 4096 entries by
  default. Callers who were relying on unbounded growth — there's
  not many obvious reasons to want this, but the back-compat hatch
  is `cache_make(context.allocator, 0)`.

### Implementation notes

- LRU bookkeeping is index-based, not pointer-based — entries live
  in `[dynamic]Cache_Entry` and link via `u32` indices, so map
  rehashes / array growths don't invalidate links.
- Eviction order is per the dedicated stress test in
  `tests/runa/font_test.odin`: a sticky key touched after each
  batch of new inserts survives 20 unique-string evictions with
  the same slice identity, confirming the LRU policy.
- Tracking-allocator coverage: 500-insert stress over a 16-slot
  cap allocates and frees every byte (484 evictions + 16 destroys),
  no leaks under `mem.Tracking_Allocator`.

## 1.0.1 — 2026-05-17

### Fixed

- **Slice out-of-bounds on invalid UTF-8 in run-splitting walks**
  (`SIGILL` / "Illegal instruction" crash). The codepoint loops in
  `layout_paragraph`, `measure_text`, `measure_text_cached`,
  `wrap_glyphs`, and `bidi.resolve_levels` derived the per-codepoint
  byte advance from the decoded rune *value* (`utf8_byte_len(r)`).
  For valid UTF-8 that matched Odin's range-over-string. For invalid
  UTF-8 the iterator returns `U+FFFD` after consuming 1 raw byte,
  while `utf8_byte_len(U+FFFD)` returns 3 — so the byte counter
  over-counted by 2 per invalid byte and eventually exceeded
  `len(text)`. The next slice into `text` then went out of bounds
  and the runtime trapped. Replaced the walks with
  `utf8.decode_rune_in_string` so the byte advance always matches
  the decoder's actual consumption. Surfaces in any caller passing
  text from the network, clipboard, or partially-decoded buffers;
  triggered in practice by an incoming Nostr chat message.

## 1.1.0 — 2026-05-21

Headline: **autohinter on by default.** v1.0 shipped with a known
fluffiness artifact at body text sizes — round letters (S, O, c,
e, o) had a stray partial-coverage row at the top and bottom of
their bowls because the outline's natural sub-pixel overshoot got
rasterised as a fractional row of antialiased coverage. v1.1
defaults to running the Latin autohinter we built between 1.0 and
1.1, which snaps blue zones and suppresses sub-pixel overshoot.
Text at 10-30 px on 96 DPI looks visibly cleaner; display sizes
(above ~50 px) are unaffected because overshoot is preserved
there by design.

### Breaking changes (visual)

`raster_glyph`'s `hint` parameter defaults to `true` (was `false`
in v1.0.x). Anyone who visually calibrated against the v1.0
unhinted output — golden image comparisons, hand-tuned letter
spacing, screenshot diffs — will see those break.

Two recovery options:

- **Accept the new default.** Most callers will look visibly
  cleaner with no other change.
- **Pass `hint: false` explicitly.** Forces the v1.0 behavior on
  a per-call basis. The flag still exists; we just flipped the
  default.

Non-Latin fonts (Arabic, Devanagari, CJK, Khmer, etc.) are
unaffected — the autohinter detects missing reference glyphs at
font load and silently no-ops on those fonts.

### How the autohinter works

`raster/autohint.odin` (~200 LOC). At font load we sample seven
reference glyphs to extract blue zones:

  H.y_max  → cap_height
  x.y_max  → x_height
  l.y_max  → ascender
  p.y_min  → descender
  o.y_min  → round_bottom (overshoot below baseline)
  o.y_max  → round_x_height (overshoot above x-height)
  O.y_max  → round_cap_height (overshoot above cap-height)

At raster time each blue zone is scaled and snapped to an integer
pixel row. Outline Y coordinates get remapped linearly between
snapped zones. Round-zone snaps are computed *relative to* their
flat anchor: if the pre-scale overshoot is < 0.5 px, the round
zone snaps to the same row as the flat zone (suppress); if it's
larger, it snaps to ±round(gap) rows (preserve). The relative
threshold avoids the half-pixel-straddle bug where independent
rounding could emit a 1-px gap from a 0.2-px overshoot.

Latin-only. The heuristic is built for the Latin stem structure
and would damage glyph shapes on Arabic / Devanagari / CJK.
Variable fonts work fine — hint metrics use the default-instance
glyph extents.

What this version doesn't do (and may add in 1.2 if the artifacts
surface in real use):

- **Vertical stem-width snapping.** Y is hinted; X stems still
  rely on the 4-bucket subpixel-X positioning. No visible artifact
  reported yet, but the foundation is asymmetric.
- **Per-glyph stem detection.** Crossbar of `e`, dot of `i`,
  middle stroke of `a`, etc. are positioned by linear
  interpolation between blue zones, not by individual stem
  analysis. Real FreeType-style autohinters do this.

### Added — Autohinter blue-zone snap + overshoot suppression

`raster_glyph(..., hint: true)` is the default. The full
autohinter story across multiple iterations:

- **Blue-zone snap** — baseline / x-height / cap-height / ascender
  / descender snap to integer pixel rows with linear interpolation
  between them.
- **Round-bottom suppression** — sample `o.y_min` (or `O` as
  fallback) for the overshoot below baseline.
- **Round-top suppression (lowercase)** — sample `o.y_max` for the
  overshoot above x-height.
- **Round-top suppression (uppercase)** — sample `O.y_max` for the
  overshoot above cap-height.
- **Relative-snap** — round-zone snap is computed against the flat
  anchor's gap, not via independent rounding. Avoids the
  half-pixel straddle bug where flat=17, round=18 from
  independent rounding even when the actual overshoot is 0.2 px.

Five raster tests pin the behavior: identity (no-op when
metrics.valid=false), baseline snap (fractional baseline lands
on integer row), top suppression at body size, bottom
suppression at body size, top-and-bottom shrinkage end-to-end on
Roboto O, and the half-pixel straddle regression.

### Other v1.x progress that landed between 1.0 and 1.1

This minor release also includes the work shipped on the 1.0.x
patch series: UAX #29 word + sentence iterators, UAX #15
normalization, line-break conformance polish. See the 1.0.x
section below.

## 1.0.0 — 2026-05-16

Closes the v1.0 punch list. UAX #9 bidi hits 100.00 % (was
99.998 %), UAX #14 line break jumps to 99.91 % (was 99.4 %), all
28 COLR composite blend modes lit up (was 12), Thai word-break
dictionary embedded so Thai paragraphs reflow at word boundaries,
and the new UAX #29 word boundary iterator ships at 100.00 %
WordBreakTest conformance for double-click word selection and
word-by-word cursor movement.
API.md refreshed for v0.9.2 → v1.0.0 surface.

### Fixed — Autohinter: relative snap for round zones

Round-zone suppression was using *independent* `math.round` on
each zone's pre-scale, which silently misbehaved when the flat
and round pre-scales straddled a half-pixel boundary. Concrete
case from Skald's body-text bench:

  cap_height_pre        = 17.46    →  round  →  17
  round_cap_height_pre  = 17.70    →  round  →  18

Real overshoot was 0.24 px (well under half a pixel) but
independent rounding emitted a 1-px gap, the lerp band preserved
it, and round capitals (C, S, O) showed a stray "lump" pixel at
the top at body sizes (12-14 px).

Fix: round-zone snap is now *relative* to its flat anchor. The
gap between flat_pre and round_pre is computed directly; if it's
< 0.5 px, the round zone snaps to the same row as the flat anchor
(suppress); if >= 0.5 px, it snaps to ±round(gap) rows (preserve
overshoot). No more straddling-the-boundary surprises — the
suppression threshold is the actual pre-scale overshoot, not an
artifact of where the absolute pre-values fall on the pixel grid.

Applies to all three round zones (round_bottom, round_x_height,
round_cap_height). One new regression test pins the
Skald-reported case (cap=1490, round_cap=1510, UPM 2048, size 24
→ both snap to 17).

### Fixed — Autohinter: round-letter overshoot suppression (top too)

The first round_bottom fix only handled the bottom of round
letters. The top side has the same overshoot — `o`, `c`, `e`, `s`
extend slightly above x-height; `O`, `C`, `S` extend slightly
above cap-height — and Skald hit a mirrored fluff artifact at the
top of these letters once the bottom was fixed.

Added `round_x_height` (sampled from 'o.y_max') and
`round_cap_height` ('O.y_max') blue zones. apply_hint_y now has
bands x_height..round_x_height and cap_height..round_cap_height.
At body sizes both endpoints of each band snap to the same
integer row → the lerp collapses → overshoot suppressed. Same
display-size recovery as the bottom side.

End-to-end: Roboto 'O' at 14 px goes from 9×12 unhinted to 9×10
hinted — both fluff rows (top and bottom) gone.

### Fixed — Autohinter: round-letter overshoot suppression

The minimal Latin autohinter shipped without sampling the
`round_bottom` blue zone — the small (≤1 px sub-pixel) overshoot
that round letters (S, O, c, e, o) extend below the baseline so
the eye reads them at the same height as flat-bottom letters. At
body sizes that overshoot rasterises as a partial-coverage row at
the bottom of the bitmap — the visible "fluffy bottom-of-S lip"
artifact. The earlier autohinter's blue zones jumped straight from
baseline (0) to descender (~-7 px at body size), so a point at the
overshoot (~-0.2 px) interpolated almost-zero and the fluff row
survived.

Fix: sample `o.y_min` (or `O.y_min` as fallback) at font load,
add a `round_bottom` band to the snap. At body sizes the
sub-pixel overshoot pre-scale rounds to 0 = baseline_snap and
the entire round_bottom..baseline lerp collapses to 0 — the
overshoot is suppressed, the fluff row is gone, and the bitmap
shrinks by one row (verified end-to-end: O at 14 px goes from
9×12 unhinted to 9×11 hinted).

At display sizes (~85 px+ on Inter) the overshoot pre-scale
crosses 0.5 px and the natural integer round produces -1 px, so
the lerp recovers a real 1-px overshoot — which is what the font
designer intends to be visible at that scale. No threshold param
needed; the transition happens naturally where the math says it
should.

### Added — Minimal Latin autohinter (opt-in)

New `raster_glyph(..., hint: true)` flag enables a small Latin
blue-zone autohinter. At font load time we sample 'H', 'x', 'p',
'l' to extract cap-height / x-height / descender / ascender in
font units. At raster time those values are scaled and rounded to
integer pixel rows for the requested size; every outline Y is then
remapped linearly between the snapped zones. Points landing on a
blue zone are pixel-perfect; intermediate features drift
proportionally.

The visible effect: bottom-of-S / bottom-of-e / bottom-of-c at
body sizes (10-14 px on 96 DPI) no longer split across two
half-coverage rows. The unhinted-outline "fluffy" artifact goes
away. Designed as a non-blocking interim to a full FreeType-style
autohinter or TrueType bytecode interpreter, neither of which is
on the roadmap.

Latin-only. Non-Latin fonts (Arabic / Devanagari / CJK / Khmer)
miss the reference codepoints during sampling, so
`Font._hint_metrics.valid` stays `false` and the flag is silently
a no-op — the autohinter heuristic would damage glyph shapes more
than help on those scripts. The check is per-font, so a font that
lacks 'H' (a script-specific font with no Latin coverage)
gracefully degrades to unhinted rendering.

Other limitations baked in:

- **Y-only.** No vertical stem snapping yet — the symptom we're
  fixing is bottom-of-S fluffiness, which is purely a Y artifact.
  Subpixel-x positioning still works the same.
- **No overshoot preservation.** Round letters like O lose their
  small "below the baseline" overshoot at small sizes. Most
  hinting policies do this anyway at body sizes — overshoot is a
  display-size feature.
- **Linear interpolation between zones.** Real autohinters detect
  stems and snap them individually; this version just lerps. The
  bottom of S happens to coincide with the baseline blue zone in
  virtually every font, so the lerp gives the right answer there.

### Added — UAX #15 Unicode normalization (NFC / NFD / NFKC / NFKD)

New `normalize` package: 20 034 / 20 034 NormalizationTest.txt
rows pass on every conformance check (NFC against c1..c3, NFC
against c4..c5, NFD against c1..c3, NFD against c4..c5, NFKC and
NFKD against all 5 source columns). All four normalization forms
land on the first run after fixing a `g_decomp` mutation-during-
iteration bug in the transitive-expansion pass.

Public surface:

```odin
to_nfc(s)   -> string  // canonical composition
to_nfd(s)   -> string  // canonical decomposition
to_nfkc(s)  -> string  // compatibility composition
to_nfkd(s)  -> string  // compatibility decomposition
is_nfc(s)   -> bool
is_nfd(s)   -> bool
ccc(r)      -> u8      // Canonical_Combining_Class
```

Algorithm details:

- **Decomposition table** is built once from `UnicodeData.txt` —
  per-codepoint canonical and compatibility decomposition mappings
  stored as `(cp, off, count, is_compat)` into a flat rune array.
  At init time we expand all entries *transitively* so the runtime
  decompose path doesn't recurse — one indirection per codepoint.

- **Hangul decomposition is algorithmic** — L V (T) computed from
  the syllable index, no table lookup needed. Composition mirrors:
  L + V → LV, LV + T → LVT.

- **Composition table** is derived from the canonical-decomposition
  entries with 2 codepoints, filtered against the Unicode
  `Full_Composition_Exclusion` property (which folds in script-
  specific exclusions, singletons, and non-starter decompositions
  in one list).

- **Canonical reordering** is an in-place bubble sort over each
  maximal run of non-starter codepoints, by CCC.

- **NFC composition pass** walks the decomposed runes left to
  right tracking the last starter and the highest CCC seen since
  that starter. `last_class < cccr` guards against "blocked"
  composition per UAX #15 D115 — composes immediately if the pair
  isn't blocked, otherwise emits the mark / starter unchanged.

### Added — UAX #29 SentenceBreakTest 100.00 % conformance

New `itemize.Sentence_Iter` over UAX #29 sentence boundaries.
512 / 512 SentenceBreakTest.txt rows pass. Default is no-break
(SB998); explicit breaks come from SB4 (after CR/LF/Sep) and
SB11 (after a SATerm Close* Sp* ParaSep? tail). The exception
rules SB6/SB7/SB8/SB8a/SB9/SB10 keep abbreviations ("U.S."),
decimals ("3.4"), trailing punctuation (`."`), and lowercase
continuations ("etc. and so on") inside the same sentence.

Notable wrinkles:

- **SB6 / SB7 are literal pairs** — the Numeric (SB6) or Upper
  (SB7) must immediately follow the ATerm. We track `close_seen`
  separately from `sp_seen` so `etc.)' T` still breaks before the
  T (a Close intervenes between ATerm and Upper, so SB7 doesn't
  fire), while `U.S` keeps SB7's no-break.

- **SB5 has a ParaSep exception** — Extend / Format are absorbed
  into the previous cluster *except* after CR / LF / Sep, where
  they keep their own break-causing position so SB4 still fires
  at the right place.

- **SB8 lookahead is unbounded** — when the codepoint after the
  Close* Sp* tail is neither Letter nor Sentence-Break, we scan
  forward through neutral codepoints until we either find Lower
  (no break, SB8 fires) or hit one of {OLetter, Upper, ParaSep,
  SATerm} (break, SB11 fires).

### Added — UAX #29 WordBreakTest 100.00 % conformance

New `itemize.Word_Iter` / `itemize.word_iter_make` /
`itemize.word_iter_next` iterator over UAX #29 word boundaries.
1 944 / 1 944 WordBreakTest.txt rows pass. The implementation
walks codepoints, classifies each by Word_Break property
(WordBreakProperty.txt + emoji-data Extended_Pictographic as a
fallback for codepoints like U+24C2 that carry both ALetter and
Ext_Pict), and applies WB1..WB17 in spec order.

Tricky pieces:

- **WB3c uses LITERAL prev**, not the WB4-absorbed cluster class.
  `÷ 200D × 0308 ÷ 24C2 ÷` breaks between the Extend and the
  Ext_Pict because once Extend has intervened the ZWJ is no longer
  immediately adjacent. `÷ 0061 × 200D × 1F6D1 ÷` correctly binds
  the trailing emoji because the literal prev at that boundary is
  still ZWJ even though it was absorbed into the ALetter cluster.
- **WB3c falls back to Extended_Pictographic shadow table** —
  `÷ 200D × 24C2 ÷` is no-break because U+24C2 is Ext_Pict via
  emoji-data even though its primary Word_Break class is ALetter.
- **WB7b adds one-codepoint lookahead** — HL × DQ only binds when
  another HL follows, so `÷ 05D0 ÷ 0022 ÷` breaks and
  `÷ 05D0 × 0022 × 05D0 ÷` holds together.
- **WB7c uses a dedicated `pre_dq_was_hl` flag** — the DQ isn't
  part of the standard MidLetter/Quote buffering, so the two-back
  state for the second HL needs its own slot.

### Added — UAX #14 LineBreakTest conformance: 99.4 % → 99.94 %

Eight spec-pair-table rules landed; line-break conformance jumps
from 120 residual mismatches to 18 (out of 19 338 test rows).

- **LB20a** — Don't break after a hyphen that follows sot or a
  break-causing class (sot|BK|CR|LF|NL|OP|QU|SP|ZW) (HH|HY) ×
  (AL|HL). Closes 42 mismatches involving Hebrew maqaf at
  paragraph start.
- **LB12a HH** — Add HH (Hebrew hyphen) to the exception list
  that allows a break before GL after a hyphen.
- **LB21b** — SY × HL: solidus + Hebrew letter stays together.
- **LB25 NU × PO / NU × PR** — number followed by post/prefix
  ("5%", "100€").
- **LB25 HY × NU** — hyphen feeding a number ("-5").
- **LB25 SY × NU** — solidus inside an open numeric chain only
  (gated by in-num-chain state); IS × NU unconditional.
- **LB8 over LB15** — ZW × always allows break, even when the
  following Pf-QU would otherwise trigger an LB15b override.
- **LB8a propagation** — track ZWJ-ness through the LB9
  CM-absorption so ZWJ × X holds even after the LB10 fallback
  reclassifies leading ZWJ as AL.
- **LB28a (AK|◌|AS) VI × (AK|◌)** — close the Brahmic Aksara
  cluster across the virama with state from the prior position.
- **LB30b narrowing + second arm** — only EB × EM (not ID × EM);
  231A WATCH × EM correctly produces a break. The second arm
  ([Extended_Pictographic & Cn] × EM) is implemented via a small
  hardcoded range table covering the Unicode-17 reserved emoji
  blocks, so future-emoji codepoints bind to skin-tone modifiers
  even before they're formally assigned.
- **LB25 (PR | PO) × (OP | HY) NU** — prefix + open paren / hyphen
  followed by a digit binds ("$-5", "€(123)"). Implemented as a
  single-glyph lookahead override at the walker level so non-
  numeric pairs (like a punctuation paren) still allow break.

### Added — UAX #9 BidiCharacterTest 100.00 % conformance

### Added — UAX #9 BidiCharacterTest 100.00 % conformance

The two residual deeply-nested empty-RLE/PDF cases now pass.
ISR formation tunnels through `all-BN` level runs when they sit
at a *higher* level than the surrounding real runs (i.e.
represent deeper nesting, not a neighbouring scope). The level
check prevents the rule from over-eagerly joining same-level
runs separated by content at lower levels.

91 707 / 91 707 rows pass. The two cases that were marked
`spec-vs-impl ambiguity` in the v0.9.2 known-gaps section are
closed.

### Added — Full 28 COLR composite blend modes

v0.9.2 hand-coded the 12 most-common modes. v1.0 finishes the
spec: DestOver, SrcAtop, DestAtop, Xor, Overlay, ColorDodge,
ColorBurn, HardLight, SoftLight, Difference, Exclusion, plus the
4 HSL non-separable variants (Hue / Sat / Color / Luminosity).
Math follows the W3C compositing + blending reference.

New `raster.test_composite_pixel` exposes the otherwise-private
compositor for pin-tests. Three checks (Multiply, Screen,
Difference) anchor the math against known values; any regression
in `composite_pixel` shows up immediately.

### Added — Thai word-break dictionary

`linebreak/thai_dict.odin` embeds the PyThaiNLP `words_th.txt`
corpus (~62 k entries, CC-BY-SA) and builds a trie at process
start for longest-match word segmentation. `layout_paragraph`
calls `linebreak.thai_segment_breaks` after the standard LB scan;
every Thai run gets the dictionary applied and the resulting
word boundaries are added to the allowed-breaks bitset.

Without this Thai paragraphs render as one giant unbreakable
word (SA-class chars resolve to AL by UAX #14). With it Thai
lines reflow at word boundaries the way every other script does.

### Added — API.md refreshed to v1.0

Reflects the Indic + SEA shapers, full bidi + grapheme
conformance, all 28 composite modes, Thai word-break, expanded
script-coverage table.

### Known gaps tracked for 1.0.x patch releases

- **CFF2 ligature component tracking** — GPOS lookup type 5
  (mark-to-ligature) currently attaches every mark to the last
  component of the ligature. Correct per-component bookkeeping
  needs the shape pipeline to record component spans on each
  output glyph during GSUB type 4 ligation. Patch-level work.
- **TrueType hinting** — modern displays don't need it; only
  added if real demand emerges.
- **Hyphenation / Knuth–Plass justification** — post-v1.0
  separate release.

### Breaking changes

*None.* All v0.9.2 public API stays source-compatible. The
v1.0 release is feature additions + conformance polish; every
signature in `API.md` matches what v0.9.2 shipped.

## 0.9.2 — 2026-05-14

First public release. Pure-Odin modern text engine —
parse → itemize → shape → bidi → linebreak → rasterize → atlas,
all wired end-to-end with the bench / fuzz / golden / conformance
harnesses in place. API frozen at this revision; see
[`API.md`](API.md). Unicode version targeted: 17.0.

### What works

- **Parser**: OpenType / TrueType outlines (`glyf`, composite, CFF,
  CFF2 incl. non-default instance via Item Variation Store).
  Variable-font axes via `fvar` + `avar` + `gvar` + `HVAR` + `MVAR`.
  `cmap` (format 4 + 12), `hhea`, `hmtx`, `loca`, `maxp`, `head`,
  `GDEF`, `GSUB` (lookup types 1, 4, 5, 6 formats 1/2/3),
  `GPOS` (lookup types 2f1/f2, 4, 5, 6), `COLR` (v0 + v1), `CPAL`.
- **Shaper**: full GSUB feature application (`ccmp`, `locl`, `rlig`,
  `liga`, `clig`, `calt`); GPOS pair kerning + mark-to-base +
  mark-to-mark + mark-to-ligature; Arabic cursive-joining state
  machine producing `isol` / `init` / `medi` / `fina` forms.
- **Indic shaping for the full Brahmic family** —
  Devanagari, Bengali, Gujarati, Kannada, Odia, Tamil, Telugu,
  Malayalam, Gurmukhi. Syllable reorder (reph + pre-base matra),
  Indic feature pipeline in spec order (`locl` / `nukt` / `akhn` /
  `rphf` / `rkrf` / `pref` / `blwf` / `abvf` / `half` / `pstf` /
  `vatu` / `cjct` / `init` / `pres` / `abvs` / `blws` / `psts` /
  `haln`). v2 script tags tried first (`dev2`, `beng2`, etc.),
  fallback to v1 for legacy fonts. All 9 scripts verified
  byte-for-byte against HarfBuzz on canonical syllables.
- **SEA shaping (canonical syllables)** — Thai, Lao, Khmer,
  Myanmar shape correctly on the common syllable shapes
  (bare consonant, above / below vowels, pre-vowels, tones,
  simple medials). Thai / Lao route through standard GSUB
  (visual-order pre-vowels); Khmer uses the Indic pipeline
  with `Left`-IPC reorder; Myanmar handles medial RA / medial YA
  via the same path.
- **Bidi**: UAX #9 at **99.998 %** conformance against
  `BidiCharacterTest.txt` (91 705 / 91 707). Isolating-run
  sequences, FSI lookahead, N0 bracket pairs with canonical-
  equivalence matching, BD16 stack-overflow handling matching
  ICU, L1 segment separator reset, full X / W / N / I / L
  resolution.
- **Itemize**: UAX #24 script segmentation, UAX #29 extended
  grapheme clusters at **100.00 %** conformance against
  `GraphemeBreakTest.txt`. Handles Indic conjunct sequences,
  emoji ZWJ chains, regional-indicator pairs.
- **Linebreak**: UAX #14 pair-rule engine, plus LB15a/b context
  quotation, LB28a Aksara bind, LB30 East-Asian-Width OP, LB25
  number chains. **99.4 %** conformance against `LineBreakTest.txt`.
- **Rasterizer**: analytic-x scanline with 4× y super-sampling,
  4-bucket subpixel-x offset. TrueType + CFF + CFF2 outlines.
  Variable-font deltas applied to points before rasterization.
- **Colour glyphs**: COLRv0 layered, COLRv1 with linear / radial /
  sweep gradient rasterization, 13 of 25 spec composite blend
  modes (SrcOver / SrcIn / SrcOut / DestIn / DestOut / Plus /
  Screen / Multiply / Darken / Lighten / Clear / Src / Dest;
  others fall back to SrcOver).
- **Atlas**: shelf-packed with per-page dirty-rect tracking,
  alpha + RGBA pages, automatic page allocation on overflow.

### What's left for v1.0

- **Thai word-break dictionary** — shaping is correct, line layout
  currently falls back to ASCII rules.
- **Khmer complex clusters** — COENG-driven multi-consonant
  subscript chains need a dedicated cluster engine.
- **Full Myanmar shaping** — medial reorder, asat handling, kinzi.
- **Bidi deep-nested empty RLE/PDF** — 2 BidiCharacterTest cases
  diverge from ICU; spec-vs-impl ambiguities that need a deeper
  rework.
- **Remaining COLR composite modes** — HSL variants + the harder
  PDF blend modes (~5 % of real-world COLRv1 fonts).

### Perf

Snapshot in `bench/results/v0.9-rc1-baseline.txt`. Headline number:
5 000-word cold paragraph layout in 32.6 ms (target 30 ms; 1.09×,
within noise). Cache hits are zero-allocation. Indic / SEA work
didn't touch the Latin hot path — bench unchanged.

### Tested fonts

The test suite exercises eleven fonts when they're present in
`tests/fonts/` — see that directory's README for the list and
sources. CI fetches them on a best-effort basis; missing fonts
skip their tests rather than failing the build.

### API stability

`API.md` documents the v1.0-rc surface. v0.9 → v1.0 changes will
be additive only; existing call sites keep compiling unchanged.
v1.0 ships when the items in *What's left for v1.0* above land.
