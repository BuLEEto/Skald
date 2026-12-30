package skald

import "core:math"
import "core:strings"

// layout.odin is Phase 4's constraint-driven layout walker. Every View has
// two sizes: its *intrinsic* size (what the node would take if unconstrained)
// and its *assigned* size (what its parent hands down after flex and
// alignment have been resolved). `view_size` reports the former; `render_view`
// consumes the latter.
//
// Stacks do the real work. On entry they have an assigned size from their
// parent; from that they subtract padding and spacing, measure non-flex
// children intrinsically, hand the remainder to flex children in proportion
// to their weights, then position each child according to `main_align` and
// `cross_align`.

// view_height_for_width returns the height a view would occupy if it
// were assigned `width` on the cross axis. For most views this equals
// `view_size(v).y` because their height doesn't depend on width — a
// rect, a button, an image. For `View_Wrap_Row` it differs because the
// number of wrapped lines depends on the assigned width; for nested
// `View_Stack` columns with stretch cross_align it propagates that
// constraint through, so a wrap_row buried two columns deep still
// reserves the right vertical space when the window narrows.
//
// Used by `stack_render` when laying out a stretching column: each
// child's height is queried via this helper at the parent's
// inner-cross width, so the column reserves enough room for any
// wrap-driven growth in its descendants. Without this, a wrap_row
// inside a sub-column would render its real wrapped height but the
// sub-column would only have been allocated single-line height,
// causing the wrap_row to overflow into the next sibling.
view_height_for_width :: proc(r: ^Renderer, v: View, width: f32) -> f32 {
	#partial switch vv in v {
	case View_Wrap_Row:
		w := vv.width if vv.width > 0 else width
		return wrap_row_measure_height(r, vv, w)

	case View_Stack:
		if vv.height > 0 { return vv.height }
		if vv.direction != .Column {
			// Row stacks don't propagate the parent's width into per-
			// child height-for-width — children are laid out along the
			// width itself. Fall back to the intrinsic.
			return view_size(r, v).y
		}
		inner_w := width - 2 * vv.padding
		if inner_w < 0 { inner_w = 0 }

		sum: f32 = 0
		for child, i in vv.children {
			// Stretch overrides the child's width, so don't measure it.
			ch_w := inner_w if vv.cross_align == .Stretch else view_size(r, child).x
			sum += view_height_for_width(r, child, ch_w)
			if i < len(vv.children) - 1 { sum += vv.spacing }
		}
		sum += 2 * vv.padding
		return sum

	case View_Flex:
		return view_height_for_width(r, vv.child^, width)

	case View_Opacity:
		return view_height_for_width(r, vv.child^, width)

	case View_Clip:
		return vv.size.y

	case View_Tooltip:
		return view_height_for_width(r, vv.child^, width)

	case View_Zone:
		return view_height_for_width(r, vv.child^, width)
	}
	return view_size(r, v).y
}

// view_size returns a view's intrinsic (unconstrained) pixel size. Text is
// measured against the renderer's fontstash context; stacks recurse to
// aggregate children. `View_Flex` reports its child's intrinsic — weights
// only matter once a parent stack has leftover space to distribute.
view_size :: proc(r: ^Renderer, v: View) -> [2]f32 {
	switch vv in v {
	case View_Rect:
		return vv.size

	case View_Gradient_Rect:
		return vv.size

	case View_Text:
		if vv.max_width > 0 {
			_, lh := measure_text(r, "", vv.size, vv.font)
			// Clip / Ellipsis cap the width but stay on one line (truncate,
			// not wrap), so they reserve a single line's height. Only
			// .Visible wraps to multiple lines.
			if vv.overflow != .Visible {
				return {vv.max_width, lh}
			}
			lines := wrap_text(r, vv.str, vv.max_width, vv.size, vv.font)
			return {vv.max_width, lh * f32(len(lines))}
		}
		// No-wrap path. Embedded line breaks (\n, \r\n, \r) still
		// produce multiple visible rows so user-supplied multi-line
		// text doesn't render as missing-glyph tofu. The strings scan
		// is cheap relative to fontstash shaping and avoids allocating
		// a slice for the common single-line case. `expand_tabs`
		// no-ops when the string contains no \t, so the common case
		// stays allocation-free.
		if strings.contains_any(vv.str, "\n\r") {
			lines := split_lines(vv.str)
			_, lh := measure_text(r, "", vv.size, vv.font)
			max_w: f32
			for line in lines {
				w, _ := measure_text(r, expand_tabs(line), vv.size, vv.font)
				if w > max_w { max_w = w }
			}
			return {max_w, lh * f32(len(lines))}
		}
		w, h := measure_text(r, expand_tabs(vv.str), vv.size, vv.font)
		return {w, h}

	case View_Rich_Text:
		// `wrap_rich_text` already populated `lines` during the view
		// build. Width: max line width when wrapped, else single
		// line's width. Height: sum of per-line heights.
		max_w: f32 = 0
		total_h: f32 = 0
		for ln in vv.lines {
			if ln.width > max_w { max_w = ln.width }
			total_h += ln.height
		}
		if vv.max_width > 0 && max_w < vv.max_width { max_w = vv.max_width }
		return {max_w, total_h}

	case View_Stack:
		// If the stack declares an explicit width/height, use it directly
		// (the equivalent of SizedBox / Container(width:...)). This is
		// what lets a parent row know how wide a "220-px sidebar" is
		// regardless of what fill-axis sentinels its children use.
		if vv.width > 0 && vv.height > 0 { return {vv.width, vv.height} }

		main:  f32 = 0
		cross: f32 = 0
		for child, i in vv.children {
			cs := view_size(r, child)
			axis_main  := vv.direction == .Column ? cs.y : cs.x
			axis_cross := vv.direction == .Column ? cs.x : cs.y

			// Spacers are main-axis only, so ignore their cross contribution.
			_, is_spacer := child.(View_Spacer)
			if !is_spacer { cross = max(cross, axis_cross) }

			main += axis_main
			if i < len(vv.children) - 1 { main += vv.spacing }
		}
		main  += 2 * vv.padding
		cross += 2 * vv.padding

		out_x, out_y: f32
		if vv.direction == .Column { out_x, out_y = cross, main }
		else                        { out_x, out_y = main, cross }
		if vv.width  > 0 { out_x = vv.width  }
		if vv.height > 0 { out_y = vv.height }
		return {out_x, out_y}

	case View_Wrap_Row:
		// Without a declared width we report a natural single-line size:
		// summed child widths + gaps, max child height. With a declared
		// width we compute the wrapped height by laying out children.
		// In a column with stretch cross_align the parent stack_render
		// re-measures us at its inner_cross to get the correct height
		// reservation — that path doesn't need an explicit width here.
		if vv.width > 0 {
			h := wrap_row_measure_height(r, vv, vv.width)
			return {vv.width, h}
		}
		main:  f32 = 0
		cross: f32 = 0
		for child, i in vv.children {
			cs := view_size(r, child)
			main += cs.x
			if cs.y > cross { cross = cs.y }
			if i < len(vv.children) - 1 { main += vv.spacing }
		}
		main  += 2 * vv.padding
		cross += 2 * vv.padding
		return {main, cross}

	case View_Clip:
		return vv.size

	case View_Spacer:
		return {vv.size, vv.size}

	case View_Flex:
		return view_size(r, vv.child^)

	case View_Opacity:
		return view_size(r, vv.child^)

	case View_Button:
		tw, lh := measure_text(r, vv.label, vv.font_size)
		w: f32 = vv.width
		if vv.image != "" {
			if w == 0 { w = vv.image_size + vv.image_gap + tw + 2 * vv.padding.x }
			return {w, max(lh, vv.image_size) + 2 * vv.padding.y}
		}
		if w == 0 { w = tw + 2 * vv.padding.x }
		return {w, lh + 2 * vv.padding.y}

	case View_Text_Input:
		// The builder already resolved height from font_size + padding;
		// width comes in as an explicit value (text inputs always declare
		// one — there's no sensible "fit-content" for an editable field).
		return {vv.width, vv.height}

	case View_Checkbox:
		w: f32 = vv.box_size
		h: f32 = vv.box_size
		if len(vv.label) > 0 {
			tw, lh := measure_text(r, vv.label, vv.font_size)
			w += vv.gap + tw
			if lh > h { h = lh }
		}
		return {w, h}

	case View_Radio:
		w: f32 = vv.box_size
		h: f32 = vv.box_size
		if len(vv.label) > 0 {
			tw, lh := measure_text(r, vv.label, vv.font_size)
			w += vv.gap + tw
			if lh > h { h = lh }
		}
		return {w, h}

	case View_Toggle:
		w: f32 = vv.track_w
		h: f32 = vv.track_h
		if len(vv.label) > 0 {
			tw, lh := measure_text(r, vv.label, vv.font_size)
			w += vv.gap + tw
			if lh > h { h = lh }
		}
		return {w, h}

	case View_Slider:
		return {vv.width, vv.height}

	case View_Progress:
		return {vv.width, vv.height}

	case View_Spinner:
		return {vv.size, vv.size}

	case View_Scroll:
		return vv.size

	case View_Select:
		// Same height recipe as button (font + vertical padding).
		h := vv.font_size + 2 * vv.padding.y
		w: f32 = vv.width
		if w == 0 { w = 160 }
		return {w, h}

	case View_Overlay:
		// Overlays float — they don't contribute intrinsic size to the
		// parent layout. The child's size is used only by the post-pass
		// placement logic in render_overlays.
		return {0, 0}

	case View_Tooltip:
		// Passthrough: the tooltip is a layout-invisible wrapper that
		// adds a hover-delayed bubble but shouldn't change the size
		// the child would've claimed on its own.
		return view_size(r, vv.child^)

	case View_Zone:
		// Passthrough — the zone only exists so the renderer can
		// record the child's rect for hit-testing.
		return view_size(r, vv.child^)

	case View_Dialog:
		// Dialog floats; it queues scrim + card into the overlay list
		// at render time and contributes no size to the parent layout.
		return {0, 0}

	case View_Image:
		// Image claims whatever size the builder computed. A zero on
		// either axis means "fill the assigned axis" (same sentinel
		// convention as View_Rect and View_Stack) — useful for e.g. a
		// hero image that should stretch to the column's width.
		return vv.size

	case View_Split:
		// Split has no intrinsic size — it's designed to be used with
		// Stretch/flex so it claims whatever the parent gives it. If a
		// caller places it in a Start-aligned row with no flex wrap, it
		// collapses to zero; wrap it in `flex(1, split(...))` or give
		// its parent an explicit size.
		return {0, 0}

	case View_Link:
		w, h := measure_text(r, vv.label, vv.font_size)
		return {w, h}

	case View_Toast:
		// Viewport-pinned: contributes nothing to the parent layout.
		return {0, 0}

	case View_Deferred:
		// Deferred nodes aren't measured against their content — they
		// rely on the parent's flex / stretch to hand them a size at
		// render time. The `min` is what they contribute to the parent
		// intrinsic so a Start-aligned column with no flex still
		// reserves at least that much room.
		return vv.min

	case View_Canvas:
		// Size is declared by the app. Zero on an axis means "fill the
		// assigned extent on that axis" — the layout walker hands the
		// final rect in through render_view. The parent's intrinsic
		// measurement has nothing to pull from the user's draw proc, so
		// we fall back to `min` when the declared size is zero.
		w := vv.size.x == 0 ? vv.min.x : vv.size.x
		h := vv.size.y == 0 ? vv.min.y : vv.size.y
		return {w, h}
	}
	return {0, 0}
}

// draw_squiggle paints a thin wavy underline from (x, y) spanning `w` px,
// the spell-check convention, built from the existing stroke-ribbon
// primitive. `y` is the vertical centre of the wave.
@(private)
draw_squiggle :: proc(r: ^Renderer, x, y, w: f32, color: Color) {
	if w <= 1 { return }
	period: f32 = 4   // px per zig
	amp:    f32 = 1.5 // swing above / below centre
	pts: [dynamic]Stroke_Sample
	pts.allocator = context.temp_allocator
	px := x
	up := true
	for px < x + w {
		append(&pts, Stroke_Sample{pos = {px, y + (up ? -amp : amp)}, pressure = 1})
		up = !up
		px += period
	}
	append(&pts, Stroke_Sample{pos = {x + w, y + (up ? -amp : amp)}, pressure = 1})
	draw_stroke(r, pts[:], 1.2, color)
}

