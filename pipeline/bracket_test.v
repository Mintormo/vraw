module pipeline

import math

fn test_bracket_shadows_and_highlights() {
	short := [u16(0), 0, 0, 24000, 12000, 6000, 48000, 24000, 12000, 65535, 65535, 65535]
	mid := [u16(2), 5, 6, 65535, 48000, 24000, 65535, 65535, 48000, 65535, 65535, 65535]
	long := [u16(64), 96, 128, 65535, 65535, 65535, 65535, 65535, 65535, 65535, 65535, 65535]
	mut rgb := []f32{len: short.len}
	bracket_start(mut rgb, &mid[0])
	bracket_add(mut rgb, &mid[0], &short[0], 4, 1, BracketPose{}, 4, true, 1)
	bracket_add(mut rgb, &mid[0], &long[0], 4, 1, BracketPose{}, 0.25, false, 1)
	assert rgb[3] == 96000 && rgb[4] == 48000
	mut out := []u16{len: short.len}
	bracket_finish(rgb, mut out, 4)
	assert out[..3] == [u16(4), 6, 8]
	assert out[3..] == short[3..]
}

fn test_bracket_motion_and_edges() {
	a := [u16(2000), 2000, 2000, 5000, 5000, 5000, 4000, 4000, 4000]
	b := [u16(40000), 40000, 40000, 10000, 10000, 10000, 2000, 2000, 2000]
	mut rgb := []f32{len: a.len}
	bracket_start(mut rgb, &a[0])
	bracket_add(mut rgb, &a[0], &b[0], 3, 1, BracketPose{}, 0.5, false, 1)
	assert rgb[0] == 2000 && rgb[3] == 5000 && rgb[6] == 4000
	bracket_add(mut rgb, &a[0], &b[0], 3, 1, BracketPose{ dx: 1 }, 0.5, false, 1)
	assert rgb[6] == 4000
}

// Несимметричный узор, другая экспозиция, сдвиг и поворот камеры.
fn test_bracket_alignment() {
	w := 384
	h := 256
	mut a := []u16{len: w * h * 3}
	mut b := []u16{len: a.len}
	for y in 0 .. h {
		for x in 0 .. w {
			for j in 0 .. 2 {
				u := if j == 0 { x } else { int(math.round(x - 9 + 0.024 * (y + 6 - h / 2))) }
				v := if j == 0 { y } else { int(math.round(y + 6 - 0.024 * (x - 9 - w / 2))) }
				val := u16(8000 + 5500 * math.sin(0.13 * u + 0.04 * v) + 1500 * math.cos(0.11 * v - 0.062 * u) + 800 * math.sin(0.23 * v))
				for c in 0 .. 3 {
					i := 3 * (y * w + x) + c
					if j == 0 { a[i] = val } else { b[i] = val * 2 }
				}
			}
		}
	}
	ap := unsafe { &u16(a.data) }
	bp := unsafe { &u16(b.data) }
	p := bracket_align(ap, bp, w, h, 0.5) or { panic('alignment') }
	assert math.abs(p.dx - 9) < 0.6 && math.abs(p.dy + 6) < 0.6, p.str()
	assert math.abs(p.angle - 0.024) < 0.005
	assert bracket_align(ap, ap, w, h, 1)? == BracketPose{}
}

// Полупиксельный сдвиг: в пересечении линейная интерполяция,
// за краем без пары остаётся отсчёт опоры. Дубль с тем же временем
// уменьшает шум и не перезаписывает детали восстановленных светов.
fn test_bracket_subpixel_and_repeat() {
	a := [u16(60000), 60000, 60000, 60000, 60000, 60000, 5000, 5000, 5000, 5000, 5000, 5000]
	b := [u16(20000), 20000, 20000, 30000, 30000, 30000, 20000, 20000, 20000, 30000, 30000, 30000]
	c := [u16(45000), 45000, 45000, 60000, 60000, 60000, 5200, 5200, 5200, 4800, 4800, 4800]
	mut rgb := []f32{len: a.len}
	bracket_start(mut rgb, &a[0])
	bracket_add(mut rgb, &a[0], &b[0], 2, 2, BracketPose{ dx: 0.5 }, 4, true, 1)
	assert rgb[0] == 100000 && rgb[3] == 60000
	bracket_add(mut rgb, &a[0], &c[0], 2, 2, BracketPose{}, 1, false, 0.5)
	assert rgb[0] == 100000 && rgb[6] == 5100 && rgb[9] == 4900
}
