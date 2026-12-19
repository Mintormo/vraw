module main

import math
import os
import i18n
import vgui

// В сетке ListBox остаётся владельцем выделения. На холсте рисуем только
// видимые миниатюры и подписи из тех же ячеек, что и в ленте.
const grid_width = f32(148)
const grid_share = f32(0.44)
const grid_scrollbar = f32(12)

struct PhotoGrid {
mut:
	other_share f32 // доля сплиттера в другом режиме, отдельно для сетки и ленты
	view_w      f32
	canvas      &vgui.Canvas   = unsafe { nil }
	toggle      &vgui.Button   = unsafe { nil }
	menu        &vgui.MenuItem = unsafe { nil }
	single      bool // боковая лента использует тот же холст в один столбец
	cols        int
	width       f32
	height      f32
	view_h      f32
	scroll      f32
	anchor      int = -1
	drag        bool
	grab        f32
}

fn (mut g PhotoGrid) resize(w f32, h f32) {
	g.view_w = w
	space := math.max(f32(1), w - grid_scrollbar)
	g.cols = if g.single { 1 } else { math.max(1, int(space / grid_width)) }
	g.width = space / g.cols
	g.height = (g.width - 16) * 2 / 3 + strip_name_h + 22
	g.view_h = h
}

fn (g &PhotoGrid) limit(n int) f32 {
	return math.max(f32(0), ((n + g.cols - 1) / g.cols) * g.height - g.view_h)
}

fn (g &PhotoGrid) window() (int, int) {
	return int(g.scroll / g.height) * g.cols, (int(g.view_h / g.height) + 2) * g.cols
}

fn (mut g PhotoGrid) reveal(row int, n int) {
	if g.cols == 0 { return }
	y := (row / g.cols) * g.height
	if row < 0 {
		g.scroll = 0
	} else if y < g.scroll {
		g.scroll = y
	} else if y + g.height > g.scroll + g.view_h {
		g.scroll = y + g.height - g.view_h
	}
	g.scroll = clampf(g.scroll, 0, g.limit(n))
}

fn (g &PhotoGrid) hit(x f32, y f32, n int) int {
	if x < 0 || y < 0 || y >= g.view_h || x >= g.width * g.cols { return -1 }
	row := int((y + g.scroll) / g.height) * g.cols + int(x / g.width)
	return if row < n { row } else { -1 }
}

fn sync_grid_controls(mut st State) {
	if isnil(st.grid.toggle) { return }
	mut b := st.grid.toggle
	b.icon_name = if st.settings.strip_grid { 'gallery-horizontal' } else { 'layout-grid' }
	b.tooltip = if st.settings.strip_grid {
		i18n.tr('Лента кадров')
	} else {
		i18n.tr('Сетка')
	}
	if !isnil(st.grid.menu) {
		mut menu := st.grid.menu
		menu.checked = st.settings.strip_grid
	}
}

// Сетка и вертикальная лента рисуются на общем холсте.
fn grid_canvas_visible(st &State) bool {
	return (st.settings.strip_grid || st.settings.side_strip()) && strip_on(st) && st.strip_open && st.frames.len > 0
}

fn set_photo_grid(mut st State, active bool) {
	if active == st.settings.strip_grid { return }
	mut sp := st.vsplit
	next_share := st.grid.other_share
	st.grid.other_share = strip_share(st)
	sp.set_ratio(if st.settings.strip_top { next_share } else { 1 - next_share })
	st.settings.strip_grid = active
	st.grid.drag = false
	st.grid.anchor = st.strip.selected
	st.settings.strip_open = true
	st.strip_open = true
	st.settings.no_strip = false
	save_settings(st.settings)
	layout_strip(mut st)
	sync_settings_ui(mut st)
	if !grid_canvas_visible(st) {
		center_strip_row(mut st, st.strip.selected)
		strip_thumbs(mut st)
	}
}

