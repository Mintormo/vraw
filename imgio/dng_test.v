module imgio

import os
import math
import time
import raw

// Проверяем повторное чтение градиента и JPEG именно через LibRaw.
// Значения в нижнем правом углу отличают half-size от обрезки до 1/4.
fn test_dng_roundtrip() {
	w := 640
	h := 480
	mut rgb := []u16{len: w * h * 3}
	for y in 0 .. h {
		for x in 0 .. w {
			i := (y * w + x) * 3
			rgb[i] = u16(1000 + x * 40)
			rgb[i + 1] = u16(5000 + y * 50)
			rgb[i + 2] = 17000
		}
	}
	prev := []u8{len: 160 * 120 * 3, init: 128}
	for ex in [
		Exif{ make: 'Canon', model: 'Canon EOS R8', exposure: 0.01, iso: 100, fnumber: 4 },
		Exif{},
	] {
		path := os.join_path(os.temp_dir(), 'vraw-dng-${time.now().unix_nano()}.dng')
		write_dng(path, w, h, rgb, 160, 120, prev, 2, ex)!
		defer { os.rm(path) or {} }
		mut refused := false
		write_dng(path, w, h, rgb, 160, 120, prev, 2, ex) or { refused = true }
		assert refused
		for half in [false, true] {
			mut d := raw.open(path)!
			defer { d.close() }
			assert d.meta().iso == ex.iso
			mut im := d.develop(half: half)!
			defer { im.free() }
			step := if half { 2 } else { 1 }
			assert im.width == w / step && im.height == h / step
			assert im.colors == 3 && im.bits == 16
			for idx in [0, im.width * im.height - 1] {
				x := idx % im.width * step
				y := idx / im.width * step
				unsafe {
					p := im.data_u16() + idx * 3
					assert math.abs(int(p[0]) - 1000 - x * 40 - (step - 1) * 20) <= 2
					assert math.abs(int(p[1]) - 5000 - y * 50 - (step - 1) * 25) <= 2
					assert math.abs(int(p[2]) - 17000) <= 2
				}
			}
			mut thumb := raw.decode_jpeg(d.thumb()!)!
			defer { thumb.free() }
			assert thumb.width == 160 && thumb.height == 120
		}
	}
}
