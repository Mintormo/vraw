module pipeline

// Брекетинг: накопитель хранит RGB в единицах опорного кадра, включая
// значения выше белого. Сначала опорный, затем остальные от тёмного
// к светлому. Округление только один раз перед записью Linear DNG.
import math

pub fn bracket_start(mut rgb []f32, anchor &u16) {
	unsafe {
		for i in 0 .. rgb.len {
			rgb[i] = f32(anchor[i])
		}
	}
}

// Вес согласия двух снимков. Сравнение в общей шкале с обрезкой до
// клипа более светлой экспозиции: рисунок окна в коротком кадре не
// считаем движением только потому, что в длинном окно выбито в белое.
// Вне клипа сравниваем и цвет. При большом расхождении остаётся опора.
@[inline]
fn motion_weight(a f32, b f32, diff f32, gain f32) f32 {
	limit := 55000 * math.min(f32(1), gain)
	delta := if math.max(a, b) >= limit {
		math.abs(math.min(a, limit) - math.min(b, limit))
	} else {
		diff
	}
	noise := 300 * math.max(f32(1), gain)
	tol := 0.16 * math.min(limit, math.max(a, b)) + math.min(limit * 0.1, noise)
	return 1 - smoothstep(tol, 2 * tol, delta)
}

// Один вес на все каналы, чтобы сохранить оттенок. Более тёмная
// экспозиция нужна только в светах опоры, более светлая - до её
// собственного клипа. Одинаковые экспозиции усредняем.
@[inline]
fn bracket_pixel(mut rgb []f32, i int, anchor &u16, r f32, g f32, b f32, gain f32, darkest bool, repeat_weight f32) {
	unsafe {
		ar := f32(anchor[i])
		ag := f32(anchor[i + 1])
		ab := f32(anchor[i + 2])
		ap := math.max(ar, math.max(ag, ab))
		bp := math.max(r, math.max(g, b))
		mut weight := if darkest { f32(1) } else { 1 - smoothstep(40000, 60000, bp) }
		if gain > 1 {
			weight *= smoothstep(36000, 56000, ap)
		}
		// Дубль опоры не должен затирать восстановленные короткой
		// выдержкой света, даже если на нём объект успел сместиться.
		if gain == 1 { weight *= 1 - smoothstep(36000, 56000, ap) }
		if weight == 0 { return }
		diff := math.max(math.abs(ar - r * gain), math.max(math.abs(ag - g * gain), math.abs(ab - b * gain)))
		weight *= repeat_weight * motion_weight(ap, bp * gain, diff, gain)
		rgb[i] += weight * (r * gain - rgb[i])
		rgb[i + 1] += weight * (g * gain - rgb[i + 1])
		rgb[i + 2] += weight * (b * gain - rgb[i + 2])
	}
}

// Вне пересечения оставляем имеющиеся пиксели. Для нулевого сдвига
// берём исходный отсчёт без интерполяции, включая края кадра.
pub fn bracket_add(mut rgb []f32, anchor &u16, src &u16, w int, h int, pose BracketPose, gain f32, darkest bool, repeat_weight f32) {
	c := f32(math.cos(pose.angle))
	s := f32(math.sin(pose.angle))
	cx := f32(w - 1) * 0.5
	cy := f32(h - 1) * 0.5
	unsafe {
		for y in 0 .. h {
			x0 := cx + pose.dx - c * cx - s * (f32(y) - cy)
			y0 := cy + pose.dy - s * cx + c * (f32(y) - cy)
			for x in 0 .. w {
				i := 3 * (y * w + x)
				if pose == BracketPose{} {
					bracket_pixel(mut rgb, i, anchor, src[i], src[i + 1], src[i + 2], gain, darkest, repeat_weight)
					continue
				}
				u := x0 + c * f32(x)
				v := y0 + s * f32(x)
				if u < 0 || v < 0 || u >= w - 1 || v >= h - 1 { continue }
				j := 3 * (int(v) * w + int(u))
				fx := u - f32(int(u))
				fy := v - f32(int(v))
				mut pixel := [3]f32{}
				for ch in 0 .. 3 {
					k := j + ch
					l := k + 3 * w
					pixel[ch] = (src[k] * (1 - fx) + src[k + 3] * fx) * (1 - fy) + (src[l] * (1 - fx) + src[l + 3] * fx) * fy
				}
				bracket_pixel(mut rgb, i, anchor, pixel[0], pixel[1], pixel[2], gain, darkest, repeat_weight)
			}
		}
	}
}

// Линейное масштабирование до белого самой короткой выдержки.
// В DNG остаётся весь диапазон, сжатие светов - только в JPEG превью.
pub fn bracket_finish(rgb []f32, mut dst []u16, headroom f32) {
	for i, v in rgb {
		dst[i] = u16(math.min(f32(65535), v / headroom + 0.5))
	}
}

// Логарифмическая кривая для показа JPEG. В vraw она служит образцом
// профиля «Как JPEG камеры». Меняем яркость, сохраняя отношение каналов.
pub fn bracket_preview(rgb []u16, headroom f32) []u8 {
	mut out := []u8{len: rgb.len}
	k := f64(headroom) * 6
	den := math.log(1 + k)
	for i := 0; i < rgb.len; i += 3 {
		peak := math.max(rgb[i], math.max(rgb[i + 1], rgb[i + 2]))
		if peak == 0 { continue }
		scale := math.log(1 + k * f64(peak) / 65535) / (den * f64(peak))
		for ch in 0 .. 3 {
			out[i + ch] = u8(255 * math.pow(rgb[i + ch] * scale, 1.0 / 2.2) + 0.5)
		}
	}
	return out
}
