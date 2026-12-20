/*
Package shape turns a UTF-8 run into a sequence of positioned glyph
IDs by applying the font's GSUB (substitution) and GPOS (positioning)
tables.

v0.1 scope:
  - LTR Latin / Cyrillic / Greek.
  - GSUB: liga, clig, calt, rlig, locl, ccmp.
  - GPOS: kern (pair positioning).
  - No script/language fallback at this layer — the caller passes a
    pre-resolved (script, language) pair. The itemizer's job to pick
    them.

Cluster tracking is approximate at v0.1 — every glyph carries
`cluster = byte_offset_of_first_codepoint_at_input`. Ligatures retain
the cluster of the *first* input glyph; the trailing inputs disappear.
*/
package shape

import "../parse"

// Shaped_Glyph is one output glyph from `shape_run`. Coordinates are in
// pixel space: caller-friendly, no per-call font-unit conversion.
//
// `cluster` is the byte index of the source codepoint within the input
// string. Multiple glyphs may share a cluster (when one codepoint
// produces several glyphs); a single glyph may span multiple clusters
// (ligation).
Shaped_Glyph :: struct {
	glyph_id:  parse.Glyph_ID,
	cluster:   u32,
	x_advance: f32,
	y_advance: f32,
	x_offset:  f32,
	y_offset:  f32,
}

// Shape_Inputs is the set of parsed tables `shape_run` consumes. Pass
// `gsub = nil` / `gpos = nil` for fonts that lack those tables — the
// shaper degrades gracefully (advances from `hmtx` only, no
// substitution, no kerning).
//
// `hvar` + `axis_values` are optional variable-font state. When
// supplied, the shaper applies HVAR advance-width deltas so the
// emitted `x_advance` tracks the selected instance.
Shape_Inputs :: struct {
	cmap:         ^parse.Cmap,
	hmtx:         ^parse.Hmtx_Table,
	gsub:         ^parse.Gsub,                // may be nil
	gpos:         ^parse.Gpos,                // may be nil
	gdef:         ^parse.Gdef,                // may be nil; tells marks from bases
	hvar:         ^parse.Hvar,                // may be nil (static font or no HVAR)
	axis_values:  []f32,                       // nil or all-zero → default instance
	units_per_em: u16,
}

// Feature is a discretionary GSUB feature a caller may switch off per call.
// The mandatory features (ccmp, locl, rlig) are always applied and are not
// representable here — they are correctness, not preference.
//
// Deprecated: prefer `Shape_Run_Opts.features`, which can turn any tag on
// or off. Kept so existing callers keep compiling.
Feature :: enum u8 {
	Ligatures,             // liga
	Contextual_Ligatures,  // clig
	Contextual_Alternates, // calt (code-font -> == != … ligatures fire here)
}

// Feature_Setting turns one OpenType feature on or off for a call, in the
// HarfBuzz style. `value` 0 disables the tag; non-zero enables it. Tags
// the shaper doesn't apply are a silent no-op.
Feature_Setting :: struct {
	tag:   parse.Tag,                          // e.g. parse.FEAT_SMCP
	value: u32,                                // 0 = off, non-zero = on
}

// Mark_Widths: what a script's shaping does with the advance of a GDEF
// mark. Matches HarfBuzz's per-shaper choice.
@(private)
Mark_Widths :: enum u8 {
	Zero_Late,  // zeroed after GPOS (the default)
	Zero_Early, // zeroed before GPOS, so GPOS may still give it a width
	Keep,       // left as the font has it
}

@(private)
mark_widths :: proc(script: parse.Tag) -> Mark_Widths {
	switch script {
	case parse.tag("mymr"), parse.tag("mym2"): return .Zero_Early
	case parse.tag("hang"):                    return .Keep
	}
	return .Keep if is_indic_script(script) else .Zero_Late
}

// is_rtl_script: is a run of this script laid out right to left? Shaping
// sees glyphs in logical order; layout reverses RTL runs afterwards.
@(private)
is_rtl_script :: proc(script: parse.Tag) -> bool {
	switch script {
	case parse.tag("arab"), parse.tag("hebr"), parse.tag("syrc"), parse.tag("thaa"),
	     parse.tag("nkoo"), parse.tag("samr"), parse.tag("mand"), parse.tag("adlm"),
	     parse.tag("rohg"), parse.tag("mend"), parse.tag("phnx"), parse.tag("armi"),
	     parse.tag("avst"), parse.tag("lydi"), parse.tag("cprt"), parse.tag("khar"):
		return true
	}
	return false
}