// draw_input_marks paints every Text_Mark intersecting the byte range
// [seg_start, seg_end) of one visual line, reusing the per-line geometry
// the selection highlight uses. `top` is the line's top y; glyphs sit at
// `top + ascent`. Marks carry pre-resolved colours (builder fills {}).
@(private)
draw_input_marks :: proc(
	r: ^Renderer, marks: []Text_Mark, text: string,
	seg_start, seg_end: int, ix, top, lh, ascent, fs: f32, font: Font,
) {
	for m in marks {
		if m.end <= m.start { continue }
		lo := max(m.start, seg_start)
		hi := min(m.end,   seg_end)
		if hi <= lo { continue }
		lo = clamp(lo, 0, len(text))
		hi = clamp(hi, 0, len(text))
		if hi <= lo { continue }
		x_lo: f32 = 0
		if lo > seg_start { x_lo, _ = measure_text(r, text[seg_start:lo], fs, font) }
		x_hi, _ := measure_text(r, text[seg_start:hi], fs, font)
		switch m.style {
		case .Highlight:
			draw_rect(r, {ix + x_lo, top, x_hi - x_lo, lh}, m.color, 0)
		case .Underline:
			draw_rect(r, {ix + x_lo, top + ascent + 1.5, x_hi - x_lo, 1.5}, m.color, 0)
		case .Squiggle:
			draw_squiggle(r, ix + x_lo, top + ascent + 2.5, x_hi - x_lo, m.color)
		}
	}
}

// draw_input_text draws buf[lo:hi) at baseline (x, y), tinting byte ranges
// per `styles` (absolute offsets into buf, rune-aligned by the builder).
// Bytes no style covers use `base`. Colour leaves advances unchanged, so each
// run begins at the measured width of the text before it; overlapping styles
// resolve first-match-wins. Cost is O(runs × styles) per call — fine for a
// field-sized style list; a whole-file highlighter would pre-slice styles to
// the visible window before this (a later-stage concern).
draw_input_text :: proc(
	r: ^Renderer, buf: string, lo, hi: int,
	x, baseline: f32, base: Color, styles: []Text_Style, fs: f32, font: Font,
) {
	pen := x
	p   := lo
	for p < hi {
		// Colour + face + size at p from the first covering style ({} colour
		// and Regular/no-italic/no-font/no-size handled by the builder). All
		// runs draw at the shared line `baseline`, so mixed sizes align.
		col := base
		fnt := font
		sz  := fs
		for s in styles {
			if s.start <= p && p < s.end {
				col = s.color
				fnt = text_style_font(r, font, s)
				if s.size > 0 { sz = s.size }
				break
			}
		}
		// Cut the run at the next style edge after p (else the line end).
		nb := hi
		for s in styles {
			if s.start > p && s.start < nb { nb = s.start }
			if s.end   > p && s.end   < nb { nb = s.end   }
		}
		seg := buf[p:nb]
		draw_text(r, seg, pen, baseline, col, sz, fnt)
		w, _ := measure_text(r, seg, sz, fnt)
		pen += w
		p = nb
	}
}

// elide_to_width truncates `str` to fit `max_w` on one line and appends
// an ellipsis. Returns `str` unchanged when it already fits. Uses the
// cumulative per-byte advance array (one shaping pass, O(n)) so it's the
// same machinery the wrap paths ride on. The cut is snapped to a rune
// boundary so multi-byte glyphs are never split.
@(private="file")
elide_to_width :: proc(r: ^Renderer, str: string, max_w: f32, size: f32, font: Font) -> string {
	if max_w <= 0 || len(str) == 0 { return str }
	adv := text_line_advances(r, str, size, font)
	if len(adv) == 0 || adv[len(adv)-1] <= max_w { return str }
	ELL :: "…"
	ew, _ := measure_text(r, ELL, size, font)
	if ew >= max_w { return ELL }
	budget := max_w - ew
	// adv is cumulative + monotonic, so scan to the last byte that fits.
	best := 0
	for k := 0; k < len(adv); k += 1 {
		if adv[k] <= budget { best = k } else { break }
	}
	// Snap down to a rune start (skip UTF-8 continuation bytes).
	for best > 0 && best < len(str) && (str[best] & 0xC0) == 0x80 { best -= 1 }
	return strings.concatenate({str[:best], ELL}, context.temp_allocator)
}

