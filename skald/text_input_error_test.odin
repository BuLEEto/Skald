package skald

import "core:testing"

// An invalid `text_input` with an `error` wraps the field + message in a
// column. It must stretch, or a width=0 (flex) field collapses to 0 when the
// error appears; and the message must wrap at the field's effective width.

@(private = "file")
TI_Msg :: distinct int

@(private = "file")
ti_renderer :: proc() -> ^Renderer {
	r := new(Renderer)
	r.cur = new(Window_Target)
	r.scale = 1
	r.text.atlas_w = ATLAS_SIZE
	r.text.atlas_h = ATLAS_SIZE
	text_init_runa(&r.text, r)
	return r
}

@(test)
text_input_error_wrap_stretches :: proc(t: ^testing.T) {
	ws: Widget_Store
	widget_store_init(&ws)
	defer widget_store_destroy(&ws)
	th := theme_dark()
	lb := labels_en()
	input: Input
	msgs: [dynamic]TI_Msg
	defer delete(msgs)
	r := ti_renderer()
	defer {
		if r.text.runa_state != nil { text_runa_free(r.text.runa_state) }
		batch_destroy(&r.batch)
		free(r.cur)
		free(r)
	}

	widget_store_begin_frame(&ws, input)
	ctx := Ctx(TI_Msg){theme = &th, labels = &lb, widgets = &ws, input = &input, msgs = &msgs, renderer = r}

	v, _, _ := _text_input_impl(&ctx, "", placeholder = "p", invalid = true, error = "required")

	stack, ok := v.(View_Stack)
	testing.expect(t, ok, "invalid+error text_input wraps field + message in a stack")
	testing.expect_value(t, stack.cross_align, Cross_Align.Stretch)
}

@(test)
text_input_error_message_wraps_at_field_width :: proc(t: ^testing.T) {
	ws: Widget_Store
	widget_store_init(&ws)
	defer widget_store_destroy(&ws)
	th := theme_dark()
	lb := labels_en()
	input: Input
	msgs: [dynamic]TI_Msg
	defer delete(msgs)
	r := ti_renderer()
	defer {
		if r.text.runa_state != nil { text_runa_free(r.text.runa_state) }
		batch_destroy(&r.batch)
		free(r.cur)
		free(r)
	}
	widget_store_begin_frame(&ws, input)
	ctx := Ctx(TI_Msg){theme = &th, labels = &lb, widgets = &ws, input = &input, msgs = &msgs, renderer = r}
	err_max_w :: proc(v: View) -> f32 { return v.(View_Stack).children[1].(View_Text).max_width }

	// Flex field (width = 0) laid out at 240 px last frame: wrap at 236, not -4.
	id := hash_id("ti-flex")
	ws.states[id] = Widget_State{kind = .Text_Input, last_rect = {0, 0, 240, 32}, last_frame = ws.frame}
	v, _, _ := _text_input_impl(&ctx, "", id = id, invalid = true, error = "a long validation message")
	testing.expect_value(t, err_max_w(v), f32(236))

	// Fixed width still wraps at width - 4.
	v, _, _ = _text_input_impl(&ctx, "", id = hash_id("ti-fixed"), width = 300, invalid = true, error = "x")
	testing.expect_value(t, err_max_w(v), f32(296))
}

// A field that wrapped at a borrowed width asks for one more frame when
// layout gives it a different width (a resize), and stays idle otherwise.
@(test)
wrap_width_change_requests_frame :: proc(t: ^testing.T) {
	ws: Widget_Store
	widget_store_init(&ws)
	defer widget_store_destroy(&ws)
	r := new(Renderer)
	r.cur = new(Window_Target)
	defer { free(r.cur); free(r) }
	r.widgets = &ws
	id := hash_id("ti-resize")

	ws.states[id] = Widget_State{kind = .Text_Input, wrap_w = 400}
	widget_record_rect(r, id, {0, 0, 400, 32})
	testing.expect_value(t, ws.next_frame_deadline_ns, i64(0))

	widget_record_rect(r, id, {0, 0, 860, 32})
	testing.expect_value(t, ws.next_frame_deadline_ns, i64(1))
}

// number_input(steppers = false) is the bare field at the full width; the
// default keeps the − / + buttons around a narrower field.
@(test)
number_input_steppers_flag :: proc(t: ^testing.T) {
	ws: Widget_Store
	widget_store_init(&ws)
	defer widget_store_destroy(&ws)
	th := theme_dark()
	lb := labels_en()
	input: Input
	msgs: [dynamic]TI_Msg
	defer delete(msgs)
	widget_store_begin_frame(&ws, input)
	ctx := Ctx(TI_Msg){theme = &th, labels = &lb, widgets = &ws, input = &input, msgs = &msgs}
	on_change :: proc(v: f64) -> TI_Msg { return TI_Msg(v) }

	bare, is_field := number_input(&ctx, 3, on_change, id = hash_id("n-bare"), width = 140, steppers = false).(View_Text_Input)
	testing.expect(t, is_field, "steppers = false returns the field alone")
	testing.expect_value(t, bare.width, f32(140))

	row, is_row := number_input(&ctx, 3, on_change, id = hash_id("n-step"), width = 140).(View_Stack)
	testing.expect(t, is_row, "default keeps the stepper row")
	testing.expect_value(t, len(row.children), 5)
}