fn grid_select(mut st State, row int, ctrl bool, shift bool, reveal bool) {
	if row < 0 || row >= st.shown.len { return }
	mut strip := st.strip
	if shift && st.grid.anchor >= 0 && st.grid.anchor < st.shown.len {
		step := if row < st.grid.anchor { -1 } else { 1 }
		mut rows := []int{}
		for i := st.grid.anchor; i != row; i += step { rows << i }
		rows << row
		strip.set_selection(rows)
	} else if ctrl {
		mut rows := strip.get_selection()
		at := rows.index(row)
		if at >= 0 { rows.delete(at) } else { rows << row }
		strip.set_selection(rows)
		st.grid.anchor = strip.selected
	} else {
		strip.set_selected(row)
		st.grid.anchor = row
	}
	if reveal {
		st.grid.reveal(row, st.shown.len)
		strip_thumbs(mut st)
	}
	strip.on_select(strip.selected, '')
}

fn grid_move(mut st State, key int, shift bool) bool {
	n := st.shown.len
	if n == 0 { return false }
	cur := st.strip.selected
	to := match key {
		vgui.sdl_k_home { 0 }
		vgui.sdl_k_end { n - 1 }
		vgui.sdl_k_up { cur - st.grid.cols }
		vgui.sdl_k_down { cur + st.grid.cols }
		vgui.sdl_k_left { cur - 1 }
		vgui.sdl_k_right { cur + 1 }
		else { return false }
	}
	grid_select(mut st, if to < 0 || (cur < 0 && key != vgui.sdl_k_end) {
		0
	} else if to >= n {
		n - 1
	} else {
		to
	}, false, shift, true)
	return true
}

fn (g &PhotoGrid) thumb(n int) (f32, f32) {
	limit := g.limit(n)
	h := math.max(f32(24), g.view_h * g.view_h / (limit + g.view_h))
	return if limit > 0 { g.scroll / limit * (g.view_h - h) } else { f32(0) }, h
}

fn grid_input(mut st State, ev &vgui.CanvasInputEvent) {
	mut g := &st.grid
	if !grid_canvas_visible(st) || g.cols == 0 { return }
	n := st.shown.len
	x := ev.fx * g.canvas.bounds.w
	y := ev.fy * g.view_h
	if ev.kind in [.hover, .enter, .leave] {
		i := frame_of_row(st, g.hit(x, y, n))
		g.canvas.tooltip = if ev.kind != .leave && i >= 0 { st.frames[i].cell.tooltip } else { '' }
		return
	}
	mut offset := g.scroll
	if ev.kind == .wheel {
		offset -= ev.wheel_y * g.height / 2
	} else if ev.kind == .pointer_up {
		g.drag = false
		return
	} else if ev.kind == .pointer_down && ev.button == 1 && x < g.cols * g.width {
		row := g.hit(x, y, n)
		if ev.clicks == 2 {
			st.goto_frame(frame_of_row(st, row))
		} else {
			grid_select(mut st, row, ev.ctrl, ev.shift, false)
		}
		return
	} else if (ev.kind == .pointer_down && ev.button == 1) || (ev.kind == .pointer_move && g.drag) {
		top, h := g.thumb(n)
		if h >= g.view_h { return }
		if ev.kind == .pointer_down {
			g.drag = true
			g.grab = if y >= top && y <= top + h { y - top } else { h / 2 }
		}
		offset = (y - g.grab) * g.limit(n) / (g.view_h - h)
	} else {
		return
	}
	g.canvas.tooltip = ''
	g.scroll = clampf(offset, 0, g.limit(n))
	strip_thumbs(mut st)
}

