/*
Emoji presentation (UTS #51).

`emoji_cluster_len` answers one question for font selection: does the
grapheme cluster at the start of `text` ask to be drawn as an emoji, and
if so how many bytes is it? A caller that picks fonts per codepoint
splits such a cluster whenever the text font happens to cover one of its
parts (Inter has U+2764, so "❤️‍🔥" came out as a black heart plus a
flame, and a keycap "1️⃣" never formed in any text font).

Properties come from the same embedded `emoji-data.txt` the grapheme
tables use, parsed lazily on first call.
*/
package itemize

import "base:runtime"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:unicode/utf8"

@(private="file")
EMOJI_PROPS :: #load("../tools/ucd/emoji-data.txt", string)

@(private="file")
Rune_Range :: struct { start, end: rune }

@(private="file") g_emoji_pres:      []Rune_Range
@(private="file") g_emoji_pres_once: sync.Once

@(private="file")
init_emoji_presentation :: proc() {
	context.allocator = runtime.heap_allocator()
	tmp := make([dynamic]Rune_Range, 0, 128)
	data := EMOJI_PROPS
	for line in strings.split_lines_iterator(&data) {
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || trimmed[0] == '#' { continue }
		if hash := strings.index_byte(trimmed, '#'); hash >= 0 {
			trimmed = strings.trim_space(trimmed[:hash])
		}
		semi := strings.index_byte(trimmed, ';')
		if semi < 0 { continue }
		if strings.trim_space(trimmed[semi + 1:]) != "Emoji_Presentation" { continue }
		cp := strings.trim_space(trimmed[:semi])
		r: Rune_Range
		if dot := strings.index(cp, ".."); dot >= 0 {
			s, _ := strconv.parse_u64_of_base(cp[:dot], 16)
			e, _ := strconv.parse_u64_of_base(cp[dot + 2:], 16)
			r = {rune(s), rune(e)}
		} else {
			s, _ := strconv.parse_u64_of_base(cp, 16)
			r = {rune(s), rune(s)}
		}
		append(&tmp, r)
	}
	for i in 1..<len(tmp) { // insertion sort: ~80 ranges, once per process
		j := i
		for j > 0 && tmp[j - 1].start > tmp[j].start {
			tmp[j - 1], tmp[j] = tmp[j], tmp[j - 1]
			j -= 1
		}
	}
	g_emoji_pres = tmp[:]
}

// is_emoji_presentation reports Emoji_Presentation=Yes: the codepoint is
// drawn as an emoji by default, with no variation selector (😀, ⚡, ⬜).
is_emoji_presentation :: proc(r: rune) -> bool {
	sync.once_do(&g_emoji_pres_once, init_emoji_presentation)
	lo, hi := 0, len(g_emoji_pres)
	for lo < hi {
		mid := (lo + hi) / 2
		row := g_emoji_pres[mid]
		switch {
		case r < row.start: hi = mid
		case r > row.end:   lo = mid + 1
		case:               return true
		}
	}
	return false
}

// is_emoji_modifier reports Emoji_Modifier: the five skin tones.
is_emoji_modifier :: proc(r: rune) -> bool {
	return r >= 0x1F3FB && r <= 0x1F3FF
}

// emoji_cluster_len returns the byte length of the grapheme cluster at the
// start of `text` when that cluster asks for emoji presentation, and 0
// when it does not (or `text` is empty). A cluster asks for emoji when it
//
//   - contains U+FE0F (emoji variation selector), or
//   - has an Emoji_Modifier after its base, or
//   - joins pictographs with ZWJ, or is a pair of regional indicators, or
//   - starts with an Emoji_Presentation=Yes codepoint,
//
// and does not contain U+FE0E (text variation selector), which asks for
// the text glyph instead.
//
// Plain text returns 0 after looking at one or two codepoints: only a
// possible emoji base, or an ASCII character followed by U+FE0F (a keycap
// such as "1️⃣"), goes on to the grapheme iterator.
emoji_cluster_len :: proc(text: string) -> int {
	if len(text) == 0 { return 0 }
	first, _ := utf8.decode_rune_in_string(text)
	if first < 0x80 {
		// Keycap base: [0-9#*] immediately followed by U+FE0F (EF B8 8F).
		is_keycap_base := (first >= '0' && first <= '9') || first == '#' || first == '*'
		if !is_keycap_base || len(text) < 4 || text[1] != 0xEF || text[2] != 0xB8 || text[3] != 0x8F { return 0 }
	} else {
		// Every emoji base is ©, ®, in U+203C..U+3299, or at U+1F000 and up.
		if first != 0xA9 && first != 0xAE && (first < 0x203C || (first > 0x3299 && first < 0x1F000)) { return 0 }
		cls := gcb_class(first)
		if cls != .Extended_Pictographic && cls != .Regional_Indicator && !is_emoji_presentation(first) { return 0 }
	}

	it := grapheme_iter_make(text)
	_, hi, ok := grapheme_iter_next(&it)
	if !ok || hi <= 0 { return 0 }

	wants := is_emoji_presentation(first)
	runes := 0
	after_zwj := false
	for i := 0; i < hi; {
		r, n := utf8.decode_rune_in_string(text[i:])
		switch {
		case r == 0xFE0E: return 0
		case r == 0xFE0F: wants = true
		case after_zwj && gcb_class(r) == .Extended_Pictographic: wants = true // a ZWJ sequence
		case runes > 0 && is_emoji_modifier(r): wants = true
		case runes == 1 && gcb_class(r) == .Regional_Indicator && gcb_class(first) == .Regional_Indicator: wants = true
		}
		after_zwj = r == 0x200D
		runes += 1
		i += max(n, 1)
	}
	return hi if wants else 0
}