// render_view walks `v` and emits draw calls. `origin` is the top-left
// corner in window pixels; `size` is the assigned size handed down by the
// parent (equals the view's intrinsic size for leaf nodes inside a
// Main_Align.Start stack without flex siblings — but differs for flex
// children and Stretch cross alignment).
render_view :: proc(r: ^Renderer, v: View, origin: [2]f32, size: [2]f32) {
	switch vv in v {
	case View_Rect:
		// A zero on either axis means "fill the assigned size on that
		// axis" — lets `rect({0, 48}, ...)` make a horizontal bar that
		// stretches to its parent's width, or a cross-axis Stretch in a
		// column give a rect its full width.
		w := vv.size.x == 0 ? size.x : vv.size.x
		h := vv.size.y == 0 ? size.y : vv.size.y
		// Per-corner radius when `corners` is set (any entry non-zero);
		// otherwise the single `radius` rounds all four equally.
		if vv.corners[0] > 0 || vv.corners[1] > 0 || vv.corners[2] > 0 || vv.corners[3] > 0 {
			draw_round_rect(r, {origin.x, origin.y, w, h}, vv.color, vv.corners)
		} else {
			draw_rect(r, {origin.x, origin.y, w, h}, vv.color, vv.radius)
		}

	case View_Gradient_Rect:
		w := vv.size.x == 0 ? size.x : vv.size.x
		h := vv.size.y == 0 ? size.y : vv.size.y
		draw_gradient_rect(r, {origin.x, origin.y, w, h},
			vv.c_tl, vv.c_tr, vv.c_br, vv.c_bl, vv.radius)

	case View_Text:
		// draw_text takes a baseline y — offset by ascent so the view's
		// top edge aligns with `origin.y`, matching what view_size reports.
		ascent := text_ascent(r, vv.size, vv.font)
		if r.widgets != nil && vv.selectable && vv.id != 0 {
			widget_record_rect(r, vv.id,
				Rect{origin.x, origin.y, size.x, size.y})
		}
		has_sel := vv.selectable && vv.sel_start != vv.sel_end
		sel_lo := vv.sel_start if vv.sel_start <= vv.sel_end else vv.sel_end
		sel_hi := vv.sel_end   if vv.sel_end   >= vv.sel_start else vv.sel_start

		// Helper closure equivalent: draws selection rect for one rendered
		// line if the line's byte range overlaps [sel_lo, sel_hi).
		// Inlined per branch below because Odin closures aren't a thing.

		if vv.max_width > 0 && vv.overflow == .Visible {
			lines := wrap_text(r, vv.str, vv.max_width, vv.size, vv.font)
			_, lh := measure_text(r, "", vv.size, vv.font)
			y := origin.y
			for line in lines {
				if has_sel {
					line_off := text_line_byte_offset(vv.str, line)
					if line_off >= 0 {
						line_end := line_off + len(line)
						if sel_lo < line_end && sel_hi > line_off {
							lo_in := max(sel_lo, line_off) - line_off
							hi_in := min(sel_hi, line_end) - line_off
							x0: f32 = 0
							if lo_in > 0 { x0, _ = measure_text(r, line[:lo_in], vv.size, vv.font) }
							x1, _ := measure_text(r, line[:hi_in], vv.size, vv.font)
							draw_rect(r, Rect{origin.x + x0, y, x1 - x0, lh}, vv.color_selection, 0)
						}
					}
				}
				draw_text(r, line, origin.x, y + ascent, vv.color, vv.size, vv.font)
				y += lh
			}
		} else if strings.contains_any(vv.str, "\n\r") {
			lines := split_lines(vv.str)
			_, lh := measure_text(r, "", vv.size, vv.font)
			y := origin.y
			for line in lines {
				if has_sel {
					line_off := text_line_byte_offset(vv.str, line)
					if line_off >= 0 {
						line_end := line_off + len(line)
						if sel_lo < line_end && sel_hi > line_off {
							lo_in := max(sel_lo, line_off) - line_off
							hi_in := min(sel_hi, line_end) - line_off
							x0: f32 = 0
							if lo_in > 0 { x0, _ = measure_text(r, line[:lo_in], vv.size, vv.font) }
							x1, _ := measure_text(r, line[:hi_in], vv.size, vv.font)
							draw_rect(r, Rect{origin.x + x0, y, x1 - x0, lh}, vv.color_selection, 0)
						}
					}
				}
				draw_text(r, expand_tabs(line), origin.x, y + ascent, vv.color, vv.size, vv.font)
				y += lh
			}
		} else {
			// Overflow (single-line, no-wrap). Only bites when layout
			// assigned this node less width than its content needs; a
			// .Start/.End/.Center parent hands over the full intrinsic
			// width, so all three modes look identical there.
			disp := expand_tabs(vv.str)
			if vv.overflow == .Ellipsis && size.x > 0 {
				disp = elide_to_width(r, disp, size.x, vv.size, vv.font)
			}
			// Horizontal align within the assigned width. No-op unless the
			// node was stretched wider than its content (e.g. a .Stretch
			// cell); a content-sized slot leaves dx = 0.
			dx: f32 = 0
			if vv.align != .Start && size.x > 0 {
				dw, _ := measure_text(r, disp, vv.size, vv.font)
				if size.x > dw {
					#partial switch vv.align {
					case .Center: dx = (size.x - dw) / 2
					case .End:    dx = size.x - dw
					}
				}
			}
			if has_sel {
				_, lh := measure_text(r, "", vv.size, vv.font)
				x0: f32 = 0
				if sel_lo > 0 { x0, _ = measure_text(r, vv.str[:sel_lo], vv.size, vv.font) }
				x1, _ := measure_text(r, vv.str[:sel_hi], vv.size, vv.font)
				draw_rect(r, Rect{origin.x + dx + x0, origin.y, x1 - x0, lh}, vv.color_selection, 0)
			}
			clip := vv.overflow == .Clip && size.x > 0
			if clip { push_clip(r, {origin.x, origin.y, size.x, size.y}) }
			draw_text(r, disp, origin.x + dx, origin.y + ascent, vv.color, vv.size, vv.font)
			if clip { pop_clip(r) }
		}

	case View_Rich_Text:
		// Walk the pre-computed Rich_Lines. Each segment draws as one
		// `draw_text` call on the substring of its span. The line's
		// `ascent` is the max ascent across its segments so mixed-size
		// runs share a glyph baseline. Spans with `bg.a > 0` get a
		// rounded chip painted behind the glyphs (inline-code look);
		// `underline = true` adds a 1-px rule beneath; spans with a
		// non-empty `link` get their screen-space rect stamped to
		// Widget_State.link_rects for next frame's hover/click hit-
		// test (consumed by rich_text_links).
		base_size := vv.size if vv.size > 0 else 14
		BG_PAD_X     :: f32(3)
		BG_PAD_Y     :: f32(1)
		BG_RADIUS    :: f32(3)
		UNDERLINE_OFF :: f32(2) // px below baseline
		// Per-frame link-rect collection. Built up across the segment
		// walk; stamped to widget state at the end of the render so
		// next frame's builder can hover/click against it.
		link_rects: [dynamic]Link_Rect
		link_rects.allocator = context.temp_allocator
		// Selection state — only meaningful when selectable=true.
		has_sel := vv.selectable && vv.sel_start != vv.sel_end
		sel_lo  := vv.sel_start if vv.sel_start <= vv.sel_end else vv.sel_end
		sel_hi  := vv.sel_end   if vv.sel_end   >= vv.sel_start else vv.sel_start
		if r.widgets != nil && vv.selectable && vv.id != 0 {
			widget_record_rect(r, vv.id,
				Rect{origin.x, origin.y, size.x, size.y})
		}
		y := origin.y
		for ln in vv.lines {
			baseline := y + ln.ascent
			for seg in ln.segments {
				sp := vv.spans[seg.span_idx]
				fnt := rich_span_font(r, vv.font, sp)
				sz  := rich_span_size(base_size, sp)
				col := rich_span_color(vv.base, sp)
				x   := origin.x + seg.x_offset
				if sp.bg.a > 0 {
					chip := Rect{x - BG_PAD_X, y - BG_PAD_Y, seg.width + 2*BG_PAD_X, ln.height + 2*BG_PAD_Y}
					draw_rect(r, chip, sp.bg, BG_RADIUS)
				}
				// Selection highlight — drawn before the glyphs so they
				// sit on top. Per-segment because each segment has its
				// own font/size and contributes a separate rect (selection
				// may cross multiple segments / spans on the same line).
				if has_sel {
					abs_start := rich_seg_absolute_start(vv.spans, seg)
					seg_len   := seg.byte_end - seg.byte_start
					abs_end   := abs_start + seg_len
					if sel_lo < abs_end && sel_hi > abs_start {
						lo_in_seg := max(sel_lo, abs_start) - abs_start
						hi_in_seg := min(sel_hi, abs_end)   - abs_start
						x_lo: f32 = 0
						if lo_in_seg > 0 {
							x_lo, _ = measure_text(r, sp.str[seg.byte_start:seg.byte_start + lo_in_seg], sz, fnt)
						}
						x_hi, _ := measure_text(r, sp.str[seg.byte_start:seg.byte_start + hi_in_seg], sz, fnt)
						draw_rect(r,
							Rect{x + x_lo, y, x_hi - x_lo, ln.height},
							vv.color_selection, 0)
					}
				}
				if seg.byte_end > seg.byte_start && seg.byte_end <= len(sp.str) {
					sub := sp.str[seg.byte_start:seg.byte_end]
					draw_text(r, sub, x, baseline, col, sz, fnt)
				}
				if sp.underline {
					draw_rect(r,
						Rect{x, baseline + UNDERLINE_OFF, seg.width, 1},
						col, 0)
				}
				if sp.strike {
					draw_rect(r,
						Rect{x, baseline - ln.ascent * 0.38, seg.width, 1},
						col, 0)
				}
				if len(sp.link) > 0 {
					append(&link_rects, Link_Rect{
						rect = Rect{x, y, seg.width, ln.height},
						link = sp.link,
					})
				}
			}
			y += ln.height
		}
		if r.widgets != nil && vv.id != 0 {
			link_rects_stamp(r.widgets, vv.id, link_rects[:])
		}

	case View_Stack:
		stack_render(r, vv, origin, size)

	case View_Wrap_Row:
		wrap_row_render(r, vv, origin, size)

	case View_Clip:
		push_clip(r, {origin.x, origin.y, vv.size.x, vv.size.y})
		render_view(r, vv.child^, origin - vv.offset, vv.size + vv.offset)
		pop_clip(r)

	case View_Spacer:
		// Contributes to layout via view_size; nothing to draw.

	case View_Flex:
		// Outside a Stack a flex wrapper just forwards its assigned size.
		// Inside a Stack the parent has already accounted for the weight
		// and put the distributed size into `size`.
		render_view(r, vv.child^, origin, size)

	case View_Opacity:
		// Fade the subtree by multiplying the global alpha for the duration
		// of the child render, then restore. Multiplies with any enclosing
		// opacity/overlay alpha, matching render_overlays' save/restore.
		saved := r.alpha_multiplier
		r.alpha_multiplier = saved * clamp(vv.factor, 0, 1)
		render_view(r, vv.child^, origin, size)
		r.alpha_multiplier = saved

	case View_Button:
		// Record the rendered rect so next frame's builder can hit-test
		// against it. nil when the renderer is driven outside the App
		// loop (e.g. the imperative 02_shapes example).
		if r.widgets != nil {
			widget_record_rect(r, vv.id,
				Rect{origin.x, origin.y, size.x, size.y})
		}

		bg := vv.color
		if vv.pressed        { bg = color_tint(bg, 0.15) }
		else if vv.hover     { bg = color_tint(bg, 0.08) }

		draw_rect(r, {origin.x, origin.y, size.x, size.y}, bg, vv.radius)

		if vv.focused {
			draw_focus_ring(r,
				{origin.x, origin.y, size.x, size.y},
				vv.radius, vv.color_focus, bg)
		}

		// Ellipsis mode: shrink the label to the available text column
		// (button width minus horizontal padding) and append `…`. Lets a
		// flex-constrained button — a chat-list row title, say — degrade
		// gracefully instead of hard-clipping mid-glyph. `.Visible`/`.Clip`
		// keep the full label; the push_clip below contains any overspill.
		// The picture, if any, sits before the label; both align as one block.
		lead: f32 = 0
		if vv.image != "" { lead = vv.image_size + vv.image_gap }

		label := vv.label
		if vv.overflow == .Ellipsis {
			avail := size.x - 2 * vv.padding.x - lead
			if avail > 0 { label = elide_to_width(r, label, avail, vv.font_size, 0) }
		}

		tw, lh := measure_text(r, label, vv.font_size)
		tx: f32
		switch vv.text_align {
		case .Start:    tx = origin.x + vv.padding.x
		case .End:      tx = origin.x + size.x - tw - lead - vv.padding.x
		case .Center, .Stretch: tx = origin.x + (size.x - tw - lead) / 2
		}
		if vv.image != "" {
			img := View_Image{path = vv.image, size = {vv.image_size, vv.image_size},
				fit = .Contain, tint = vv.image_tint}
			render_view(r, img, {tx, origin.y + (size.y - vv.image_size) / 2}, img.size)
			tx += lead
		}
		ty := origin.y + (size.y - lh) / 2
		ascent := text_ascent(r, vv.font_size, 0)

		// Clip the label to the button rect so a label wider than the
		// button can't spill into neighbouring widgets. Tight buttons
		// (icon column in a list row, constrained flex cell) rely on
		// this — without it, over-long text visually punches through
		// the next button's background.
		push_clip(r, {origin.x, origin.y, size.x, size.y})
		draw_text(r, label, tx, ty + ascent, vv.fg, vv.font_size, 0)
		pop_clip(r)

	case View_Text_Input:
		if r.widgets != nil {
			widget_record_rect(r, vv.id,
				Rect{origin.x, origin.y, size.x, size.y})
		}

		// Body: filled rect. Every input renders a 1-px hairline border so
		// it stays visually distinct from the page background even under
		// low-contrast palettes (light theme's surface ≈ bg). Focused and
		// invalid states replace that hairline with the accent colour.
		draw_rect(r, {origin.x, origin.y, size.x, size.y}, vv.color_bg, vv.radius)
		{
			border_c := vv.color_border_idle
			if border_c[3] == 0 { border_c = vv.color_border }
			if vv.focused || vv.invalid { border_c = vv.color_border }
			b: f32 = 1
			// top + bottom + left + right as four thin rects — cheaper
			// than a real stroke and perfectly sharp on any DPI.
			draw_rect(r, {origin.x,               origin.y,               size.x, b}, border_c, 0)
			draw_rect(r, {origin.x,               origin.y + size.y - b,  size.x, b}, border_c, 0)
			draw_rect(r, {origin.x,               origin.y + b,           b,      size.y - 2*b}, border_c, 0)
			draw_rect(r, {origin.x + size.x - b,  origin.y + b,           b,      size.y - 2*b}, border_c, 0)
		}

		// Content region (everything inside the padding).
		ix := origin.x + vv.padding.x
		iy := origin.y + vv.padding.y
		iw := size.x - 2 * vv.padding.x
		ih := size.y - 2 * vv.padding.y
		if iw <= 0 || ih <= 0 { return }

		// Search-mode clear affordance: reserve a column in the right
		// padding for the `×` glyph and shrink `iw` so the caret/
		// selection/text don't run under it. Drawn *after* the main text
		// pass so it sits visually on top of the field surface.
		clear_w: f32 = 0
		if vv.show_clear {
			clear_w = vv.font_size + vv.padding.x * 0.5
			iw = max(0, iw - clear_w)
		}

		// Dropdown chevron (combobox trigger): reserve a matching column
		// on the right so the caret doesn't overlap the value text. Sits
		// outboard of the clear `×` when both are present (they aren't in
		// practice — combobox sets only this one).
		chevron_w: f32 = 0
		if vv.chevron {
			chevron_w = vv.font_size + vv.padding.x * 0.5
			iw = max(0, iw - chevron_w)
		}

		// Clip the text so an overfull string can't render past the
		// rounded edges. The current field doesn't scroll horizontally
		// yet — the caret just parks at the right margin if you type
		// past it; a future revision will maintain a scroll offset.
		// Explicit pop rather than `defer` so the multiline branch can
		// drop out of the clip before painting the scrollbar, which
		// sits in the right-padding column past `iw`.
		push_clip(r, {ix, iy, iw, ih})

		display      := vv.text
		display_col  := vv.color_fg
		if len(display) == 0 && !vv.focused && len(vv.placeholder) > 0 {
			display     = vv.placeholder
			display_col = vv.color_placeholder
		}

		_, lh := measure_text(r, display, vv.font_size, vv.font)
		ascent := text_ascent(r, vv.font_size, vv.font)

		if !vv.multiline {
			// Single-line: vertically center. measure_text returns the
			// font's line height, which we use as the glyph box for
			// centering.
			ty := iy + (ih - lh) / 2

			// Selection highlight goes underneath the glyphs so the text
			// stays legible inside the selection color. Skip when the
			// placeholder is showing — there's nothing selectable there.
			if vv.focused && vv.selection_anchor != vv.cursor_pos && len(vv.text) > 0 {
				lo := vv.selection_anchor
				hi := vv.cursor_pos
				if lo > hi { lo, hi = hi, lo }
				lo = clamp(lo, 0, len(vv.text))
				hi = clamp(hi, 0, len(vv.text))
				// styled_width is per-run font-aware; identical to measure_text
				// when the field has no styles. Returns 0 for an empty prefix.
				x_lo := styled_width(r, vv.text, 0, lo, vv.font_size, vv.font, vv.styles)
				x_hi := styled_width(r, vv.text, 0, hi, vv.font_size, vv.font, vv.styles)
				draw_rect(r,
					{ix + x_lo, ty, x_hi - x_lo, lh},
					vv.color_selection, 0)
			}

			// Marks sit under / behind the glyphs (decorations don't gate
			// on focus the way the selection does).
			if len(vv.marks) > 0 {
				draw_input_marks(r, vv.marks, vv.text, 0, len(vv.text),
					ix, ty, lh, ascent, vv.font_size, vv.font)
			}

			if len(display) > 0 {
				// Styled runs only apply to the real buffer; when it's empty
				// `display` is the placeholder, which stays a single colour.
				if len(vv.styles) > 0 && len(vv.text) > 0 {
					draw_input_text(r, vv.text, 0, len(vv.text), ix, ty + ascent,
						display_col, vv.styles, vv.font_size, vv.font)
				} else {
					draw_text(r, display, ix, ty + ascent, display_col, vv.font_size, vv.font)
				}
			}

			// Caret: measure the prefix up to cursor_pos to locate its x.
			// Drawn even on an empty buffer so focus is visible before the
			// user types.
			if vv.focused {
				cw: f32 = 0
				if vv.cursor_pos > 0 && vv.cursor_pos <= len(vv.text) {
					cw = styled_width(r, vv.text, 0, vv.cursor_pos, vv.font_size, vv.font, vv.styles)
				}
				caret_w: f32 = 1.5
				draw_rect(r,
					{ix + cw, ty, caret_w, lh},
					vv.color_caret, 0)
			}

			pop_clip(r)

			// Search-mode `×`. Drawn outside the text clip so the glyph
			// paints at full opacity even when a long query would have
			// scissored it. Hover tint mirrors the fg/fg_muted split from
			// View_Link's focused-state convention — subtle on rest,
			// confident on point.
			if vv.show_clear {
				glyph_col := vv.color_placeholder
				if vv.clear_hovered { glyph_col = vv.color_fg }
				gw, glh := measure_text(r, "×", vv.font_size, vv.font)
				gx := ix + iw + (clear_w - gw) / 2
				gy := iy + (ih - glh) / 2
				ascent := text_ascent(r, vv.font_size, vv.font)
				draw_text(r, "×", gx, gy + ascent, glyph_col, vv.font_size, vv.font)
			}

			// Dropdown chevron: the same hand-drawn 8×4 triangle `View_Select`
			// paints — pure `draw_rect`, no glyph, so it can never tofu.
			if vv.chevron {
				caret_w: f32 = 8
				caret_h: f32 = 4
				caret_x := origin.x + size.x - vv.padding.x - caret_w
				caret_y := origin.y + (size.y - caret_h) / 2
				for i: f32 = 0; i < caret_h; i += 1 {
					row_w := caret_w - 2 * i
					if row_w < 1 { break }
					draw_rect(r, {caret_x + i, caret_y + i, row_w, 1}, vv.color_placeholder, 0)
				}
			}
		} else {
			// Multiline: top-aligned, one glyph run per visual line (the
			// builder hands us a Visual_Line table that collapses to one
			// entry per \n-separated chunk when wrap is off, or more when
			// soft-wrap splits a long run). Scrolled by vv.scroll_y.
			// Selection highlight rebuilt per visual line so wrapping
			// selections paint correctly across break boundaries. The
			// push_clip above scissors lines above and below the visible
			// window — cheaper than binary-searching the table.
			sel_lo, sel_hi: int
			has_sel := vv.focused && vv.selection_anchor != vv.cursor_pos && len(vv.text) > 0
			if has_sel {
				sel_lo = vv.selection_anchor
				sel_hi = vv.cursor_pos
				if sel_lo > sel_hi { sel_lo, sel_hi = sel_hi, sel_lo }
				sel_lo = clamp(sel_lo, 0, len(vv.text))
				sel_hi = clamp(sel_hi, 0, len(vv.text))
			}

			base_y := iy - vv.scroll_y
			// stride = glyph box + caller leading. Matches the stride the
			// builder used for content_h / scroll, so lines land where the
			// scrollbar and click hit-test expect. Box heights stay `lh`.
			stride := lh + vv.line_spacing

			if len(vv.text) == 0 {
				// Empty buffer: show placeholder (if any) and draw the
				// caret at the origin so focus is still visible.
				if len(display) > 0 && display_col.a != 0 {
					draw_text(r, display, ix, iy + ascent, display_col, vv.font_size, vv.font)
				}
				if vv.focused {
					draw_rect(r, {ix, iy, 1.5, lh}, vv.color_caret, 0)
				}
			} else {
				for vl, vli in vv.visual_lines {
					// Variable-height path (a sized style) reads per-line tops/
					// ascents; otherwise every line is one uniform `stride`.
					line_y:   f32
					box_h    := lh
					line_asc := ascent
					if vv.line_tops != nil {
						line_y   = base_y + vv.line_tops[vli]
						box_h    = vv.line_tops[vli + 1] - vv.line_tops[vli] - vv.line_spacing
						line_asc = vv.line_ascents[vli]
					} else {
						line_y = base_y + f32(vli) * stride
					}
					i := vl.start
					j := vl.end

					// Selection highlight on this visual line, clipped to
					// [vl.start, vl.end]. Hard-\n line ends also paint a
					// small trailing strip so a selection that crosses
					// the newline reads visually as "through the break".
					// Soft-wrap breaks don't need the strip — the visual
					// flow to the next line already signals continuity.
					line_ends_hard := j < len(vv.text) && vv.text[j] == '\n'
					if has_sel && sel_hi > i && sel_lo <= j {
						lo := max(sel_lo, i)
						hi := min(sel_hi, j)
						x_lo := styled_width(r, vv.text, i, lo, vv.font_size, vv.font, vv.styles)
						x_hi := styled_width(r, vv.text, i, hi, vv.font_size, vv.font, vv.styles)
						if line_ends_hard && sel_hi > j {
							x_hi += vv.font_size * 0.4
						}
						if x_hi > x_lo {
							draw_rect(r,
								{ix + x_lo, line_y, x_hi - x_lo, box_h},
								vv.color_selection, 0)
						}
					}

					// Marks on this visual line, clipped to [i, j].
					if len(vv.marks) > 0 {
						draw_input_marks(r, vv.marks, vv.text, i, j,
							ix, line_y, box_h, line_asc, vv.font_size, vv.font)
					}

					// Glyphs for this visual line. The slice excludes any
					// space consumed by a wrap break, so `text[vl.start:vl.end]`
					// is exactly what should render.
					if j > i {
						if len(vv.styles) > 0 {
							draw_input_text(r, vv.text, i, j, ix, line_y + line_asc,
								display_col, vv.styles, vv.font_size, vv.font)
						} else {
							draw_text(r, vv.text[i:j], ix, line_y + line_asc,
								display_col, vv.font_size, vv.font)
						}
					}

					// Caret on this visual line.
					if vv.focused && vv.cursor_pos >= i && vv.cursor_pos <= j {
						// When the caret sits exactly on a break shared
						// with the next visual line, prefer drawing it at
						// the start of the next line (skip here) so the
						// user doesn't see a ghost caret at the right edge
						// of the prior line.
						draw_here := true
						if vv.cursor_pos == j && vli + 1 < len(vv.visual_lines) {
							next_start := vv.visual_lines[vli + 1].start
							if next_start == j && !line_ends_hard {
								draw_here = false
							}
						}
						if draw_here {
							cw := styled_width(r, vv.text, i, vv.cursor_pos,
								vv.font_size, vv.font, vv.styles)
							draw_rect(r, {ix + cw, line_y, 1.5, box_h}, vv.color_caret, 0)
						}
					}
				}
			}

			pop_clip(r)

			// Scrollbar thumb on the right, drawn outside the content
			// clip so it sits in the right-padding column (past iw).
			// Only shown when content exceeds viewport; matches the
			// View_Scroll aesthetic so the two readers look native
			// together.
			if vv.content_h > ih {
				bar_w: f32 = 4
				bar_x := origin.x + size.x - bar_w - 3
				bar_y := iy + 1
				bar_h := ih - 2
				max_off := vv.content_h - ih
				ratio  := ih / vv.content_h
				thumb_h := bar_h * ratio
				if thumb_h < 16       { thumb_h = 16 }
				if thumb_h > bar_h    { thumb_h = bar_h }
				thumb_t := vv.scroll_y / max_off
				thumb_y := bar_y + (bar_h - thumb_h) * thumb_t

				// Same tint ramp as View_Scroll so the two readers feel
				// native together — active drag strongest, idle hover
				// lighter, resting unchanged.
				thumb_col := vv.color_thumb
				if vv.sb_dragging   { thumb_col = color_tint(thumb_col, 0.25) }
				else if vv.sb_hover { thumb_col = color_tint(thumb_col, 0.12) }

				draw_rect(r, {bar_x, thumb_y, bar_w, thumb_h},
					thumb_col, bar_w / 2)
			}
		}

	case View_Checkbox:
		if r.widgets != nil {
			widget_record_rect(r, vv.id,
				Rect{origin.x, origin.y, size.x, size.y})
		}

		// Vertically center the box within the widget row so a taller
		// label text still lines up with the box's mid.
		box_y := origin.y + (size.y - vv.box_size) / 2
		box_r := Rect{origin.x, box_y, vv.box_size, vv.box_size}
		radius := vv.box_size * 0.25

		bg := vv.color_box
		if vv.checked { bg = vv.color_fill }
		if vv.pressed {
			bg = color_tint(bg, 0.12)
		} else if vv.hover {
			bg = color_tint(bg, 0.06)
		}
		draw_rect(r, {box_r.x, box_r.y, box_r.w, box_r.h}, bg, radius)
		if vv.focused {
			draw_focus_ring(r,
				{box_r.x, box_r.y, box_r.w, box_r.h},
				radius, vv.color_focus, bg)
		}
		if !vv.checked {
			// Unfilled outline: draw a slightly inset bg-colored rect to
			// give the border a 1-px ring without a dedicated stroke path.
			b: f32 = 1
			draw_rect(r, {box_r.x, box_r.y, box_r.w, b},                 vv.color_border, 0)
			draw_rect(r, {box_r.x, box_r.y + box_r.h - b, box_r.w, b},   vv.color_border, 0)
			draw_rect(r, {box_r.x, box_r.y + b, b, box_r.h - 2*b},       vv.color_border, 0)
			draw_rect(r, {box_r.x + box_r.w - b, box_r.y + b, b, box_r.h - 2*b}, vv.color_border, 0)
		} else {
			// ✓ drawn as a glyph so it picks up the text pipeline's AA
			// and scales with the font system, no bespoke stroke code.
			mark := "✓"
			tw, lh := measure_text(r, mark, vv.font_size)
			tx := box_r.x + (box_r.w - tw) / 2
			ty := box_r.y + (box_r.h - lh) / 2
			ascent := text_ascent(r, vv.font_size, 0)
			draw_text(r, mark, tx, ty + ascent, vv.color_check, vv.font_size, 0)
		}

		if len(vv.label) > 0 {
			_, lh := measure_text(r, vv.label, vv.font_size)
			ty := origin.y + (size.y - lh) / 2
			ascent := text_ascent(r, vv.font_size, 0)
			draw_text(r, vv.label,
				box_r.x + vv.box_size + vv.gap,
				ty + ascent,
				vv.color_fg, vv.font_size, 0)
		}

	case View_Radio:
		if r.widgets != nil {
			widget_record_rect(r, vv.id,
				Rect{origin.x, origin.y, size.x, size.y})
		}

		box_y := origin.y + (size.y - vv.box_size) / 2
		box_r := Rect{origin.x, box_y, vv.box_size, vv.box_size}
		// Fully-rounded corner makes the SDF quad render as a disc —
		// no dedicated circle primitive needed.
		radius := vv.box_size * 0.5

		bg := vv.color_bg
		if vv.pressed {
			bg = color_tint(bg, 0.12)
		} else if vv.hover {
			bg = color_tint(bg, 0.06)
		}
		draw_rect(r, {box_r.x, box_r.y, box_r.w, box_r.h}, bg, radius)
		if vv.focused {
			draw_focus_ring(r,
				{box_r.x, box_r.y, box_r.w, box_r.h},
				radius, vv.color_focus, bg)
		}
		// No explicit outline ring — earlier versions stacked a
		// border-coloured disc under an inset bg disc, but the two
		// SDF edges don't blend cleanly and the disc reads as jagged.
		// The filled bg (theme `surface` against the panel's darker
		// bg) is enough contrast to see the control; focus + dot
		// carry the state cues.
		if vv.selected {
			// Inner filled dot. 50% of the outer diameter reads as
			// "selected" without touching the outline.
			dot_size := vv.box_size * 0.5
			dx := box_r.x + (box_r.w - dot_size) / 2
			dy := box_r.y + (box_r.h - dot_size) / 2
			draw_rect(r, {dx, dy, dot_size, dot_size},
				vv.color_dot, dot_size * 0.5)
		}

		if len(vv.label) > 0 {
			_, lh := measure_text(r, vv.label, vv.font_size)
			ty := origin.y + (size.y - lh) / 2
			ascent := text_ascent(r, vv.font_size, 0)
			draw_text(r, vv.label,
				box_r.x + vv.box_size + vv.gap,
				ty + ascent,
				vv.color_fg, vv.font_size, 0)
		}

	case View_Toggle:
		if r.widgets != nil {
			widget_record_rect(r, vv.id,
				Rect{origin.x, origin.y, size.x, size.y})
		}

		// Vertically center the track in the widget row — label can
		// be taller at larger font sizes, and the control should sit
		// aligned with the text baseline area either way.
		track_y := origin.y + (size.y - vv.track_h) / 2
		track_x := origin.x
		radius  := vv.track_h * 0.5

		bg := vv.color_off
		if vv.on { bg = vv.color_on }
		if vv.pressed {
			bg = color_tint(bg, 0.12)
		} else if vv.hover {
			bg = color_tint(bg, 0.06)
		}
		draw_rect(r, {track_x, track_y, vv.track_w, vv.track_h}, bg, radius)
		if vv.focused {
			draw_focus_ring(r,
				{track_x, track_y, vv.track_w, vv.track_h},
				radius, vv.color_focus, bg)
		}

		// Knob — square with full-corner radius, so it renders as a
		// circle via the SDF pipeline. Positioned flush-left when off
		// and flush-right when on; `knob_pad` keeps it from kissing
		// the track edge on either side.
		knob_d := vv.track_h - 2 * vv.knob_pad
		if knob_d < 1 { knob_d = 1 }
		knob_x: f32 = track_x + vv.knob_pad
		if vv.on {
			knob_x = track_x + vv.track_w - vv.knob_pad - knob_d
		}
		knob_y := track_y + vv.knob_pad
		draw_rect(r, {knob_x, knob_y, knob_d, knob_d},
			vv.color_knob, knob_d * 0.5)

		if len(vv.label) > 0 {
			_, lh := measure_text(r, vv.label, vv.font_size)
			ty := origin.y + (size.y - lh) / 2
			ascent := text_ascent(r, vv.font_size, 0)
			draw_text(r, vv.label,
				track_x + vv.track_w + vv.gap,
				ty + ascent,
				vv.color_fg, vv.font_size, 0)
		}

	case View_Slider:
		if r.widgets != nil {
			widget_record_rect(r, vv.id,
				Rect{origin.x, origin.y, size.x, size.y})
		}

		// Track runs centered vertically, with `thumb_r` left+right of
		// content so the thumb center can reach the visual ends.
		inset := vv.thumb_r
		track_y := origin.y + (size.y - vv.track_h) / 2
		track_x := origin.x + inset
		track_w := size.x - 2 * inset
		if track_w < 1 { track_w = 1 }

		// Background bed (full track).
		draw_rect(r, {track_x, track_y, track_w, vv.track_h},
			vv.color_track, vv.track_h / 2)

		// Filled portion up to the current value.
		span := vv.max_value - vv.min_value
		t: f32 = 0
		if span > 0 { t = (vv.value - vv.min_value) / span }
		if t < 0 { t = 0 }
		if t > 1 { t = 1 }
		draw_rect(r, {track_x, track_y, track_w * t, vv.track_h},
			vv.color_fill, vv.track_h / 2)

		// Thumb: filled disc (primary color outer, on_primary inner for
		// contrast). draw_rect with radius half the shorter edge gives a
		// perfect circle; the renderer clamps oversized radii.
		cx := track_x + track_w * t
		cy := track_y + vv.track_h / 2
		d  := vv.thumb_r * 2

		// Focus ring drawn *first* so the thumb paints over it, leaving
		// a clean accent halo around the disc. Outlining the whole
		// widget would be less legible — the track is mostly empty bed.
		if vv.focused {
			ring_r := vv.thumb_r + 3
			ring_d := ring_r * 2
			draw_rect(r, {cx - ring_r, cy - ring_r, ring_d, ring_d},
				vv.color_focus, ring_r)
		}

		// Outer ring (primary fill).
		draw_rect(r, {cx - vv.thumb_r, cy - vv.thumb_r, d, d},
			vv.color_fill, vv.thumb_r)
		// Inner dot.
		inner_r := vv.thumb_r - 2
		if inner_r < 1 { inner_r = 1 }
		draw_rect(r, {cx - inner_r, cy - inner_r, inner_r * 2, inner_r * 2},
			vv.color_thumb, inner_r)

	case View_Progress:
		w := size.x if vv.width == 0 else vv.width
		h := vv.height
		draw_rect(r, {origin.x, origin.y, w, h}, vv.color_bg, vv.radius)
		if vv.chip > 0 {
			// Indeterminate: clip a moving chip to the bar. chip_pos is
			// the left edge of the chip in [-chip, 1]; clamp to the
			// visible strip so the tail doesn't stick out past the
			// rounded end caps.
			lo := vv.chip_pos
			hi := vv.chip_pos + vv.chip
			if lo < 0 { lo = 0 }
			if hi > 1 { hi = 1 }
			if hi > lo {
				draw_rect(r,
					{origin.x + w * lo, origin.y, w * (hi - lo), h},
					vv.color_fill, vv.radius)
			}
		} else {
			t := vv.value
			if t < 0 { t = 0 }
			if t > 1 { t = 1 }
			draw_rect(r, {origin.x, origin.y, w * t, h}, vv.color_fill, vv.radius)
		}

	case View_Spinner:
		// Eight dots evenly spaced around a ring. The rotating `phase`
		// shifts which dot reads as the leading edge; alpha falls off
		// quadratically behind it so the user perceives motion rather
		// than a static ring.
		N :: 8
		dot_r  := vv.size * 0.12
		ring_r := vv.size * 0.5 - dot_r
		cx := origin.x + vv.size * 0.5
		cy := origin.y + vv.size * 0.5
		for i in 0..<N {
			ang := f32(i) / f32(N) * 2.0 * math.PI
			x := cx + ring_r * math.cos(ang)
			y := cy + ring_r * math.sin(ang)
			// Distance (in ring-turns) behind the leading dot. Wrap so
			// the leader is "newest" (t=0) and the dot just before it
			// is "oldest" (t≈1). Tint alpha quadratically.
			t := f32(i)/f32(N) - vv.phase
			t = t - math.floor(t)
			a := (1.0 - t) * (1.0 - t)
			c := vv.color
			c[3] *= a
			draw_rect(r, {x - dot_r, y - dot_r, dot_r*2, dot_r*2}, c, dot_r)
		}

	case View_Scroll:
		// Zero on either axis means "fill the assigned size" — the
		// parent stack's flex / Stretch rules decide the viewport
		// extent. Wrap in `flex(1, scroll(...))` inside a col to have
		// the list grow with the window.
		vp_w := vv.size.x if vv.size.x > 0 else size.x
		vp_h := vv.size.y if vv.size.y > 0 else size.y
		vp := Rect{origin.x, origin.y, vp_w, vp_h}
		if r.widgets != nil {
			widget_record_rect(r, vv.id, vp)
		}
		if vv.horizontal {
			render_scroll_xy(r, vv, origin, vp_w, vp_h)
			return
		}

		// Fit the viewport width (less the bar's gutter when it overflows) and
		// measure there, so wrapping content gets its wrapped height; a declared
		// width is honoured instead. Last frame's overflow picks the start width.
		G :: SCROLL_BAR_GUTTER
		child_w := vp_w
		fit     := true
		if d := view_declared_width(vv.content^); d > vp_w { child_w, fit = d, false }
		if fit && vp_w > G && r.widgets != nil && r.widgets.states[vv.id].content_h > vp_h {
			child_w = vp_w - G
		}
		child_h := view_height_for_width(r, vv.content^, child_w)
		if fit && vp_w > G {
			if child_w < vp_w && child_h <= vp_h {        // no longer overflows: drop the gutter
				child_w = vp_w
				child_h = view_height_for_width(r, vv.content^, child_w)
			} else if child_w == vp_w && child_h > vp_h { // now overflows: make room for the bar
				child_w = vp_w - G
				child_h = view_height_for_width(r, vv.content^, child_w)
			}
		}

		max_off := child_h - vp_h
		if max_off < 0 { max_off = 0 }
		off := vv.offset_y
		if off < 0        { off = 0 }
		if off > max_off  { off = max_off }
		// Snap the scroll offset to physical-pixel boundaries before
		// it becomes the render origin's negative-y. Without this
		// `off` carries the fractional component of `child_h` (a sum
		// of float per-row heights), and during streaming or any
		// continuously-growing content the rendered y of every glyph
		// shifts by sub-pixel amounts per frame — anti-aliased
		// glyphs rasterise to different pixels, producing the flicker
		// a chat app reported on chat rows near the viewport top while
		// the assistant streams. Rounding to physical px (rather than
		// logical) keeps the snap correct on HiDPI too.
		scale := r.scale if r.scale > 0 else 1
		off = math.floor(off * scale) / scale

		// Write the clamped offset and content height back to widget
		// state. `scroll_y` needs writing because a rapid wheel tick
		// can leave the pre-clamp value well out of range; `content_h`
		// lets next frame's builder reconstruct scrollbar geometry for
		// hit-testing clicks without re-measuring the child tree.
		if r.widgets != nil {
			st := r.widgets.states[vv.id]
			st.scroll_y  = off
			st.content_h = child_h
			r.widgets.states[vv.id] = st
		}

		push_clip(r, vp)
		render_view(r, vv.content^, {origin.x, origin.y - off}, {child_w, child_h})
		pop_clip(r)

		// Scrollbar: only shown when content exceeds the viewport. The
		// bar is a 6-px strip pinned to the right edge; the thumb
		// height is proportional to the viewport/content ratio. The
		// builder drives hit-testing and drag via cached content_h
		// from last frame, so the thumb is fully clickable.
		if max_off > 0 {
			// Slim 8px resting bar that fattens to 12px while the thumb is
			// hovered or dragged — a clear grab affordance that still reads
			// as a thin bar at rest. It grows leftward (right edge pinned),
			// so the expansion doesn't push off-screen.
			bar_w: f32 = 8
			if vv.hover_thumb || vv.dragging { bar_w = 12 }
			bar_x := origin.x + vp_w - bar_w - 2
			bar_y := origin.y + 2
			bar_h := vp_h - 4
			draw_rect(r, {bar_x, bar_y, bar_w, bar_h},
				vv.track_color, bar_w / 2)

			ratio := vp_h / child_h
			thumb_h := bar_h * ratio
			if thumb_h < 16 { thumb_h = 16 } // minimum tap target
			if thumb_h > bar_h { thumb_h = bar_h }
			thumb_t := off / max_off // 0..1
			thumb_y := bar_y + (bar_h - thumb_h) * thumb_t

			// Tint on hover/press so the scrollbar feels like a live
			// control. Active (dragging) gets the strongest tint,
			// matching native scrollbar convention.
			thumb_col := vv.thumb_color
			if vv.dragging         { thumb_col = color_tint(thumb_col, 0.25) }
			else if vv.hover_thumb { thumb_col = color_tint(thumb_col, 0.12) }
			draw_rect(r, {bar_x, thumb_y, bar_w, thumb_h},
				thumb_col, bar_w / 2)
		}

	case View_Select:
		if r.widgets != nil {
			widget_record_rect(r, vv.id,
				Rect{origin.x, origin.y, size.x, size.y})
		}

		bg := vv.color_bg
		if vv.hover { bg = color_tint(bg, 0.08) }
		draw_rect(r, {origin.x, origin.y, size.x, size.y}, bg, vv.radius)

		if vv.focused || vv.open {
			draw_focus_ring(r,
				{origin.x, origin.y, size.x, size.y},
				vv.radius, vv.color_focus, bg)
		} else {
			b: f32 = 1
			draw_rect(r, {origin.x,              origin.y,              size.x, b}, vv.color_border, 0)
			draw_rect(r, {origin.x,              origin.y + size.y - b, size.x, b}, vv.color_border, 0)
			draw_rect(r, {origin.x,              origin.y + b,          b,      size.y - 2*b}, vv.color_border, 0)
			draw_rect(r, {origin.x + size.x - b, origin.y + b,          b,      size.y - 2*b}, vv.color_border, 0)
		}

		display     := vv.value
		display_col := vv.color_fg
		if len(display) == 0 {
			display     = vv.placeholder
			display_col = vv.color_placeholder
		}

		ix := origin.x + vv.padding.x
		iy := origin.y + vv.padding.y
		iw := size.x - 2 * vv.padding.x
		// Caret geometry: a downward-pointing triangle drawn as four
		// stacked 1-px rows, each 2 px narrower than the one above.
		// Rendering it ourselves (instead of a Unicode glyph) avoids
		// the "font missing this code point" fallback rectangle that
		// shipped when we used ▾ — Inter has the glyph, but fontstash's
		// measurement of it was inconsistent across sizes.
		caret_w: f32 = 8
		caret_h: f32 = 4
		caret_x := origin.x + size.x - vv.padding.x - caret_w
		caret_y := origin.y + (size.y - caret_h) / 2

		_, lh := measure_text(r, display, vv.font_size)
		ty := iy + (size.y - 2*vv.padding.y - lh) / 2
		ascent := text_ascent(r, vv.font_size, 0)

		// Label (clipped so overflow doesn't escape into the caret area).
		label_w := iw - caret_w - 6
		if label_w < 0 { label_w = 0 }
		push_clip(r, {ix, iy, label_w, size.y - 2*vv.padding.y})
		draw_text(r, display, ix, ty + ascent, display_col, vv.font_size, 0)
		pop_clip(r)

		// Caret triangle. Each row is 1 px tall and shrinks by 2 px
		// total (1 px on each side) as it descends, giving a crisp ▼
		// that reads the same on any DPI.
		for i: f32 = 0; i < caret_h; i += 1 {
			row_w := caret_w - 2 * i
			if row_w < 1 { break }
			draw_rect(r,
				{caret_x + i, caret_y + i, row_w, 1},
				vv.color_caret, 0)
		}

	case View_Overlay:
		// Measure the child now so the post-pass has the intrinsic
		// size. Compute the natural placement relative to the anchor;
		// if it'd overflow the bottom (for .Below) or top (for .Above),
		// flip. Everything queued; actual draw happens in render_overlays.
		cs := view_size(r, vv.child^)
		x := vv.anchor.x + vv.offset.x
		y: f32
		if vv.pin {
			// Pinned: exact placement, no flip, no clamp. The child tracks a
			// moving element (a field on a canvas node) and must stay put.
			y = vv.anchor.y + vv.offset.y
		} else {
			switch vv.placement {
			case .Below:
				y = vv.anchor.y + vv.anchor.h + vv.offset.y
				if y + cs.y > f32(r.fb_size.y) && vv.anchor.y - cs.y >= 0 {
					y = vv.anchor.y - cs.y - vv.offset.y
				}
			case .Above:
				y = vv.anchor.y - cs.y - vv.offset.y
				if y < 0 && vv.anchor.y + vv.anchor.h + cs.y <= f32(r.fb_size.y) {
					y = vv.anchor.y + vv.anchor.h + vv.offset.y
				}
			}
			// Clamp into the surface so the overlay doesn't spill off screen —
			// common when a dropdown sits near the right edge, or a tall picker
			// near the bottom where neither below nor the flipped-above fits.
			// Top/left edge wins if the overlay is larger than the surface, so
			// its origin stays visible rather than rendering partly outside (on
			// a real compositor, out-of-surface pixels can't receive clicks).
			if x + cs.x > f32(r.fb_size.x) { x = f32(r.fb_size.x) - cs.x }
			if x < 0                       { x = 0 }
			if y + cs.y > f32(r.fb_size.y) { y = f32(r.fb_size.y) - cs.y }
			if y < 0                       { y = 0 }
		}

		op := vv.opacity
		if op == 0 { op = 1 } // legacy call sites that don't set opacity
		shadow_r: f32 = 8
		if vv.no_shadow { shadow_r = 0 }
		append(&r.overlays, Overlay_Entry{
			origin        = {x, y},
			size          = cs,
			child         = vv.child^,
			shadow_radius = shadow_r,
			opacity       = op,
		})

	case View_Tooltip:
		// Render the child first so the tooltip state can latch against
		// its actual rect. Stamp the widget record with (origin, size) —
		// the builder hit-tests this for the next frame's hover.
		render_view(r, vv.child^, origin, size)
		if r.widgets != nil {
			widget_record_rect(r, vv.id,
				Rect{origin.x, origin.y, size.x, size.y})
		}

		// Bubble contents only get queued when the builder decided the
		// hover has lasted long enough. Geometry: measure the text, wrap
		// it in a padded rounded-rect, anchor under the child with a
		// small gap. render_overlays will auto-flip `.Below` to `.Above`
		// if the bubble would overflow the framebuffer.
		if !vv.show || len(vv.text) == 0 { return }

		// Split on '\n' so multi-line tooltip text actually wraps at the
		// newline instead of rendering the glyph (fontstash draws a tofu
		// box for control chars). Measure each line individually and take
		// the widest one for bubble width; height scales with line count.
		lines := make([dynamic]string, 0, 4, context.temp_allocator)
		{
			start := 0
			for i in 0..<len(vv.text) {
				if vv.text[i] == '\n' {
					append(&lines, vv.text[start:i])
					start = i + 1
				}
			}
			append(&lines, vv.text[start:])
		}
		max_w: f32 = 0
		_, lh := measure_text(r, "", vv.font_size)
		for line in lines {
			lw, _ := measure_text(r, line, vv.font_size)
			if lw > max_w { max_w = lw }
		}
		bubble_w := max_w + 2 * vv.padding.x
		bubble_h := lh * f32(len(lines)) + 2 * vv.padding.y

		anchor := Rect{origin.x, origin.y, size.x, size.y}

		// Horizontally center the bubble under the child, clamped to
		// the framebuffer by render_overlays' own clamp logic.
		bx := anchor.x + (anchor.w - bubble_w) / 2
		by := anchor.y + anchor.h + 4
		if by + bubble_h > f32(r.fb_size.y) && anchor.y - bubble_h - 4 >= 0 {
			by = anchor.y - bubble_h - 4
		}
		if bx + bubble_w > f32(r.fb_size.x) { bx = f32(r.fb_size.x) - bubble_w }
		if bx < 0                           { bx = 0 }

		children := make([]View, len(lines), context.temp_allocator)
		for line, i in lines {
			children[i] = View_Text{str = line, color = vv.color_fg, size = vv.font_size}
		}
		bubble := View_Stack{
			direction   = .Column,
			width       = bubble_w,
			height      = bubble_h,
			bg          = vv.color_bg,
			radius      = vv.radius,
			main_align  = .Center,
			cross_align = .Center,
			children    = children,
		}
		// shadow < 0 keeps the default radius-based shadow; >= 0 overrides
		// it (0 = none, for compositor backdrop-blur — see tooltip docs).
		shadow_r := vv.radius
		if vv.shadow >= 0 { shadow_r = vv.shadow }
		append(&r.overlays, Overlay_Entry{
			origin        = {bx, by},
			size          = {bubble_w, bubble_h},
			child         = bubble,
			shadow_radius = shadow_r,
			opacity       = 1,
		})

	case View_Zone:
		// Passthrough render + rect-record. The child paints itself;
		// the zone just stamps the bounding rect so next frame's
		// builder can hit-test clicks against it.
		render_view(r, vv.child^, origin, size)
		if r.widgets != nil {
			widget_record_rect(r, vv.id,
				Rect{origin.x, origin.y, size.x, size.y})
		}

	case View_Dialog:
		if !vv.open { return }

		// Any popover overlays queued before the dialog (select drop-
		// downs, pickers, menus…) belong to widgets that built earlier
		// in the tree with stale `open = true`. The dialog's builder
		// sweeps those widgets' state flags, but their view trees —
		// including the View_Overlay nodes that already queued here —
		// can't be retroactively unbuilt. Clearing the queue strips
		// them so nothing peeks out from under the scrim on the
		// dialog-open frame. Overlays queued LATER (e.g. a picker
		// inside the dialog card) are not affected because they
		// append after this point during render.
		clear(&r.overlays)

		// Scrim spans the framebuffer. Enqueued first so the card,
		// queued after, draws on top of it.
		fb_w := f32(r.fb_size.x)
		fb_h := f32(r.fb_size.y)
		scrim_child := View_Rect{
			size   = {fb_w, fb_h},
			color  = vv.color_scrim,
			radius = 0,
		}
		append(&r.overlays, Overlay_Entry{
			origin  = {0, 0},
			size    = {fb_w, fb_h},
			child   = scrim_child,
			opacity = 1,
		})

		// Card size: intrinsic child + padding, capped by max_width
		// and the framebuffer. `width` forces a fixed width when
		// non-zero. With a pinned footer, `child` is a fill-mode scroll
		// tree that reports a fill size, so size from `measure` (the
		// unwrapped body+footer) instead.
		size_src := vv.child^
		if vv.measure != nil { size_src = vv.measure^ }
		card_w, card_h := dialog_card_size(r, size_src, vv.width, vv.max_width, vv.padding, fb_w, fb_h)

		// Center the card in the framebuffer. The content child gets
		// the inner rect (after padding) as its assigned size — which
		// stretches any flex/stretch content inside to the card width.
		card_x := (fb_w - card_w) / 2
		card_y := (fb_h - card_h) / 2

		// Stamp the card rect for next-frame focus trap + backdrop
		// click detection. Widget_Store.modal_rect was cleared at the
		// top of the frame; setting it here re-arms those systems.
		if r.widgets != nil {
			r.widgets.modal_rect = Rect{card_x, card_y, card_w, card_h}
			widget_record_rect(r, vv.id,
				Rect{card_x, card_y, card_w, card_h})
		}

		// Compose the card: a Stack with bg + radius wrapping the
		// child at the inner padded position. Using a Stack (rather
		// than manually emitting rect + child) keeps the renderer
		// single-pass and lets the child pick up stretch/flex against
		// the card width the same way it would inside any container.
		content_children := make([]View, 1, context.temp_allocator)
		content_children[0] = vv.child^
		card := View_Stack{
			direction   = .Column,
			padding     = vv.padding,
			width       = card_w,
			height      = card_h,
			bg          = vv.color_bg,
			radius      = vv.radius,
			cross_align = .Stretch,
			children    = content_children,
		}
		append(&r.overlays, Overlay_Entry{
			origin        = {card_x, card_y},
			size          = {card_w, card_h},
			child         = card,
			shadow_radius = 8,
			opacity       = 1,
		})

	case View_Image:
		// Zero-axis sentinel mirrors View_Rect: fills the assigned size
		// on that axis, so `image(path, width=0)` expands to the column.
		w := vv.size.x == 0 ? size.x : vv.size.x
		h := vv.size.y == 0 ? size.y : vv.size.y
		box := Rect{origin.x, origin.y, w, h}

		entry := image_cache_get(r, vv.path)
		if entry == nil {
			// Decode failure — draw a magenta placeholder so the bad
			// path is visually obvious without crashing.
			draw_rect(r, box, {1, 0, 1, 1}, vv.radius)
			return
		}
		// A border is a filled rounded rect behind the image; inset the
		// image by its width and shrink the radius to keep corners
		// concentric — no border logic needed in the shader.
		img_box := box
		radius  := vv.radius
		if vv.border > 0 && vv.border_color.a > 0 {
			draw_rect(r, box, vv.border_color, vv.radius)
			b := vv.border
			img_box = Rect{box.x + b, box.y + b, max(0, box.w - 2*b), max(0, box.h - 2*b)}
			radius  = max(0, vv.radius - b)
		}
		pos, uv := image_fit_rects(img_box, f32(entry.width), f32(entry.height), vv.fit)
		// Clip to the declared box so `.None` with a larger native size
		// (or any future fit that extends past the slot) can't bleed
		// into neighboring widgets. Matches CSS `object-fit` behavior.
		push_clip(r, img_box)
		batch_push_image(r, entry.dset, pos, uv, vv.tint, radius)
		pop_clip(r)

	case View_Split:
		// Record the container rect so next frame's builder can hit-
		// test the divider and clamp drags against the main-axis size.
		if r.widgets != nil {
			widget_record_rect(r, vv.id,
				Rect{origin.x, origin.y, size.x, size.y})
		}

		// Clamp first_size to the visible range so the second pane is
		// never negative, even if the app feeds back a value from a
		// larger prior size (e.g. the window just shrunk). Doesn't
		// emit an on_resize — layout clamping is a one-frame visual
		// correction; the next drag will write a clean value back.
		dt := vv.divider_thickness
		first := vv.first_size

		// Divider visual — a thin pill centered in the hit zone, with
		// a small inset on the main axis so its caps don't butt up
		// against any rounded pane corners the children paint (same
		// pattern as the table column resize handle in Phase 13). The
		// full `dt`-wide strip is still the *hit* target; only the
		// visible stripe is the pill.
		div_visual: f32 = 2                  // visible stripe thickness
		end_inset:  f32 = 8                  // axial inset per end

		div_col := vv.color_divider
		if vv.pressed    { div_col = vv.color_divider_pressed }
		else if vv.hover { div_col = vv.color_divider_hover   }

		switch vv.direction {
		case .Row:
			main := size.x
			if first > main - dt { first = main - dt }
			if first < 0         { first = 0 }
			second_main := main - first - dt
			if second_main < 0 { second_main = 0 }

			render_view(r, vv.first^,  origin,                           {first,       size.y})
			render_view(r, vv.second^, {origin.x + first + dt, origin.y}, {second_main, size.y})

			// Clamp the axial inset so panes under ~16 px tall still
			// show a visible handle.
			inset := end_inset
			if size.y < inset * 2 + 8 { inset = max(0, (size.y - 8) * 0.5) }
			px := origin.x + first + (dt - div_visual) * 0.5
			py := origin.y + inset
			draw_rect(r, {px, py, div_visual, size.y - inset*2},
				div_col, div_visual * 0.5)

		case .Column:
			main := size.y
			if first > main - dt { first = main - dt }
			if first < 0         { first = 0 }
			second_main := main - first - dt
			if second_main < 0 { second_main = 0 }

			render_view(r, vv.first^,  origin,                           {size.x, first})
			render_view(r, vv.second^, {origin.x, origin.y + first + dt}, {size.x, second_main})

			inset := end_inset
			if size.x < inset * 2 + 8 { inset = max(0, (size.x - 8) * 0.5) }
			px := origin.x + inset
			py := origin.y + first + (dt - div_visual) * 0.5
			draw_rect(r, {px, py, size.x - inset*2, div_visual},
				div_col, div_visual * 0.5)
		}

	case View_Link:
		if r.widgets != nil {
			widget_record_rect(r, vv.id,
				Rect{origin.x, origin.y, size.x, size.y})
		}

		col := vv.color
		if vv.hover || vv.focused { col = vv.color_hover }

		ascent := text_ascent(r, vv.font_size, 0)
		tw, lh := measure_text(r, vv.label, vv.font_size)
		tx := origin.x
		ty := origin.y

		draw_text(r, vv.label, tx, ty + ascent, col, vv.font_size, 0)

		if vv.focused {
			// Two-px outline so the link's focus ring matches the
			// thickness used by button/checkbox/radio/toggle/select —
			// consistent focus styling across every interactive widget.
			// Hollow (four rects) rather than fill-inset because links
			// paint over whatever panel bg the caller supplies, which
			// draw_focus_ring's inner redraw would cover up.
			pad:  f32 = 2
			b:    f32 = 2
			rx := tx - pad
			ry := ty - pad
			rw := tw + 2*pad
			rh := lh + 2*pad
			fc := vv.color_focus
			draw_rect(r, {rx,          ry,          rw, b},          fc, 0)
			draw_rect(r, {rx,          ry + rh - b, rw, b},          fc, 0)
			draw_rect(r, {rx,          ry + b,      b,  rh - 2*b},   fc, 0)
			draw_rect(r, {rx + rw - b, ry + b,      b,  rh - 2*b},   fc, 0)
		}

		if vv.underline {
			uy := ty + ascent + 2
			if uy + 1 > ty + lh { uy = ty + lh - 1 }
			draw_rect(r, {tx, uy, tw, 1}, col, 0)
		}

	case View_Toast:
		if !vv.visible || vv.child == nil { return }

		fb_w := f32(r.fb_size.x)
		fb_h := f32(r.fb_size.y)

		cs := view_size(r, vv.child^)
		// Clamp to the framebuffer minus twice the margin so a too-wide
		// message doesn't disappear past the edge on small windows.
		cw := cs.x
		ch := cs.y
		max_w := fb_w - 2 * vv.margin
		if max_w < 0 { max_w = 0 }
		if cw > max_w { cw = max_w }

		x, y: f32
		switch vv.anchor {
		case .Top_Left:       x = vv.margin;                y = vv.margin
		case .Top_Center:     x = (fb_w - cw) / 2;          y = vv.margin
		case .Top_Right:      x = fb_w - cw - vv.margin;    y = vv.margin
		case .Bottom_Left:    x = vv.margin;                y = fb_h - ch - vv.margin
		case .Bottom_Center:  x = (fb_w - cw) / 2;          y = fb_h - ch - vv.margin
		case .Bottom_Right:   x = fb_w - cw - vv.margin;    y = fb_h - ch - vv.margin
		}

		append(&r.overlays, Overlay_Entry{
			origin        = {x, y},
			size          = {cw, ch},
			child         = vv.child^,
			shadow_radius = 8,
			opacity       = 1,
		})

	case View_Deferred:
		// The parent stack has already sized us via flex / stretch /
		// explicit extent — `size` is the rect we were assigned. Hand
		// that to the caller's builder to materialise the subtree and
		// render it in our slot. The subtree itself is arbitrary and
		// may include further deferred nodes (nesting works because we
		// just recurse through render_view).
		if vv.trampoline == nil { return }
		child := vv.trampoline(vv.ctx, vv.data, vv.build_raw, size)
		render_view(r, child, origin, size)

	case View_Canvas:
		if vv.draw == nil { return }
		// Fill sentinels: zero on either axis adopts the parent's
		// assigned extent. Matches View_Rect / View_Image / View_Stack.
		w := vv.size.x == 0 ? size.x : vv.size.x
		h := vv.size.y == 0 ? size.y : vv.size.y
		bounds := Rect{origin.x, origin.y, w, h}
		// Record this frame's rect so next frame's view can hit-test
		// against it via widget_last_rect(ctx, id).
		if r.widgets != nil && vv.id != 0 {
			widget_record_rect(r, vv.id, bounds)
		}
		// Scissor the callback's draws to the canvas rect. Without this
		// a runaway `draw_rect` could paint over neighbour widgets.
		push_clip(r, bounds)
		vv.draw(vv.user, Canvas_Painter{r = r, bounds = bounds})
		pop_clip(r)
	}
}