// Shape_Run_Opts is the per-call options.
Shape_Run_Opts :: struct {
	script:   parse.Tag,                       // e.g. parse.LATN_SCRIPT
	language: parse.Tag,                       // e.g. parse.DFLT_LANG
	// Per-call feature overrides. A setting's `value` turns its tag on or
	// off; features not named keep their default (liga/clig/calt on, the
	// rest off). Known tags apply in canonical order; any other tag applies
	// after, in list order. `kern` (GPOS) obeys its setting too. Changes
	// glyph advances, so shape and measure with the same settings.
	features: []Feature_Setting,
	// Deprecated: discretionary features to switch off. Folded into the
	// same resolution as `features`; a `features` entry for the same tag
	// wins. Prefer `features`.
	disable_features: bit_set[Feature],
}

// feature_value resolves whether `tag` is on, starting from `default_on`
// and letting the last matching `features` entry decide. Deprecated
// `disable_features` is applied by the caller before this.
@(private)
feature_value :: proc(settings: []Feature_Setting, tag: parse.Tag, default_on: bool) -> bool {
	on := default_on
	for s in settings { if s.tag == tag { on = s.value != 0 } }
	return on
}

// replay_removals re-applies the glyph deletions a GSUB pass made onto the
// parallel cluster/ignorable arrays, in the same order, so a ligature
// keeps every later glyph's cluster correct.
@(private)
replay_removals :: proc(removed: []int, clusters: ^[dynamic]u32, ignorable: ^[dynamic]bool) {
	for idx in removed {
		if idx < len(clusters^)  { ordered_remove(clusters, idx) }
		if idx < len(ignorable^) { ordered_remove(ignorable, idx) }
	}
}

@(private)
axis_values_non_default :: proc(values: []f32) -> bool {
	for v in values { if v != 0 { return true } }
	return false
}

// is_default_ignorable reports Unicode Default_Ignorable_Code_Point —
// LRM / RLM / ALM, ZWJ / ZWNJ, variation selectors, and friends. These
// carry meaning for bidi and joining but must not paint: HarfBuzz emits
// them as a zero-advance space, and without that U+061C ARABIC LETTER
// MARK rendered as a visible 0.6 em glyph in the middle of Arabic text.
//
// 17 ranges from Unicode 17.0 `tools/ucd/DerivedCoreProperties.txt`
// (property `Default_Ignorable_Code_Point`).
is_default_ignorable :: proc(r: rune) -> bool {
	switch r {
	case 0x00AD, 0x034F, 0x061C, 0x115F..=0x1160,
	     0x17B4..=0x17B5, 0x180B..=0x180F, 0x200B..=0x200F, 0x202A..=0x202E,
	     0x2060..=0x206F, 0x3164, 0xFE00..=0xFE0F, 0xFEFF,
	     0xFFA0, 0xFFF0..=0xFFF8, 0x1BCA0..=0x1BCA3, 0x1D173..=0x1D17A,
	     0xE0000..=0xE0FFF:
		return true
	}
	return false
}

// is_hard_break_control reports a mandatory line/paragraph-break control
// (UAX #14 BK, plus CR / LF / NEL). No font has a glyph for these, so the
// cmap maps them to .notdef — and many fonts ship a *drawable* .notdef box
// (SF Compact, Roboto, Inter, …), which paints a visible box at every hard
// break. They drive line breaking but must never paint, so they are blanked
// exactly like a default-ignorable: kept in the cluster stream as a
// zero-advance space, never drawn.
@(private)
is_hard_break_control :: proc(r: rune) -> bool {
	switch r {
	case 0x000A, 0x000B, 0x000C, 0x000D, 0x0085, 0x2028, 0x2029:
		return true
	}
	return false
}