// Сокращаем середину имени, чтобы остались видны номер кадра и расширение.
// Ширину измеряем тем же шрифтом, которым Label рисует текущую подпись.
fn grid_caption(mut ctx vgui.RenderContext, name &vgui.Label) string {
	width := name.bounds.w - 2 * name.pad
	font := ctx.get_font(name.font_style, name.font_size)
	if ctx.measure_text_with_font(name.text, font).x <= width {
		return name.text
	}
	ext := os.file_ext(name.text)
	base := name.text[..name.text.len - ext.len].runes()
	mut best := '…' + ext
	mut lo := 1
	mut hi := base.len - 1
	for lo <= hi {
		keep := (lo + hi) / 2
		part := base[..(keep + 1) / 2].string() + '…' + base[base.len - keep / 2..].string() + ext
		if ctx.measure_text_with_font(part, font).x <= width {
			best = part
			lo = keep + 1
		} else {
			hi = keep - 1
		}
	}
	return best
}

fn draw_photo_grid(mut st State, mut ctx vgui.RenderContext) {
	mut g := &st.grid
	b := g.canvas.bounds
	if b.w <= grid_scrollbar || b.h <= 0 { return }
	single := !st.settings.strip_grid
	if g.cols == 0 || g.view_h != b.h || g.view_w != b.w || g.single != single {
		g.single = single
		g.resize(b.w, b.h)
		g.reveal(st.strip.selected, st.shown.len)
		strip_thumbs(mut st)
	}
	ctx.fill_rect(b, st.pal.viewer)
	first, vis := g.window()
	for row in first .. first + vis {
		if row >= st.shown.len { break }
		f := st.frames[st.shown[row]]
		x := b.x + (row % g.cols) * g.width
		y := b.y + (row / g.cols) * g.height - g.scroll
		if y >= b.y + b.h { break }
		selected := st.strip.is_row_selected(row)
		if selected {
			ctx.fill_rounded_rect(vgui.Rect{x + 2, y + 2, g.width - 4, g.height - 4}, ctx.theme.eff_lb_row_selected(), 5)
		}
		mut cv := f.cv
		cv.bounds = vgui.Rect{x + 8, y + 8, g.width - 16, g.height - strip_name_h - 22}
		cv.draw(mut ctx)
		mut name := f.name
		name.bounds = vgui.Rect{x + 6, y + g.height - strip_name_h - 8, g.width - 12, strip_name_h}
		full := name.text
		name.text = grid_caption(mut ctx, name)
		color := name.color
		if selected { name.color = ctx.theme.eff_lb_row_sel_text() }
		name.draw(mut ctx)
		name.color = color
		name.text = full
	}
	if g.limit(st.shown.len) > 0 {
		top, h := g.thumb(st.shown.len)
		ctx.fill_rounded_rect(vgui.Rect{b.x + b.w - 8, b.y + top, 7, h}, ctx.theme.scrollbar_thumb, 3)
	}
}

fn build_photo_grid(mut st State, mut win vgui.Window) {
	mut cv := vgui.canvas(1, 1)
	cv.stretch = true
	cv.take_keys = false
	cv.set_pan_buttons(0)
	cv.set_wheel_zoom(false)
	cv.on_overlay = fn [mut st] (mut ctx vgui.RenderContext) {
		draw_photo_grid(mut st, mut ctx)
	}
	cv.on_input = fn [mut st] (ev &vgui.CanvasInputEvent) {
		grid_input(mut st, ev)
	}
	st.grid.canvas = cv
	mut b := icon_button('layout-grid', i18n.tr('Сетка'))
	b.on_click = fn [mut st] () {
		set_photo_grid(mut st, !st.settings.strip_grid)
	}
	st.grid.toggle = b
	win.add_event_filter(fn [mut st, cv] (ev &vgui.GuiEvent) bool {
		if ev.typ != .key_down || !cv.focused || !grid_canvas_visible(st) || ev.ctrl() || ev.alt() {
			return false
		}
		if ev.keycode == vgui.sdl_k_return {
			st.goto_frame(frame_of_row(st, st.strip.selected))
			return true
		}
		return grid_move(mut st, ev.keycode, ev.shift())
	})
}