// render_scroll_xy: View_Scroll's two-axis path (`horizontal = true`).
@(private)
render_scroll_xy :: proc(r: ^Renderer, vv: View_Scroll, origin: [2]f32, vp_w, vp_h: f32) {
	G :: SCROLL_BAR_GUTTER
	cs := view_size(r, vv.content^)

	// A bar's gutter steals room from the other axis, so settle both together.
	need_h := cs.x > vp_w
	need_v := cs.y > vp_h
	if need_h && !need_v { need_v = cs.y > vp_h - G }
	if need_v && !need_h { need_h = cs.x > vp_w - G }
	gut_x: f32 = G if need_v else 0
	gut_y: f32 = G if need_h else 0

	child_w := max(cs.x, vp_w - gut_x)
	child_h := cs.y
	// Include the other bar's gutter so `content - viewport` is the scroll range.
	content_w := child_w + gut_x
	content_h := child_h + gut_y
	max_x := max(content_w - vp_w, 0)
	max_y := max(content_h - vp_h, 0)

	scale := r.scale if r.scale > 0 else 1
	off_x := math.floor(clamp(vv.offset_x, 0, max_x) * scale) / scale
	off_y := math.floor(clamp(vv.offset_y, 0, max_y) * scale) / scale

	if r.widgets != nil {
		st := r.widgets.states[vv.id]
		st.scroll_x, st.scroll_y   = off_x, off_y
		st.content_w, st.content_h = content_w, content_h
		r.widgets.states[vv.id] = st
	}

	// Content stays out of the bars' gutters (the scroll range includes them).
	push_clip(r, {origin.x, origin.y, vp_w - gut_x, vp_h - gut_y})
	render_view(r, vv.content^, {origin.x - off_x, origin.y - off_y}, {child_w, child_h})
	pop_clip(r)

	if need_v {
		bw: f32 = 12 if (vv.hover_thumb || vv.dragging) else 8
		bx := origin.x + vp_w - bw - 2
		by := origin.y + 2
		bl := vp_h - 4 - gut_y
		draw_rect(r, {bx, by, bw, bl}, vv.track_color, bw / 2)
		tl := bl * vp_h / content_h
		if tl < 16 { tl = 16 }
		if tl > bl { tl = bl }
		t: f32 = (off_y / max_y) if max_y > 0 else 0
		col := vv.thumb_color
		if vv.dragging         { col = color_tint(col, 0.25) }
		else if vv.hover_thumb { col = color_tint(col, 0.12) }
		draw_rect(r, {bx, by + (bl - tl) * t, bw, tl}, col, bw / 2)
	}
	if need_h {
		bh: f32 = 12 if (vv.hover_thumb_x || vv.dragging_x) else 8
		bx := origin.x + 2
		by := origin.y + vp_h - bh - 2
		bl := vp_w - 4 - gut_x
		draw_rect(r, {bx, by, bl, bh}, vv.track_color, bh / 2)
		tl := bl * vp_w / content_w
		if tl < 16 { tl = 16 }
		if tl > bl { tl = bl }
		t: f32 = (off_x / max_x) if max_x > 0 else 0
		col := vv.thumb_color
		if vv.dragging_x         { col = color_tint(col, 0.25) }
		else if vv.hover_thumb_x { col = color_tint(col, 0.12) }
		draw_rect(r, {bx + (bl - tl) * t, by, tl, bh}, col, bh / 2)
	}
}

