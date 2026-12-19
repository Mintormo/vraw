module main

import vgui

fn test_grid_geometry() {
	mut g := PhotoGrid{}
	g.resize(612, 300)
	assert g.cols == 4
	assert g.hit(151, 10, 7) == 1
	assert g.hit(599, g.height + 5, 7) == -1
	assert g.hit(604, 5, 7) == -1
	g.reveal(40, 41)
	assert g.scroll == g.limit(41)
	assert g.hit(50, 299, 41) == 40
	g.reveal(-1, 0)
	assert g.scroll == 0
	assert g.hit(10, 10, 0) == -1
	g.resize(100, 120)
	assert g.cols == 1
	assert settings_from(Settings{ strip_grid: true }).strip_grid
}

fn test_grid_selection_and_scroll() ! {
	mut t := vgui.new_test_ui(width: 830, height: 650, theme: vgui.dark_theme())!
	defer { t.close() }
	mut st := &State{}
	st.pal = make_palette(vgui.dark_theme())
	st.viewer = vgui.create_vbox_fill()
	st.view_area = vgui.create_vbox_fill()
	st.strip_box = vgui.create_vbox_fill()
	st.vsplit = vgui.splitter_vertical()
	st.vsplit.ratio = 0.5
	st.grid.other_share = grid_share
	build_strip(mut st, mut t.app, t.win, fn (path string) {})
	st.settings.strip_grid = true
	st.frame_idx = 0
	st.goto_frame = fn [mut st] (idx int) {
		st.frame_idx = idx
	}
	for i in 0 .. 44 {
		sc := strip_cell(mut st, i)
		mut label := sc.name
		label.text = 'IMG_${i}.CR3'
		st.frames << Frame{ path: sc.name.text, cv: sc.cv, name: sc.name, cell: sc.cell, head: true, thumb: -1 }
	}
	apply_filter(mut st)
	layout_strip(mut st)
	t.add(st.viewer)
	b := st.grid.canvas.bounds
	assert b.y > 200 && b.h > 0
	assert st.grid.cols == 5
	// Длинная подпись не закрашивает промежуток между соседними ячейками.
	mut caption := st.frames[1].name
	full := 'Fujifilm X-T5 - длинное имя снимка в высоком разрешении 012345.RAF'
	caption.text = full
	t.redraw()
	assert caption.text == full
	short := grid_caption(mut t.win.ctx, caption)
	assert short.starts_with('Fu') && short.contains('…') && short.ends_with('45.RAF')
	font := t.win.ctx.get_font(caption.font_style, caption.font_size)
	assert t.win.ctx.measure_text_with_font(short, font).x <= caption.bounds.w - 2 * caption.pad
	pixels := t.capture()
	for y in int(caption.bounds.y) .. int(caption.bounds.y + caption.bounds.h) {
		assert pixels.px(int(b.x + 2 * st.grid.width), y) == st.pal.viewer
	}
	t.click(b.x + st.grid.width + 10, b.y + 20)
	assert strip_selection(st) == [1]
	t.click_mods(b.x + 3 * st.grid.width + 10, b.y + 20, vgui.sdl_kmod_shift)
	assert strip_selection(st) == [1, 2, 3]
	t.click_mods(b.x + 2 * st.grid.width + 10, b.y + 20, vgui.sdl_kmod_ctrl)
	assert strip_selection(st) == [1, 3]
	t.key(vgui.sdl_k_down, 0)
	assert strip_selection(st) == [8]
	t.key(vgui.sdl_k_return, 0)
	assert st.frame_idx == 8
	t.dbl_click(b.x + 10, b.y + 20)
	assert st.frame_idx == 0
	assert grid_canvas_visible(st)
	t.wheel(b.x + 50, b.y + 20, -3)
	assert st.grid.scroll > 0
	t.key(vgui.sdl_k_end, 0)
	assert strip_selection(st) == [43]
	assert st.grid.scroll == st.grid.limit(44)
	t.redraw()
	t.click_widget(st.grid.toggle)
	t.redraw()
	assert !st.settings.strip_grid
	assert strip_selection(st) == [43]
	assert st.strip.bounds.h > 0
	t.click_widget(st.grid.toggle)
	t.redraw()
	assert st.settings.strip_grid
	assert strip_selection(st) == [43]
	st.frames[5].mark = Mark{3, 1}
	set_filter(mut st, 'picked')
	t.redraw()
	assert st.grid.scroll == 0
	t.click(b.x + 10, b.y + 20)
	assert strip_selection(st) == [5]
	t.click_widget(st.grid.toggle)
	assert st.filter == 'picked'
	assert strip_selection(st) == [5]

	// Боковая лента остаётся одноколоночной даже при большой ширине.
	set_filter(mut st, 'all')
	set_strip_position(mut st, 2)
	t.redraw()
	assert st.grid.canvas.bounds.x < 30
	assert st.grid.cols == 1
	assert st.grid.canvas.bounds.h > 400
	t.click(st.grid.canvas.bounds.x + 30, st.grid.canvas.bounds.y + 20)
	t.key(vgui.sdl_k_down, 0)
	assert strip_selection(st) == [1]
	t.wheel(st.grid.canvas.bounds.x + 30, st.grid.canvas.bounds.y + 20, -3)
	assert st.grid.scroll > 0
	set_strip_position(mut st, 3)
	t.redraw()
	assert st.grid.canvas.bounds.x > 500
	assert strip_selection(st) == [1]
	t.click_widget(st.grid.toggle)
	t.redraw()
	assert st.grid.cols == 2
	assert strip_selection(st) == [1]
	t.click_widget(st.strip_toggle)
	t.redraw()
	assert !st.strip_open
	assert st.strip_toggle.bounds.x > 700
	t.click_widget(st.strip_toggle)
	t.redraw()
	assert st.strip_open && st.grid.cols == 2
	set_strip_position(mut st, 1)
	t.redraw()
	assert st.grid.canvas.bounds.y < 100
	t.click_widget(st.grid.toggle)
	t.redraw()
	assert st.strip.bounds.y < 100
	assert strip_selection(st) == [1]
}
