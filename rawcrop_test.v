module main

import math
import os
import time
import raw
import lens
import pipeline
import imgio

fn crop_tmp(name string) string {
	return os.join_path(os.temp_dir(), 'vraw-rawcrop-${time.now().unix_nano()}-${name}.dng')
}

fn test_orientation_of() {
	assert orientation_of(0, 0) == 1
	assert orientation_of(6, 0) == 6
	assert orientation_of(5, 0) == 8
	assert orientation_of(3, 0) == 3
	assert orientation_of(5, 1) == 1
	assert orientation_of(6, 1) == 3
}

// Мозаика и проявка кропа совпадают с тем же местом исходника, в том числе
// у кропа из кропа и у повёрнутого кадра
fn test_raw_crop_matches_source() {
	src := os.join_path(@VMODROOT, 'IMG_0991.CR3')
	if !os.exists(src) {
		eprintln('нет тестового CR3, пропуск')
		return
	}
	mut d := raw.open(src)!
	defer { d.close() }
	w, h := d.full_size()
	mut e := neutral_edit()
	e.lens_corr = false
	e.geom = e.geom.with_box(pipeline.CropBox{1001, 703, 2205, 1511}, w, h)
	_, area := raw_crop_boxes(&e, w, h, d.meta(), unsafe { nil })
	assert area.x <= 1001 && area.y <= 703 && area.x + area.w >= 2205 && area.y + area.h >= 1511
	assert area.w < 1220 && area.h < 824
	dst := crop_tmp('a')
	defer { os.rm(dst) or {} }
	mut p := NoStage{}
	raw_crop_run(src, dst, &e, unsafe { nil }, Settings{}, mut p)!
	mut refused := false
	raw_crop_run(src, dst, &e, unsafe { nil }, Settings{}, mut p) or { refused = true }
	assert refused // существующий файл не перезаписывается

	mut o := d.mosaic(area.x, area.y, area.w, area.h)!
	defer { o.free() }
	mut c := raw.open(dst)!
	defer { c.close() }
	cw, ch := c.full_size()
	assert cw == o.width && ch == o.height
	mut m := c.mosaic(0, 0, cw, ch)!
	defer { m.free() }
	assert m.pix == o.pix && m.cfa == o.cfa && m.black == o.black && m.white == o.white
	a := d.meta()
	b := c.meta()
	assert b.cropped && !a.cropped
	assert b.cam_make == a.cam_make && b.cam_model == a.cam_model && b.lens == a.lens
	assert b.iso == a.iso && math.abs(b.focal - a.focal) < 0.1 && b.shot == a.shot

	mut full := d.develop()!
	defer { full.free() }
	mut cut := c.develop()!
	defer { cut.free() }
	assert cut.width == cw && cut.height == ch
	mut worst := 0
	mut sum := 0
	fp := full.data_u16()
	cp := cut.data_u16()
	for y in 16 .. ch - 16 {
		for x in 16 .. cw - 16 {
			for k in 0 .. 3 {
				u := unsafe { int(fp[((y + o.y) * w + x + o.x) * 3 + k]) }
				v := unsafe { int(cp[(y * cw + x) * 3 + k]) }
				df := math.abs(u - v)
				sum += df
				worst = math.max(worst, df)
			}
		}
	}
	mean := f64(sum) / f64((cw - 32) * (ch - 32) * 3)
	eprintln('проявка: средняя разница ${mean:.3f}, наибольшая ${worst} из 65535')
	assert mean < 4

	// Кроп из кропа, с поворотом на 90°
	mut e2 := neutral_edit()
	e2.geom.rot90 = 1
	e2.geom = e2.geom.with_box(pipeline.CropBox{100, 200, 500, 800}, ch, cw)
	dst2 := crop_tmp('b')
	defer { os.rm(dst2) or {} }
	raw_crop_run(dst, dst2, &e2, unsafe { nil }, Settings{}, mut p)!
	mut c2 := raw.open(dst2)!
	defer { c2.close() }
	assert c2.flip() == 6
	w2, h2 := c2.full_size()
	assert math.abs(w2 - 400) <= 8 && math.abs(h2 - 600) <= 8
	mut half := c2.develop(half: true)!
	half.free()
	mut hc := c.develop(half: true)!
	hc.free()
	assert c2.white_level() == c.white_level()
	// Повёрнутый DNG режется в координатах сенсора
	x, y, bw, bh := c2.sensor_box(0, 0, 100, 60)
	assert x == 0 && y == h2_sensor(c2) - 100 && bw == 60 && bh == 100
}

fn h2_sensor(d &raw.Developer) int {
	_, h := d.sensor_size()
	return h
}

// Рамка стоит на исправленном кадре - область сенсора ищется через профиль
fn test_raw_crop_lens_box() {
	src := os.join_path(@VMODROOT, 'IMG_0991.CR3')
	if !os.exists(src) {
		return
	}
	mut db := lens.load_db() or { return }
	defer { db.free() }
	mut d := raw.open(src)!
	defer { d.close() }
	w, h := d.full_size()
	m := d.meta()
	c := find_lens(db, m) or {
		eprintln('нет профиля объектива, пропуск')
		return
	}
	mut plan := c.geometry_plan_zoom(w, h, m.focal, 1) or { return }
	defer { plan.free() }
	mut e := neutral_edit()
	e.lens_corr = true
	e.geom = e.geom.with_box(pipeline.CropBox{200, 200, 1400, 1000}, w, h)
	fixed, area := raw_crop_boxes(&e, w, h, m, db)
	assert area == plan.source_box(fixed)
	assert find_lens(db, raw.Meta{ ...m, cropped: true }) == none
}

// X-Trans, Linear DNG и т.п. - понятная ошибка, файла нет
fn test_raw_crop_rejects_no_mosaic() {
	src := crop_tmp('lin')
	dst := crop_tmp('out')
	defer { os.rm(src) or {} }
	imgio.write_dng(src, 320, 240, []u16{len: 320 * 240 * 3, init: 9000}, 80, 60, []u8{len: 80 * 60 * 3},
		0, imgio.Exif{})!
	mut p := NoStage{}
	mut failed := false
	e := neutral_edit()
	raw_crop_run(src, dst, &e, unsafe { nil }, Settings{}, mut p) or { failed = true }
	assert failed && !os.exists(dst)
}