// render_overlays drains the overlay list queued during the main
// render_view pass and draws each entry on top of the existing frame.
// Called by `run` after the tree renders and before `frame_end`.
//
// Processing uses an index cursor rather than a range-for so overlays
// that enqueue further overlays (nested sub-menus, tooltips inside a
// popover) are picked up in the same frame without extra plumbing.
render_overlays :: proc(r: ^Renderer) {
	i := 0
	for i < len(r.overlays) {
		e := r.overlays[i]

		// Opacity fade: popover builders animate `anim_t` toward 1 on
		// open and 0 on close; that value is piped here via
		// `e.opacity`. 0 suppresses the overlay entirely so drop
		// shadows and clip push don't leak. Nested overlays (e.g. a
		// tooltip inside a popover) multiply: save and restore.
		opacity := e.opacity
		if opacity == 0 && e.shadow_radius > 0 {
			// Opacity 0 + non-zero shadow radius still renders — that's
			// the "just a shadow" case, used by nothing in-tree but
			// valid if a future widget wants it. Guard so fully-faded
			// entries with no shadow can early-out.
		}
		if opacity <= 0 {
			i += 1
			continue
		}
		saved_alpha := r.alpha_multiplier
		r.alpha_multiplier = saved_alpha * opacity

		// Soft drop shadow beneath the popover card. shadow_radius == 0
		// opts out (used by dialog scrims and other full-screen entries
		// that shouldn't cast one). Blur + offset are hardcoded to match
		// a light-from-above convention; apps that want a different
		// depth feel can stamp their own via `draw_shadow` before
		// returning their view.
		if e.shadow_radius > 0 {
			draw_shadow(r,
				Rect{e.origin.x, e.origin.y, e.size.x, e.size.y},
				e.shadow_radius,
				16,                          // blur, px
				Color{0, 0, 0, 0.28},        // shadow tint
				{0, 4},                      // offset: light from above
			)
		}
		// Bracket the overlay subtree render so `widget_record_rect` stamps
		// `last_overlay_frame` on every widget that renders inside this
		// overlay. `widget_hovered` reads that stamp to gate input
		// z-correctly — without it, widgets in the main tree whose rect
		// happens to overlap an open modal card would still receive clicks
		// through the scrim.
		if r.widgets != nil { r.widgets.inside_overlay_depth += 1 }
		render_view(r, e.child, e.origin, e.size)
		if r.widgets != nil { r.widgets.inside_overlay_depth -= 1 }

		r.alpha_multiplier = saved_alpha
		i += 1
	}
}

