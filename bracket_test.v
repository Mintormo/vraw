module main

import os
import time
import math
import raw
import imgio

// Два синтетических RAW. Слева в коротком нет сигнала, справа
// в длинном выбито в белое. Результат читается без обоих исходников.
fn test_bracket_dng_end_to_end() {
	dir := os.join_path(os.temp_dir(), 'vraw-bracket-${time.now().unix_nano()}')
	os.mkdir(dir)!
	defer { os.rmdir_all(dir) or {} }
	paths := [os.join_path(dir, 'a.dng'), os.join_path(dir, 'b.dng')]
	w := 320
	h := 240
	for j, path in paths {
		mut rgb := []u16{len: w * h * 3}
		for i in 0 .. w * h {
			v := if i % w < w / 2 {
				if j == 0 { 0 } else { 200 }
			} else {
				if j == 0 { 30000 } else { 65535 }
			}
			for c in 0 .. 3 { rgb[i * 3 + c] = u16(v) }
		}
		imgio.write_dng(path, w, h, rgb, 80, 60, []u8{len: 80 * 60 * 3}, 0, imgio.Exif{
			make:     'Canon'
			model:    'Canon EOS R8'
			exposure: if j == 0 { f32(0.01) } else { f32(0.04) }
			fnumber:  4
			iso:      100
		})!
	}
	mut same := false
	bracket_series([paths[0], paths[0]]) or { same = true }
	assert same
	dst := bracket_path(paths[0])
	mut cancel := BracketCancel{}
	bracket_run(paths, dst, Settings{}, mut cancel) or { assert err is ExportCancelled }
	assert !os.exists(dst)
	mut progress := NoStage{}
	bracket_run(paths.reverse(), dst, Settings{}, mut progress)!
	assert bracket_path(paths[0]).ends_with('a-HDR-2.dng')
	for path in paths { os.rm(path)! }
	mut d := raw.open(dst)!
	defer { d.close() }
	mut im := d.develop()!
	defer { im.free() }
	assert im.width == w && im.height == h
	unsafe {
		p := im.data_u16()
		assert math.abs(int(p[3 * w / 4]) - 50) < 4
		assert math.abs(int(p[9 * w / 4]) - 30000) < 5
	}
}

struct BracketCancel {}

fn (mut c BracketCancel) stage(_ ExportStage, done int, _ int) bool {
	return done == 0
}
