/*
GDEF — Glyph Definition table. Only the glyph class definition is read:
the glyph classes (which glyphs are marks), and the mark attachment
classes and mark glyph sets that GPOS lookup flags filter by.

Header (versions 1.0, 1.2, 1.3 share these fields):

    majorVersion        u16
    minorVersion        u16
    glyphClassDefOffset      Offset16   (0 = no class definitions)
    attachListOffset         Offset16
    ligCaretListOffset       Offset16
    markAttachClassDefOffset Offset16
    markGlyphSetsDefOffset   Offset16   (version 1.2 and later)

Reference: OpenType spec, "GDEF — Glyph Definition Table".
*/
package parse

Gdef :: struct {
	data:            []u8,
	class_def_off:   u16, // 0 = the font defines no glyph classes
	mark_attach_off: u16, // MarkAttachClassDef, 0 = none
	mark_sets_off:   u16, // MarkGlyphSetsDef (version 1.2+), 0 = none
}

Gdef_Class :: enum u8 {
	None      = 0,
	Base      = 1,
	Ligature  = 2,
	Mark      = 3,
	Component = 4,
}

LOOKUP_FLAG_IGNORE_BASE_GLYPHS :: u16(0x0002)
LOOKUP_FLAG_IGNORE_LIGATURES   :: u16(0x0004)
LOOKUP_FLAG_IGNORE_MARKS       :: u16(0x0008)

// new_gdef reads the GDEF header. A table with no glyph class definition
// is accepted (`class_def_off == 0`); `gdef_has_classes` tells them apart.
new_gdef :: proc(data: []u8) -> (g: Gdef, err: Error) {
	r := Reader{data = data}
	major := read_u16(&r) or_return
	minor := read_u16(&r) or_return
	if major != 1 {
		err = .Unsupported_Format
		return
	}
	g.data            = data
	g.class_def_off   = read_u16(&r) or_return
	_                 = read_u16(&r) or_return // attachList
	_                 = read_u16(&r) or_return // ligCaretList
	g.mark_attach_off = read_u16(&r) or_return
	if minor >= 2 { g.mark_sets_off = read_u16(&r) or_return }
	if int(g.class_def_off)   >= len(data) { g.class_def_off = 0 }
	if int(g.mark_attach_off) >= len(data) { g.mark_attach_off = 0 }
	if int(g.mark_sets_off)   >= len(data) { g.mark_sets_off = 0 }
	return
}

gdef_has_classes :: proc(g: ^Gdef) -> bool {
	return g != nil && g.class_def_off != 0
}

// gdef_glyph_class returns `gid`'s class, or .None when the glyph is not
// classified, the table has no class definitions, or the data is malformed.
gdef_glyph_class :: proc(g: ^Gdef, gid: Glyph_ID) -> Gdef_Class {
	if !gdef_has_classes(g) { return .None }
	c := class_def_lookup(g.data, u32(g.class_def_off), gid)
	if c < 1 || c > 4 { return .None }
	return Gdef_Class(c)
}

// gdef_lookup_skips: does a lookup with this flag (and mark filtering set)
// look straight through the glyph? Bases, ligatures and marks can each be
// ignored wholesale; otherwise a mark is seen only if it is in the
// lookup's filtering set, or of its mark attachment type, when it names one.
gdef_lookup_skips :: proc(g: ^Gdef, gid: Glyph_ID, class: Gdef_Class, flag: u16, filter_set: u16) -> bool {
	#partial switch class {
	case .Base:     return flag & LOOKUP_FLAG_IGNORE_BASE_GLYPHS != 0
	case .Ligature: return flag & LOOKUP_FLAG_IGNORE_LIGATURES != 0
	case .Mark:
		if flag & LOOKUP_FLAG_IGNORE_MARKS != 0 { return true }
		if flag & LOOKUP_FLAG_USE_MARK_FILTERING_SET != 0 { return !gdef_mark_set_covers(g, filter_set, gid) }
		if type := flag >> 8; type != 0 {
			if g == nil || g.mark_attach_off == 0 { return true }
			return class_def_lookup(g.data, u32(g.mark_attach_off), gid) != int(type)
		}
	}
	return false
}

// gdef_mark_set_covers reports whether mark glyph set `set` contains `gid`.
// MarkGlyphSets: format u16 (1), count u16, Offset32 coverage[count].
@(private)
gdef_mark_set_covers :: proc(g: ^Gdef, set: u16, gid: Glyph_ID) -> bool {
	if g == nil || g.mark_sets_off == 0 { return false }
	base := u32(g.mark_sets_off)
	d := g.data
	if u64(base) + 4 > u64(len(d)) { return false }
	if u16(d[base])<<8 | u16(d[base + 1]) != 1 { return false }
	count := u16(d[base + 2])<<8 | u16(d[base + 3])
	if set >= count { return false }
	p := base + 4 + u32(set) * 4
	if u64(p) + 4 > u64(len(d)) { return false }
	off := u32(d[p])<<24 | u32(d[p + 1])<<16 | u32(d[p + 2])<<8 | u32(d[p + 3])
	if u64(base) + u64(off) >= u64(len(d)) { return false }
	return coverage_index(d, base + off, gid) >= 0
}