// draw_focus_ring paints a 2-px accent outline that respects the widget's
// corner radius. We don't have an SDF stroke primitive, so the ring is
// emulated as "repaint the whole rect in the ring color, then inset the
// widget's fill on top" — two SDF rounded-rect draws instead of four
// sharp-cornered strips. Callers pass the fill color they just drew
// under the widget (the bg) so the inset layer matches.
@(private)
draw_focus_ring :: proc(r: ^Renderer, rr: Rect, radius: f32, ring: Color, fill: Color) {
	w: f32 = 2
	draw_rect(r, {rr.x, rr.y, rr.w, rr.h}, ring, radius)
	inner_r := radius - w
	if inner_r < 0 { inner_r = 0 }
	draw_rect(r,
		{rr.x + w, rr.y + w, rr.w - 2*w, rr.h - 2*w},
		fill, inner_r)
}

// stack_render is the one place that implements flex distribution and
// main/cross alignment. It runs in one linear pass over the children:
// measure → distribute remainder to flex → place each child.
// dialog_card_size computes a dialog card's outer width and height. Width is
// the content's intrinsic width (or the forced `width`), capped by `max_width`
// and the framebuffer. Height is measured at the *clamped* inner width via
// `view_height_for_width`, not the intrinsic one-line size — content clamped to
// the card (a wrap_row, a wrapping paragraph) grows taller there, and sizing
// from the intrinsic height spills the last child below the card edge.
@(private)
dialog_card_size :: proc(r: ^Renderer, child: View, width, max_width, padding, fb_w, fb_h: f32) -> (card_w, card_h: f32) {
	cs := view_size(r, child)
	card_w = cs.x + 2 * padding
	if width > 0 { card_w = width }
	if max_width > 0 && card_w > max_width { card_w = max_width }
	if card_w > fb_w - 16 { card_w = fb_w - 16 }

	inner_w := card_w - 2 * padding
	if inner_w < 0 { inner_w = 0 }
	card_h = view_height_for_width(r, child, inner_w) + 2 * padding
	if card_h > fb_h - 16 { card_h = fb_h - 16 }
	return
}