// is_nonprinting_control reports a C0 / C1 / DEL control that has no display
// form — NUL, BEL, backspace, the device controls, DEL, and the C1 block —
// other than TAB (handled as a space) and the hard line-break controls above.
// Like those, the cmap maps them to a (possibly drawable) .notdef, so they are
// blanked to a zero-advance space: present in the cluster stream, never drawn.
// Genuinely missing *printable* glyphs are left as .notdef on purpose — that
// box is the correct "this glyph is missing" signal.
@(private)
is_nonprinting_control :: proc(r: rune) -> bool {
	switch r {
	case 0x0000..=0x0008, 0x000E..=0x001F, 0x007F,
	     0x0080..=0x0084, 0x0086..=0x009F:
		return true
	}
	return false
}

// shape_run shapes `text` for one font at `size` pixels, appending to
// `out`. Existing entries in `out` are kept — the caller can reuse the
// dynamic array across calls. Allocations made during shaping land in
// `context.temp_allocator` and are not held past the call.
shape_run :: proc(in_: ^Shape_Inputs, opts: Shape_Run_Opts, text: string, size: f32, out: ^[dynamic]Shaped_Glyph) {
	scale := size / f32(in_.units_per_em)

	// Stage 1: map codepoints to glyph IDs, recording the source byte
	// offset for cluster tracking + the raw rune for downstream
	// Arabic / joining state computation.
	gids     := make([dynamic]parse.Glyph_ID, 0, len(text), context.temp_allocator)
	clusters := make([dynamic]u32,            0, len(text), context.temp_allocator)
	runes    := make([dynamic]rune,           0, len(text), context.temp_allocator)

	// Parallel to `gids`: marks the positions that came from a
	// Default_Ignorable codepoint, so stage 5 can blank them. Tracked
	// here because this is the only point where the rune → glyph mapping
	// is exactly 1:1; it follows `clusters` through the GSUB resizes.
	ignorable := make([dynamic]bool, 0, len(text), context.temp_allocator)

	byte_idx: u32 = 0
	for r in text {
		gid := parse.cmap_lookup(in_.cmap, r)
		// A tab the font doesn't map (cmap → .notdef) is whitespace, not a
		// break: render it as the font's space (one space wide) rather than a
		// box. A font that maps tab to its own glyph keeps it. True tab-stop
		// expansion is the caller's job, before shaping.
		if r == '\t' && gid == 0 {
			if sp := parse.cmap_lookup(in_.cmap, ' '); sp != 0 { gid = sp }
		}
		append(&gids, gid)
		append(&clusters, byte_idx)
		append(&runes, r)
		append(&ignorable, is_default_ignorable(r) || is_hard_break_control(r) || is_nonprinting_control(r))

		// Advance byte index by the UTF-8 length of the codepoint we
		// just consumed.
		if r < 0x80 { byte_idx += 1 }
		else if r < 0x800 { byte_idx += 2 }
		else if r < 0x10000 { byte_idx += 3 }
		else { byte_idx += 4 }
	}

	// Stage 1b: Arabic / cursive-joining per-position substitution.
	// For runs whose script is `arab` (or another joining script),
	// compute each glyph's joining form and apply the matching
	// `isol` / `init` / `medi` / `fina` GSUB feature *only at that
	// position*. Buffer-wide `gsub_apply_feature` over-substitutes;
	// per-position gating is what HarfBuzz and friends do.
	if in_.gsub != nil && opts.script == parse.tag("arab") {
		forms := make([]Joining_Form, len(runes), context.temp_allocator)
		arabic_join_state(runes[:], forms)
		for i in 0..<len(forms) {
			ft: parse.Tag
			switch forms[i] {
			case .Isolated: ft = parse.tag("isol")
			case .Initial:  ft = parse.tag("init")
			case .Medial:   ft = parse.tag("medi")
			case .Final:    ft = parse.tag("fina")
			}
			parse.gsub_apply_single_at(in_.gsub, gids[:], i, opts.script, opts.language, ft)
		}
	}

	// Stage 1c: Indic shaping. For Devanagari + sibling scripts run
	// the syllable-aware reordering + Indic feature sequence BEFORE
	// the script-agnostic GSUB stage so its rphf / blwf / half / etc.
	// see the right glyph input order. The generic `liga` / `calt`
	// stage below then composes any remaining ligatures on top.
	if in_.gsub != nil && is_indic_script(opts.script) {
		indic_shape(in_.gsub, &gids, &clusters, &ignorable, runes[:], opts.script, opts.language)
	}

	// Stage 2: GSUB. Apply v0.1 features in the canonical order. The
	// cluster array is rewritten in parallel as ligatures collapse
	// glyphs.
	if in_.gsub != nil {
		// ccmp / locl / rlig are mandatory (correctness) and always run.
		// The rest default on (liga/clig/calt) or off, and each obeys
		// `opts.features`; liga/clig/calt also honour the deprecated
		// `disable_features`. Applied in canonical order.
		Stage :: struct { tag: parse.Tag, opt: Maybe(Feature), default_on, mandatory: bool }
		stages := [?]Stage{
			{parse.FEAT_CCMP, nil,                    true,  true},
			{parse.FEAT_LOCL, nil,                    true,  true},
			{parse.FEAT_RLIG, nil,                    true,  true},
			{parse.FEAT_CASE, nil,                    false, false},
			{parse.FEAT_SMCP, nil,                    false, false},
			{parse.FEAT_C2SC, nil,                    false, false},
			{parse.FEAT_ONUM, nil,                    false, false},
			{parse.FEAT_LIGA, .Ligatures,             true,  false},
			{parse.FEAT_CLIG, .Contextual_Ligatures,  true,  false},
			{parse.FEAT_DLIG, nil,                    false, false},
			{parse.FEAT_CALT, .Contextual_Alternates, true,  false},
		}
		removed := make([dynamic]int, 0, 8, context.temp_allocator)
		for st in stages {
			on := st.default_on
			if !st.mandatory {
				if f, ok := st.opt.?; ok && f in opts.disable_features { on = false }
				on = feature_value(opts.features, st.tag, on)
			}
			if !on { continue }
			clear(&removed)
			parse.gsub_apply_feature(in_.gsub, &gids, opts.script, opts.language, st.tag, &removed)
			replay_removals(removed[:], &clusters, &ignorable)
		}
		// Caller features outside the canonical set (ss01, salt, hist,
		// pnum/tnum/lnum, …): apply any turned on, in list order. `kern`
		// is GPOS, handled below.
		for s in opts.features {
			if s.value == 0 || s.tag == parse.FEAT_KERN { continue }
			known := false
			for st in stages { if st.tag == s.tag { known = true; break } }
			if known { continue }
			clear(&removed)
			parse.gsub_apply_feature(in_.gsub, &gids, opts.script, opts.language, s.tag, &removed)
			replay_removals(removed[:], &clusters, &ignorable)
		}
	}

	// Stage 3: per-glyph horizontal advance from hmtx.
	adjusts := make([]parse.Pos_Adjust, len(gids), context.temp_allocator)

	// With GDEF glyph classes, positioning follows the OpenType model (see
	// `parse.gpos_position`): `attach[i]` is the glyph mark i hangs from.
	marks:  []bool
	attach: []i32
	if in_.gpos != nil && parse.gdef_has_classes(in_.gdef) {
		marks  = make([]bool, len(gids), context.temp_allocator)
		attach = make([]i32,  len(gids), context.temp_allocator)
		for gid, i in gids {
			attach[i] = -1
			marks[i]  = parse.gdef_glyph_class(in_.gdef, gid) == .Mark
		}
	}

	// Stage 4: GPOS — apply pair-positioning + mark-attachment
	// features in font units. `kern` adjusts advance/letter spacing;
	// `mark` snaps mark glyphs to base-glyph anchor points; `mkmk`
	// stacks marks on previously-placed marks.
	if in_.gpos != nil {
		// kern is discretionary (a caller spacing text out turns it off);
		// the mark features are correctness and always run.
		kern := feature_value(opts.features, parse.FEAT_KERN, true)
		if attach != nil {
			// `dist`, `abvm` and `blwm` are where Indic and South-East
			// Asian fonts keep their spacing and mark positions.
			feats := [6]parse.Tag{parse.tag("dist"), parse.tag("abvm"), parse.tag("blwm"), parse.tag("mark"), parse.tag("mkmk"), parse.FEAT_KERN}
			transparent := make([]bool, len(gids), context.temp_allocator)
			for i in 0..<min(len(gids), len(ignorable)) { transparent[i] = ignorable[i] }
			parse.gpos_position(in_.gpos, in_.gdef, gids[:], adjusts, opts.script, opts.language, feats[:6 if kern else 5], transparent, attach)
		} else {
			if kern {
				parse.gpos_apply_feature(in_.gpos, gids[:], adjusts, opts.script, opts.language, parse.FEAT_KERN)
			}
			parse.gpos_apply_feature(in_.gpos, gids[:], adjusts, opts.script, opts.language, parse.tag("mark"))
			parse.gpos_apply_feature(in_.gpos, gids[:], adjusts, opts.script, opts.language, parse.tag("mkmk"))
		}
	}

	// Final advances and offsets, in font units.
	apply_hvar := in_.hvar != nil && axis_values_non_default(in_.axis_values)
	widths := mark_widths(opts.script)
	adv   := make([]f32, len(gids), context.temp_allocator)
	x_off := make([]f32, len(gids), context.temp_allocator)
	y_off := make([]f32, len(gids), context.temp_allocator)
	for i in 0..<len(gids) {
		m := parse.hmtx_glyph_metric(in_.hmtx, gids[i])
		a := f32(m.advance_width)
		if apply_hvar {
			a += f32(parse.hvar_advance_delta(in_.hvar, gids[i], in_.axis_values))
		}
		// A mark takes no room of its own: it sits on its base. (Indic
		// fonts are designed with spacing marks, so those keep theirs.)
		is_mark := marks != nil && marks[i]
		if is_mark && widths == .Zero_Early { a = 0 }
		a += f32(adjusts[i].x_advance)
		if is_mark && widths == .Zero_Late { a = 0 }
		if i < len(ignorable) && ignorable[i] { a = 0 }
		adv[i]   = a
		x_off[i] = f32(adjusts[i].x_placement)
		y_off[i] = f32(adjusts[i].y_placement)
	}

	// Resolve attachments. GPOS gave each attached mark the difference of
	// the two anchors, as if mark and target shared an origin. The pen has
	// in fact moved between them, so take that off, and add the target's
	// own offset (a mark on a mark, or a base that was itself shifted).
	// Left to right the pen passed the target and everything up to the
	// mark; right to left the run is reversed later, so the mark is drawn
	// first and the pen passes it and the marks between. Targets precede
	// their marks, so one forward pass resolves chains.
	if attach != nil {
		before := make([]f32, len(gids) + 1, context.temp_allocator) // before[k] = Σ adv[0 ..< k]
		for i in 0..<len(gids) { before[i + 1] = before[i] + adv[i] }
		rtl := is_rtl_script(opts.script)
		for i in 0..<len(gids) {
			j := int(attach[i])
			if j < 0 || j >= i { continue }
			x_off[i] += x_off[j]
			y_off[i] += y_off[j]
			if rtl {
				x_off[i] += before[i + 1] - before[j + 1]
			} else {
				x_off[i] -= before[i] - before[j]
			}
		}
	}

	// Stage 5: emit Shaped_Glyph slice in pixel space.
	for i in 0..<len(gids) {
		advance_units := adv[i]
		x_off_units   := x_off[i]
		y_off_units   := y_off[i]

		cluster: u32 = 0
		if i < len(clusters) { cluster = clusters[i] }

		// Default-ignorables (LRM / RLM / ALM, ZWJ / ZWNJ, variation
		// selectors) and hard line-break controls (LF / CR / NEL / LS / PS)
		// have done their job in the joining / bidi / line-break passes and
		// must not paint. Emit the font's space glyph at zero
		// advance where it has one (HarfBuzz's default — keeps the glyph
		// and its cluster in the run). Where the font ships no space glyph
		// — many emoji fonts don't, and a variation selector routes to the
		// emoji font — that lookup returns .notdef, which WOULD draw a box,
		// so drop the glyph entirely instead (HarfBuzz's
		// REMOVE_DEFAULT_IGNORABLES). Dropping paints nothing, adds no
		// width (the advance was already zero), and leaves the surviving
		// glyphs' clusters untouched, so the codepoint's bytes stay
		// attributed to the preceding grapheme.
		gid := gids[i]
		if i < len(ignorable) && ignorable[i] {
			space := parse.cmap_lookup(in_.cmap, ' ')
			if space == 0 { continue }
			gid = space
			advance_units = 0
			x_off_units   = 0
			y_off_units   = 0
		}

		append(out, Shaped_Glyph{
			glyph_id  = gid,
			cluster   = cluster,
			x_advance = advance_units * scale,
			y_advance = f32(adjusts[i].y_advance) * scale,
			x_offset  = x_off_units * scale,
			y_offset  = y_off_units * scale,
		})
	}
}
