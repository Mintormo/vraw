module pipeline

// curve_input - средний входной тон выбранной кривой в прямоугольнике
// превью после геометрии. Для общей кривой (0) берём люму BT.709, для
// R/G/B (1..3) - сам канал уже после общей кривой. Результат в 0..1.
pub fn curve_input(src []u16, mask []u16, haze &HazeMap, w int, h int, r Region, p Params, ch int) ?f32 {
	if ch < 0 || ch > 3 || src.len != w * h * 3 || r.is_empty()
		|| !(Region{0, 0, w, h}).contains(r) {
		return none
	}
	patch := crop_region(unsafe { &u16(src.data) }, w, 3, r)
	msk := if mask.len == w * h * mask_ch {
		crop_region(unsafe { &u16(mask.data) }, w, mask_ch, r)
	} else {
		[]u16{}
	}
	hm := if p.haze != 0 && haze.d.len == w * h {
		haze_region(haze, w, h, r)
	} else {
		HazeMap{}
	}
	// Обычный render до входа кривой. Контраст и насыщенность фильтров
	// работают позже кривых, в отличие от общего контраста.
	mut q := Params{
		exposure:      p.exposure
		contrast:      eff_contrast(&p)
		shadows:       p.shadows
		eq:            p.eq
		sh_shadows:    p.sh_shadows
		sh_highlights: p.sh_highlights
		clarity:       p.clarity
		curve:         p.curve
		tc_rgb:        if ch == 0 { []f32{} } else { p.tc_rgb }
		wb_on:         p.wb_on
		wb:            p.wb
		haze:          p.haze
		haze_depth:    p.haze_depth
	}
	if p.lmap.w > 0 && p.masks.len > 0 {
		q.lmap = p.lmap.region(r.x, r.y, r.w)
		q.masks = p.masks.map(Mask{ ...it, contrast: 0, saturation: 0 })
	}
	n := r.w * r.h
	mut tone := []u16{len: n * 3}
	mut dst := []u8{}
	m := if msk.len > 0 { unsafe { &u16(msk.data) } } else { unsafe { &u16(nil) } }
	render(unsafe { &u16(patch.data) }, m, &hm, n, q, mut dst, 3, unsafe { &u16(tone.data) })
	mut sum := 0.0
	for i in 0 .. n {
		j := i * 3
		if ch == 0 {
			sum += 0.2126 * tone[j] + 0.7152 * tone[j + 1] + 0.0722 * tone[j + 2]
		} else {
			sum += tone[j + ch - 1]
		}
	}
	return f32(sum / (n * 255 * 256))
}