// wrap_row_measure_height walks `w.children` at the assigned `width` and
// reports the total height the wrap would occupy. Pure measurement — no
// rendering, no allocation. Used by view_size when an explicit width is
// set, and by stack_render's column path when the parent has a known
// inner cross extent.
@(private)
wrap_row_measure_height :: proc(r: ^Renderer, w: View_Wrap_Row, width: f32) -> f32 {
	inner_w := width - 2 * w.padding
	if inner_w < 0 { inner_w = 0 }

	cursor_x:    f32 = 0
	line_h:      f32 = 0
	total_h:     f32 = 0
	line_count:  int = 0
	first_in_ln: bool = true

	for child in w.children {
		cs := view_size(r, child)
		// Decide whether this child fits on the current line. The first
		// child of every line always fits regardless of width — even if
		// it overflows, splitting it onto an empty next line wouldn't
		// help. Subsequent children need spacing + width to fit.
		need := cs.x
		if !first_in_ln { need += w.spacing }
		if !first_in_ln && cursor_x + need > inner_w {
			// Wrap: commit the current line, start a new one.
			total_h += line_h
			line_count += 1
			cursor_x = 0
			line_h = 0
			first_in_ln = true
			need = cs.x
		}
		cursor_x += need
		if cs.y > line_h { line_h = cs.y }
		first_in_ln = false
	}
	if !first_in_ln {
		total_h += line_h
		line_count += 1
	}
	if line_count > 1 { total_h += w.line_spacing * f32(line_count - 1) }
	return total_h + 2 * w.padding
}

