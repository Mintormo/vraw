module main

import math
import vgui
import pipeline

// События через настоящее окно vgui, включая захват за краем холста.
fn test_curve_pick_gesture() {
	mut t := vgui.new_test_ui(width: 860, height: 480)!
	defer { t.close() }
	mut cv := vgui.canvas(96, 96)
	mut hist := vgui.canvas(256, 100)
	mut st := &State{
		cv:     cv
		edit:   neutral_edit()
		gw:     96
		gh:     96
		linear: [u16(1)]
		glin:   []u16{len: 96 * 96 * 3, init: 14000}
	}
	// Привязка Esc и отложенный пересчёт - как в главном окне.
	build_strip(mut st, mut t.app, t.win, fn (_ string) {})
	cv.take_keys = false
	st.fx_post = fn [mut st] () {
		run_deferred_fx(mut st)
	}
	st.tone_fx = fn [mut st, mut cv] () {
		st.fx_pending = false
		pipeline.apply(unsafe { &u16(st.glin.data) }, unsafe { nil }, st.gw * st.gh,
			st.edit.params, mut cv.pixels, 4)
		cv.mark_dirty()
	}
	cv.on_input = fn [mut st] (ev &vgui.CanvasInputEvent) {
		curve_pick_input(mut st, ev)
	}
	mut root := vgui.create_hbox_fill()
	root.add(cv, flex: 1)
	root.add(section(curve_rows(mut st, mut cv, mut hist)), min: 360, max: 360)
	t.add(root)
	start_history(mut st)
	st.tone_fx()
	gray := cv.pixels[0]
	t.click_widget(st.curve_pick_btn)
	assert st.curve_pick && cv.brush_cursor
	x, y := cv.buf_to_screen(48, 48)
	t.press(x, y)
	assert st.curve_ed.points.len == 3
	q := st.curve_ed.points[1]
	assert math.abs(q.x - 0.496) < 0.003 && math.abs(q.x - q.y) < 0.0001
	t.move(x + 80, y - 45)
	// TestUi.move обрабатывает события SDL, очередь app.post забирает pump_events.
	t.app.pump_events()
	assert cv.pixels[0] > gray
	assert st.curve_ed.points[1].x == q.x
	assert st.history.len == 1
	t.frame()
	t.release(x + 80, y - 45)
	assert st.curve_pick && st.history.len == 2
	assert st.history[0].state.curve_pts[0].len == 2
	assert st.hist_pos == 1 && st.history[1].key == 'curve0'
	before := st.edit.clone()
	t.drag(x, y, x, y + 100)
	assert st.edit.curve_pts[0].len == 3
	assert cv.pixels[0] < gray
	assert st.history.len == 3 && st.history[1].state == before
	set_edit(mut st, st.history[1].state)
	assert st.curve_ed.points == before.curve_pts[0]
	t.click_widget(st.curve_btns[1])
	t.click(x, y)
	assert st.edit.curve_pts[1].len == 3
	assert math.abs(st.edit.curve_pts[1][1].x - before.curve_pts[0][1].y) < 0.001
	assert st.edit.curve_pts[0] == before.curve_pts[0]
	prev := st.edit.clone()
	t.press(x, y)
	t.move(x + 340, y - 200)
	assert st.edit.curve_pts[1][1].y == 1
	t.key_sc(vgui.sdl_k_escape, 41, 0)
	t.release(x + 340, y - 200)
	assert st.edit == prev && !cv.brush_cursor && !st.curve_pick
	t.click_widget(st.curve_pick_btn)
	assert st.curve_pick
	set_wb_pick(mut st, true)
	assert !st.curve_pick && st.wb_pick && cv.brush_cursor
	t.click_widget(st.curve_pick_btn)
	assert st.curve_pick && !st.wb_pick
	st.linear.clear()
	sync_curve_pick(mut st)
	assert !st.curve_pick && !st.curve_pick_btn.enabled && !cv.brush_cursor
}

fn test_curve_pick_anchor() {
	mut pts := [vgui.CurvePoint{0, 0}, vgui.CurvePoint{0.6, 0.8}, vgui.CurvePoint{1, 1}]
	assert curve_anchor(mut pts, 0.004)? == 0
	assert curve_anchor(mut pts, 0.992)? == 2
	assert curve_anchor(mut pts, 0.594)? == 1
	assert pts.len == 3
	y := vgui.curve_eval(pts, 0.3)
	assert curve_anchor(mut pts, 0.3)? == 1
	assert pts[1].y == y
	for i in 1 .. 13 {
		curve_anchor(mut pts, f32(i) * 0.02)?
	}
	assert pts.len == 16
	assert curve_anchor(mut pts, 0.9) == none
	assert curve_anchor(mut pts, 0.6)? == 14
}

// Контраст профиля и экспозиция маски предшествуют кривым, контраст
// фильтра, Ч/Б и насыщенность - после. Сравнение с обычной проявкой.
fn test_curve_pick_tone_stage() {
	w, h := 12, 12
	src := []u16{len: w * h * 3, init: u16(2500 + (index % 3) * 5000)}
	region := pipeline.Region{0, 0, 1, 1}.expand(curve_pick_r, w, h)
	assert region == pipeline.Region{0, 0, 5, 5}
	mut params := pipeline.Params{
		exposure: 0.25
		contrast: 0.1
		style:    pipeline.Style{ contrast: 0.2 }
		lmap:     pipeline.mask_map(pipeline.Geom{}, w, h, true, w, h)
		masks:    [pipeline.Mask{ kind: .linear, ay: 0.4, by: 0.75, exposure: 1 }]
		curve:    []f32{len: 256, init: f32(index) * 0.9}
	}
	mut out := []u8{len: w * h * 6}
	pipeline.apply(unsafe { &u16(src.data) }, unsafe { nil }, w * h, params, mut out, pipeline.stride16)
	mut expected := [3]f32{}
	for c in 0 .. 3 {
		expected[c] = unsafe { f32((&u16(out.data))[c]) / 65535 }
	}
	params.masks[0].contrast = 100
	params.bw = true
	params.tc_rgb = []f32{len: 256, init: f32(index) * 0.5}
	params.tc_r = []f32{len: 256}
	luma := pipeline.curve_input(src, [], &pipeline.HazeMap{}, w, h, region, params, 0)?
	assert math.abs(luma - (0.2126 * expected[0] + 0.7152 * expected[1] + 0.0722 * expected[2])) < 0.0001
	for c in 0 .. 3 {
		v := pipeline.curve_input(src, [], &pipeline.HazeMap{}, w, h, region, params, c + 1)?
		assert math.abs(v - expected[c] * 0.5) < 0.0001
	}
	lower := pipeline.curve_input(src, [], &pipeline.HazeMap{}, w, h, pipeline.Region{11, 11, 1, 1}, params, 0)?
	assert lower < luma
	assert params.masks[0].contrast == 100
}