// collapsible(header_bg, header_fg): the band and title take the given
// colours; by default the header has no band and the theme's text colour.
@(test)
collapsible_header_colours :: proc(t: ^testing.T) {
	ws: Widget_Store
	widget_store_init(&ws)
	defer widget_store_destroy(&ws)
	th := theme_dark()
	lb := labels_en()
	input: Input
	msgs: [dynamic]TI_Msg
	defer delete(msgs)
	widget_store_begin_frame(&ws, input)
	ctx := Ctx(TI_Msg){theme = &th, labels = &lb, widgets = &ws, input = &input, msgs = &msgs}
	on_toggle :: proc(v: bool) -> TI_Msg { return 0 }
	header :: proc(v: View) -> (band: Color, title: Color) {
		h := v.(View_Zone).child.(View_Stack)
		return h.bg, h.children[0].(View_Stack).children[2].(View_Text).color
	}
	BAND, INK :: Color{0.1, 0.3, 0.8, 1}, Color{1, 1, 1, 1}

	band, title := header(collapsible(&ctx, "T", false, on_toggle, spacer(0), id = hash_id("c-plain")))
	testing.expect_value(t, band, Color{})
	testing.expect_value(t, title, th.color.fg)

	band, title = header(collapsible(&ctx, "T", false, on_toggle, spacer(0), id = hash_id("c-band"), header_bg = BAND, header_fg = INK))
	testing.expect_value(t, band, BAND)
	testing.expect_value(t, title, INK)
}

// Ctrl+Z undoes, Ctrl+Shift+Z redoes; on a Mac the key is Cmd.
@(test)
text_input_shift_z_redoes :: proc(t: ^testing.T) {
	ws: Widget_Store
	widget_store_init(&ws)
	defer widget_store_destroy(&ws)
	th := theme_dark()
	lb := labels_en()
	input: Input
	msgs: [dynamic]TI_Msg
	defer delete(msgs)

	id := hash_id("ti-redo")
	cmd := Modifier.Super when ODIN_OS == .Darwin else Modifier.Ctrl
	frame :: proc(ws: ^Widget_Store, th: ^Theme, lb: ^Labels, input: ^Input, msgs: ^[dynamic]TI_Msg,
	              id: Widget_ID, value: string) -> string {
		widget_store_begin_frame(ws, input^)
		ctx := Ctx(TI_Msg){theme = th, labels = lb, widgets = ws, input = input, msgs = msgs}
		_, out, _ := _text_input_impl(&ctx, value, id = id, width = 200)
		input^ = {}
		return out
	}

	_ = frame(&ws, &th, &lb, &input, &msgs, id, "")
	ws.focused_id = id
	input.text = "a"
	v := frame(&ws, &th, &lb, &input, &msgs, id, "")
	testing.expect_value(t, v, "a")

	input.keys_pressed = {.Z}; input.modifiers = {cmd}
	v = frame(&ws, &th, &lb, &input, &msgs, id, v)
	testing.expect_value(t, v, "")

	input.keys_pressed = {.Z}; input.modifiers = {cmd, .Shift}
	v = frame(&ws, &th, &lb, &input, &msgs, id, v)
	testing.expect_value(t, v, "a")
}

// The pointer is an I-beam over a text field, not over a disabled one.
@(test)
text_input_asks_for_the_text_cursor :: proc(t: ^testing.T) {
	ws: Widget_Store
	widget_store_init(&ws)
	defer widget_store_destroy(&ws)
	th := theme_dark()
	lb := labels_en()
	input := Input{mouse_pos = {50, 16}}
	msgs: [dynamic]TI_Msg
	defer delete(msgs)

	id := hash_id("ti-cursor")
	for disabled in ([]bool{false, true}) {
		widget_store_begin_frame(&ws, input)
		ws.states[id] = Widget_State{kind = .Text_Input, last_rect = {0, 0, 200, 32}, last_frame = ws.frame}
		ctx := Ctx(TI_Msg){theme = &th, labels = &lb, widgets = &ws, input = &input, msgs = &msgs}
		_, _, _ = _text_input_impl(&ctx, "abc", id = id, width = 200, disabled = disabled)
		testing.expect_value(t, ws.wants_cursor, Cursor_Shape.Default if disabled else Cursor_Shape.Text)
	}
}