@(private)
wrap_row_render :: proc(r: ^Renderer, w: View_Wrap_Row, origin: [2]f32, size: [2]f32) {
	if w.bg[3] > 0 {
		draw_rect(r, {origin.x, origin.y, size.x, size.y}, w.bg, w.radius)
	}
	if len(w.children) == 0 { return }

	inner_w := size.x - 2 * w.padding
	if inner_w < 0 { inner_w = 0 }

	// Two-pass: first pass groups children into lines and records the
	// tallest child per line. Second pass renders each line at its
	// computed y. The frame arena absorbs the tiny per-line slices so
	// neither pass leaks.
	n := len(w.children)
	sizes      := make([][2]f32,        n, context.temp_allocator)
	line_start := make([dynamic]int, 0, n, context.temp_allocator)
	line_count := make([dynamic]int, 0, n, context.temp_allocator)
	line_h     := make([dynamic]f32, 0, n, context.temp_allocator)

	cursor_x:    f32 = 0
	cur_line_h:  f32 = 0
	cur_count:   int = 0
	cur_first:   int = 0
	first_in_ln: bool = true

	for child, i in w.children {
		cs := view_size(r, child)
		sizes[i] = cs
		need := cs.x
		if !first_in_ln { need += w.spacing }
		if !first_in_ln && cursor_x + need > inner_w {
			append(&line_start, cur_first)
			append(&line_count, cur_count)
			append(&line_h,     cur_line_h)
			cur_first = i
			cur_count = 0
			cur_line_h = 0
			cursor_x = 0
			first_in_ln = true
			need = cs.x
		}
		cursor_x += need
		if cs.y > cur_line_h { cur_line_h = cs.y }
		cur_count += 1
		first_in_ln = false
	}
	if cur_count > 0 {
		append(&line_start, cur_first)
		append(&line_count, cur_count)
		append(&line_h,     cur_line_h)
	}

	cursor_y := origin.y + w.padding
	for li in 0..<len(line_start) {
		x := origin.x + w.padding
		first := line_start[li]
		count := line_count[li]
		for k in 0..<count {
			i := first + k
			if k > 0 { x += w.spacing }
			render_view(r, w.children[i], {x, cursor_y}, sizes[i])
			x += sizes[i].x
		}
		cursor_y += line_h[li]
		if li < len(line_start) - 1 { cursor_y += w.line_spacing }
	}
}

@(private)
stack_render :: proc(r: ^Renderer, s: View_Stack, origin: [2]f32, size: [2]f32) {
	// Soft drop shadow behind the box. Drawn first so the bg fill sits on top,
	// and `draw_shadow` extends the quad outside the rect — no clip is active
	// here, so it isn't cut by the stack's own bounds. Same pass the overlay
	// pipeline uses. Default tint matches the popover shadow.
	if s.shadow > 0 {
		col := s.shadow_color
		if col[3] == 0 { col = Color{0, 0, 0, 0.28} }
		draw_shadow(r, {origin.x, origin.y, size.x, size.y}, s.radius, s.shadow, col, {0, s.shadow_y}, s.corners)
	}

	// Background (if any) renders at the stack's full assigned size, so it
	// covers the padded gutter as well as the content area. Per-corner radii
	// when `corners` is set (any entry non-zero); otherwise the single
	// `radius` rounds all four equally.
	if s.bg[3] > 0 {
		if s.corners[0] > 0 || s.corners[1] > 0 || s.corners[2] > 0 || s.corners[3] > 0 {
			draw_round_rect(r, {origin.x, origin.y, size.x, size.y}, s.bg, s.corners)
		} else {
			draw_rect(r, {origin.x, origin.y, size.x, size.y}, s.bg, s.radius)
		}
	}

	n := len(s.children)
	if n == 0 { return }

	inner := [2]f32{size.x - 2 * s.padding, size.y - 2 * s.padding}
	inner_main  := s.direction == .Column ? inner.y : inner.x
	inner_cross := s.direction == .Column ? inner.x : inner.y

	// Per-child assigned sizes. Start with intrinsics, then overwrite the
	// main axis for flex children after we know the remainder.
	sizes   := make([][2]f32, n, context.temp_allocator)
	weights := make([]f32,    n, context.temp_allocator)

	non_flex_main: f32 = 0
	total_weight:  f32 = 0

	// In a stretching column, child heights can depend on the assigned
	// cross extent (wrap_row, sub-columns containing wrap_row). Use
	// height-for-width so the column reserves enough vertical space.
	stretching_col := s.direction == .Column && s.cross_align == .Stretch && inner_cross > 0

	for child, i in s.children {
		#partial switch c in child {
		case View_Flex:
			weights[i] = c.weight
			total_weight += c.weight
			sizes[i] = view_size(r, c.child^)
		case:
			cs := view_size(r, child)
			sizes[i] = cs
			if stretching_col {
				h := view_height_for_width(r, child, inner_cross)
				if h > cs.y { sizes[i].y = h }
			}
			non_flex_main += s.direction == .Column ? sizes[i].y : sizes[i].x
		}
	}

	total_spacing: f32 = 0
	if n > 1 { total_spacing = s.spacing * f32(n - 1) }

	remaining := inner_main - non_flex_main - total_spacing
	if remaining < 0 { remaining = 0 }

	// Distribute remaining main-axis space among flex children. Floor each
	// share at the child's `min_main` so a tight parent doesn't squeeze a
	// flex child into oblivion. Children whose proportional share already
	// meets the floor split the remaining space normally; children pinned
	// at their floor consume their floor and exit the proportional pool,
	// then we re-distribute among the rest. One pass is enough — pinning
	// can only reduce the remainder, never grow it.
	if total_weight > 0 {
		pinned := make([]bool, n, context.temp_allocator)
		for {
			free_weight: f32 = 0
			free_remaining := remaining
			for i in 0..<n {
				if pinned[i] {
					if s.direction == .Column { free_remaining -= sizes[i].y }
					else                      { free_remaining -= sizes[i].x }
				} else if weights[i] > 0 {
					free_weight += weights[i]
				}
			}
			if free_remaining < 0 { free_remaining = 0 }
			if free_weight == 0   { break }

			pinned_any := false
			for i in 0..<n {
				if pinned[i] || weights[i] == 0 { continue }
				share := free_remaining * (weights[i] / free_weight)
				#partial switch c in s.children[i] {
				case View_Flex:
					if c.min_main > 0 && share < c.min_main {
						share = c.min_main
						pinned[i] = true
						pinned_any = true
					}
				}
				if s.direction == .Column { sizes[i].y = share }
				else                      { sizes[i].x = share }
			}
			if !pinned_any { break }
		}
	}

	// Main alignment only has leftover to distribute when there are no
	// flex children. With flex children, `remaining` has already been
	// consumed.
	lead:      f32 = 0
	extra_gap: f32 = 0
	if total_weight == 0 && remaining > 0 {
		switch s.main_align {
		case .Start:
			// leading offset 0; leftover trails naturally at the end.
		case .Center:
			lead = remaining / 2
		case .End:
			lead = remaining
		case .Space_Between:
			if n > 1 { extra_gap = remaining / f32(n - 1) }
			else     { lead = remaining / 2 }
		case .Space_Around:
			lead = remaining / f32(n * 2)
			extra_gap = remaining / f32(n)
		}
	}

	cursor := [2]f32{origin.x + s.padding, origin.y + s.padding}
	if s.direction == .Column { cursor.y += lead }
	else                      { cursor.x += lead }

	for child, i in s.children {
		// Stretch expands the cross axis to the stack's inner cross.
		if s.cross_align == .Stretch {
			if s.direction == .Column { sizes[i].x = inner_cross }
			else                      { sizes[i].y = inner_cross }
		}

		child_cross := s.direction == .Column ? sizes[i].x : sizes[i].y
		cross_offset: f32 = 0
		switch s.cross_align {
		case .Start, .Stretch:
			cross_offset = 0
		case .Center:
			cross_offset = (inner_cross - child_cross) / 2
		case .End:
			cross_offset = inner_cross - child_cross
		}

		child_origin := cursor
		if s.direction == .Column { child_origin.x += cross_offset }
		else                      { child_origin.y += cross_offset }

		render_view(r, child, child_origin, sizes[i])

		step := s.direction == .Column ? sizes[i].y : sizes[i].x
		if s.direction == .Column { cursor.y += step } else { cursor.x += step }
		if i < n - 1 {
			gap := s.spacing + extra_gap
			if s.direction == .Column { cursor.y += gap } else { cursor.x += gap }
		}
	}
}

// view_declared_width is the width a view explicitly asks for (0 if it sizes
// to its content), so a scroll honours it instead of fitting it.
@(private)
view_declared_width :: proc(v: View) -> f32 {
	#partial switch vv in v {
	case View_Stack:    return vv.width
	case View_Wrap_Row: return vv.width
	case View_Rect:     return vv.size.x
	case View_Clip:     return vv.size.x
	case View_Canvas:   return vv.size.x
	case View_Scroll:   return vv.size.x
	case View_Flex:     return view_declared_width(vv.child^)
	}
	return 0
}
