module pipeline

// Совмещение брекетинга с рук: сдвиг и поворот вокруг центра кадра.
// Пирамида серых копий позволяет искать большой сдвиг на маленьком
// изображении, на полном разрешении остаётся уточнить доли пикселя.
import math
import bigbuf

pub struct BracketPose {
pub:
	dx    f32
	dy    f32
	angle f32 // радианы
}

// Для обеих экспозиций строим карту в яркости более светлого кадра.
// Ограничение до клипа исключает детали, видимые только в коротком.
// Корень уменьшает влияние ярких участков и проявляет детали в тенях.
fn bracket_gray(src &u16, n int, gain f32) []u8 {
	mut out := bigbuf.new_u8(n)
	k := gain * (255 * 255 / 48000.0)
	unsafe {
		for i in 0 .. n {
			j := 3 * i
			y := (int(src[j]) + 2 * int(src[j + 1]) + src[j + 2]) >> 2
			out[i] = u8(math.sqrtf(math.min(f32(65025), f32(y) * k)))
		}
	}
	return out
}

fn bracket_half(src []u8, w int, h int) []u8 {
	mut out := bigbuf.new_u8((w / 2) * (h / 2))
	for y in 0 .. h / 2 {
		for x in 0 .. w / 2 {
			i := 2 * (y * w + x)
			out[y * (w / 2) + x] = u8((int(src[i]) + src[i + 1] + src[i + w] + src[i + w + 1] + 2) / 4)
		}
	}
	return out
}

// Средняя ошибка на равномерной сетке. Ограничиваем вклад движущихся
// объектов, чтобы они не сдвигали оценку для всего кадра.
fn bracket_error(a []u8, b []u8, w int, h int, pose BracketPose) f32 {
	step := math.max(1, math.max(w, h) / 96)
	c := f32(math.cos(pose.angle))
	s := f32(math.sin(pose.angle))
	cx := f32(w - 1) * 0.5
	cy := f32(h - 1) * 0.5
	mut sum := f32(0)
	mut n := 0
	for y := h / 10; y < h - h / 10; y += step {
		x0 := cx + pose.dx - c * cx - s * (f32(y) - cy)
		y0 := cy + pose.dy - s * cx + c * (f32(y) - cy)
		for x := w / 10; x < w - w / 10; x += step {
			u := x0 + c * f32(x)
			v := y0 + s * f32(x)
			if u < 0 || v < 0 || u >= w - 1 || v >= h - 1 { continue }
			i := int(v) * w + int(u)
			fx := u - f32(int(u))
			fy := v - f32(int(v))
			p := (b[i] * (1 - fx) + b[i + 1] * fx) * (1 - fy) + (b[i + w] * (1 - fx) + b[i + w + 1] * fx) * fy
			sum += math.min(f32(36), math.abs(p - f32(a[y * w + x])))
			n++
		}
	}
	if n == 0 { return 36 }
	return sum / f32(n)
}

fn bracket_search(a []u8, b []u8, w int, h int, start BracketPose, radius int, step f32, turns int, da f32) (BracketPose, f32) {
	mut best := start
	mut cost := bracket_error(a, b, w, h, start)
	for t in -turns .. turns + 1 {
		for y in -radius .. radius + 1 {
			for x in -radius .. radius + 1 {
				p := BracketPose{start.dx + f32(x) * step, start.dy + f32(y) * step, start.angle + f32(t) * da}
				err := bracket_error(a, b, w, h, p)
				if err < cost {
					best = p
					cost = err
				}
			}
		}
	}
	return best, cost
}

fn bracket_level(a []u8, b []u8, w int, h int) BracketPose {
	if math.max(w, h) <= 128 || math.min(w, h) < 32 {
		p, _ := bracket_search(a, b, w, h, BracketPose{}, math.min(10, math.max(w, h) / 12), 1, 3, 0.0174533)
		return p
	}
	mut small_a := bracket_half(a, w, h)
	mut small_b := bracket_half(b, w, h)
	p := bracket_level(small_a, small_b, w / 2, h / 2)
	bigbuf.free(mut small_a)
	bigbuf.free(mut small_b)
	best, _ := bracket_search(a, b, w, h, BracketPose{2 * p.dx, 2 * p.dy, p.angle}, 2, 1, 2, 1.0 / f32(math.max(w, h)))
	return best
}

// bracket_align возвращает преобразование из опорного кадра в src.
// gain приводит src к экспозиции опорного. Слабое улучшение считаем
// шумом: при съёмке со штатива не размываем кадр интерполяцией.
pub fn bracket_align(anchor &u16, src &u16, w int, h int, gain f32) ?BracketPose {
	mut a := bracket_gray(anchor, w * h, math.max(f32(1), 1 / gain))
	mut b := bracket_gray(src, w * h, math.max(f32(1), gain))
	defer {
		bigbuf.free(mut a)
		bigbuf.free(mut b)
	}
	p := bracket_level(a, b, w, h)
	best, cost := bracket_search(a, b, w, h, p, 2, 0.25, 2, 0.25 / f32(math.max(w, h)))
	if cost > 23 { return none }
	if bracket_error(a, b, w, h, BracketPose{}) <= cost + 0.12 { return BracketPose{} }
	return best
}
