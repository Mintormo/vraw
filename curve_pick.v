module main

// Пипетка кривых. Тон выбирается один раз при нажатии, дальше важна
// только вертикаль в экранных координатах, при любом масштабе снимка.
import math
import vgui
import pipeline
import i18n

const curve_pick_r = 4
// Те же ограничения, что у vgui.CurveEditor.insert_point.
const curve_min_gap = f32(0.01)
const curve_max_points = 16

struct CurveDrag {
	idx    int = -1
	sy     f32
	y      f32
	before []vgui.CurvePoint
}

// Близкую точку, в том числе чёрную или белую, можно подхватить снова.
// Новая точка ложится на сплайн, даже если кривая уже не диагональная.
fn curve_anchor(mut pts []vgui.CurvePoint, x f32) ?int {
	mut idx := 0
	for idx < pts.len && pts[idx].x < x {
		idx++
	}
	mut nearest := idx
	if idx > 0 && (idx == pts.len || x - pts[idx - 1].x < pts[idx].x - x) {
		nearest--
	}
	if nearest < pts.len && math.abs(pts[nearest].x - x) < curve_min_gap {
		return nearest
	}
	if pts.len >= curve_max_points {
		return none
	}
	y := vgui.curve_eval(pts, x)
	pts.insert(idx, vgui.CurvePoint{x, y})
	return idx
}

// Без превью или при показе служебной карты и JPEG правка не видна.
fn sync_curve_pick(mut st State) {
	enabled := st.linear.len > 0 && !st.dust_show && !st.haze_show && !st.sharp_show && !jpeg_active(st)
	if !isnil(st.curve_pick_btn) {
		mut b := st.curve_pick_btn
		b.enabled = enabled
	}
	if !enabled {
		set_curve_pick(mut st, false)
	}
}

fn set_curve_pick(mut st State, on bool) {
	if st.curve_pick == on || (on && (st.linear.len == 0 || st.suppress)) {
		return
	}
	if on {
		if st.crop_mode {
			set_crop_mode(mut st, false)
		}
		if st.spot_mode {
			set_spot_mode(mut st, false)
		}
		if st.mask_sel >= 0 {
			select_mask(mut st, -1)
		}
		if st.wb_pick {
			set_wb_pick(mut st, false)
		}
		if st.pc_pick {
			set_pc_pick(mut st, false)
		}
		st.click_down = false
	}
	st.curve_pick = on
	if !isnil(st.curve_pick_btn) {
		mut b := st.curve_pick_btn
		b.style = if on { vgui.ButtonStyle.accent } else { vgui.ButtonStyle.flat }
	}
	if !isnil(st.cv) {
		mut cv := st.cv
		cv.brush_cursor = on
		cv.brush_radius = curve_pick_r
		cv.brush_min_px = 7
		cv.brush_ring = true
	}
	// Esc до отпускания отменяет весь жест, включая новую точку.
	if !on && st.curve_drag.idx >= 0 {
		st.edit.curve_pts[st.curve_ch] = st.curve_drag.before.clone()
		st.curve_drag = CurveDrag{}
		curves_to_params(mut st)
		sync_curve_editor(mut st)
		if st.linear.len > 0 {
			st.tone_fx()
		}
	}
}

// Весь жест забираем у зума и шторки, в том числе за краем снимка.
// Кольцо на снимке показывает размер пробы, активная точка - в редакторе.
fn curve_pick_input(mut st State, ev &vgui.CanvasInputEvent) bool {
	if !st.curve_pick {
		return false
	}
	ch := st.curve_ch
	mut ed := st.curve_ed
	_, sy := st.cv.buf_to_screen(ev.fx, ev.fy)
	match ev.kind {
		.pointer_down {
			if ev.button != 1 || !ev.in_image || st.ba_hold {
				return true
			}
			r := pipeline.Region{ev.x, ev.y, 1, 1}.expand(curve_pick_r, st.gw, st.gh)
			x := pipeline.curve_input(st.glin, st.gmask, &st.haze, st.gw, st.gh, r,
				view_params(st, st.edit.params), ch) or { return true }
			mut pts := st.edit.curve_pts[ch].clone()
			idx := curve_anchor(mut pts, x) or { return true }
			st.curve_drag = CurveDrag{
				idx:    idx
				sy:     sy
				y:      pts[idx].y
				before: st.edit.curve_pts[ch].clone()
			}
			ed.set_points(pts)
			ed.hovered_pt = idx
			st.edit.curve_pts[ch] = pts.clone()
			curves_to_params(mut st)
		}
		.pointer_move, .pointer_up {
			d := st.curve_drag
			if d.idx < 0 {
				return true
			}
			// Высота графика соответствует полному диапазону тона.
			dy := (d.sy - sy) / math.max(ed.bounds.h, f32(200))
			y := clampf(d.y + dy, 0, 1)
			if y != ed.points[d.idx].y {
				st.edit.curve_pts[ch][d.idx].y = y
				ed.set_points(st.edit.curve_pts[ch])
				ed.hovered_pt = d.idx
				curves_to_params(mut st)
				if ev.kind == .pointer_move {
					defer_fx(mut st, st.tone_fx)
				}
			}
			if ev.kind == .pointer_up {
				st.curve_drag = CurveDrag{}
				ed.hovered_pt = -1
				st.tone_fx()
				record_curve(mut st)
			}
		}
		.hover {
			vgui.set_cursor(vgui.sdl_system_cursor_default)
		}
		else {}
	}
	return true
}

fn record_curve(mut st State) {
	record(mut st, 'curve${st.curve_ch}', i18n.trf('Кривая {0}', '${curve_names[st.curve_ch]}'), false)
}
