module main

// Кроп на уровне RAW: область под рамкой вырезается из мозаики сенсора в
// новый DNG (raw/mosaic.v, imgio.write_dng_cfa). Исходник, его правки и
// обычное кадрирование не меняются. Рамка стоит на исправленном и
// повёрнутом кадре, а мозаика - до всех поправок, поэтому берётся
// описанный прямоугольник: наклон, перспектива и дисторсия не запекаются.
import math
import os
import time
import raw
import lens
import pipeline
import imgio
import vgui
import i18n

const raw_crop_preview = 1620 // длинная сторона JPEG в DNG

// raw_crop_boxes - область под рамкой в кадре w x h (ориентация вывода):
// после коррекции объектива (в этих координатах и JPEG камеры) и до неё
fn raw_crop_boxes(e &EditState, w int, h int, m raw.Meta, db &lens.Database) (pipeline.Region, pipeline.Region) {
	g := out_geom(e)
	ow, oh := g.out_size(w, h, true)
	fixed := pipeline.geom_source_box(g, w, h, true, pipeline.Region{0, 0, ow, oh})
	mut src := fixed
	// Обратно порядку lens_full: ручной ремап - последний
	if p := lens.manual_plan(e.lman, w, h) {
		src = p.source_box(src)
	}
	if e.lens_corr && !isnil(db) {
		if c := find_lens(db, m) {
			if mut p := c.geometry_plan_zoom(w, h, m.focal, e.lens_zoom) {
				src = p.source_box(src)
				p.free()
			}
		}
	}
	return fixed, src
}

// orientation_of - код EXIF для flip LibRaw и поворотов на 90° в
// настройках (rot90 - четверти по часовой). Отражения не переносятся
fn orientation_of(flip int, rot90 int) int {
	base := match flip {
		6 { 1 }
		3 { 2 }
		5 { 3 }
		else { 0 }
	}
	return [1, 6, 3, 8][(base + rot90) % 4]
}

// raw_crop_jpeg - превью из JPEG камеры: область r в долях кадра w x h
// (всё в ориентации сенсора). По нему же vraw строит «как JPEG камеры».
// none - JPEG нет или он другой пропорции
fn raw_crop_jpeg(mut d raw.Developer, r pipeline.Region, w int, h int) ?([]u8, int, int) {
	mut t := cam_jpeg(mut d)?
	defer { t.free() }
	if math.abs(f64(t.width) * h / (f64(t.height) * w) - 1) > 0.01 {
		return none
	}
	x0 := r.x * t.width / w
	y0 := r.y * t.height / h
	cw := math.min(t.width - x0, r.w * t.width / w)
	ch := math.min(t.height - y0, r.h * t.height / h)
	if cw < 16 || ch < 16 {
		return none
	}
	mut cut := []u8{len: cw * ch * 3}
	for j in 0 .. ch {
		unsafe { vmemcpy(&cut[j * cw * 3], &t.pix[((y0 + j) * t.width + x0) * 3], cw * 3) }
	}
	pw, ph := raw_crop_fit(cw, ch)
	return pipeline.resize_rgb(cut, cw, ch, pw, ph), pw, ph
}

fn raw_crop_fit(w int, h int) (int, int) {
	side := math.max(w, h)
	if side <= raw_crop_preview {
		return w, h
	}
	return math.max(1, w * raw_crop_preview / side), math.max(1, h * raw_crop_preview / side)
}

// raw_crop_plain - превью без JPEG камеры: по ячейкам мозаики (пиксель -
// 2x2) с ББ и цветом камеры
fn raw_crop_plain(m &raw.Mosaic, col raw.ColorData) ([]u8, int, int) {
	w := m.width / 2
	h := m.height / 2
	mut rgb := []u16{len: w * h * 3}
	g := if col.cam_mul[1] > 0 { col.cam_mul[1] } else { f32(1) }
	for y in 0 .. h {
		for x in 0 .. w {
			mut c := [3]f32{}
			for i in 0 .. 4 {
				v := int(m.pix[(y * 2 + i / 2) * m.width + x * 2 + i % 2]) - m.black[i]
				k := f32(math.max(v, 0)) / f32(math.max(m.white - m.black[i], 1))
				c[m.cfa[i]] += if m.cfa[i] == 1 { k / 2 } else { k }
			}
			for i in 0 .. 3 {
				if col.cam_mul[i] > 0 {
					c[i] = math.min(c[i] * col.cam_mul[i] / g, f32(1))
				}
			}
			for i in 0 .. 3 {
				v := col.rgb_cam[i * 3] * c[0] + col.rgb_cam[i * 3 + 1] * c[1] +
					col.rgb_cam[i * 3 + 2] * c[2]
				rgb[(y * w + x) * 3 + i] = u16(math.max(f32(0), math.min(v, f32(1))) * 65535)
			}
		}
	}
	pw, ph := raw_crop_fit(w, h)
	small := lens.downscale(unsafe { &u16(rgb.data) }, w, h, pw, ph)
	return pipeline.bracket_preview(small, 1), pw, ph
}

// raw_crop_run - вырезать область под рамкой кадра src в новый DNG dst
fn raw_crop_run(src string, dst string, e &EditState, db &lens.Database, settings Settings, mut progress StageProgress) ! {
	if !progress.stage(.decode, 0, 0) {
		return ExportCancelled{}
	}
	mut d := raw.open(src)!
	defer { d.close() }
	meta := d.meta()
	w, h := d.full_size()
	fixed, area := raw_crop_boxes(e, w, h, meta, db)
	sx, sy, sw, sh := d.sensor_box(area.x, area.y, area.w, area.h)
	mut m := d.mosaic(sx, sy, sw, sh)!
	defer { m.free() }
	if m.cam_xyz[..].all(it == 0) {
		return error(i18n.tr('Нет цветовой матрицы камеры'))
	}
	jx, jy, jw, jh := d.sensor_box(fixed.x, fixed.y, fixed.w, fixed.h)
	fw, fh := d.sensor_size()
	preview, pw, ph := raw_crop_jpeg(mut d, pipeline.Region{jx, jy, jw, jh}, fw, fh) or {
		raw_crop_plain(m, d.color())
	}
	// Белый уровень всего кадра LibRaw знает только после проявки
	mut half := d.develop(half: true)!
	half.free()
	base := if settings.export_no_exif {
		imgio.Exif{}
	} else {
		export_exif(meta, settings.exif_copyright)
	}
	exif := imgio.Exif{
		...base
		software:    raw.crop_software(d.white_level())
		orientation: orientation_of(d.flip(), e.geom.rot90)
	}
	if !progress.stage(.dng, 0, 0) {
		return ExportCancelled{}
	}
	imgio.write_dng_cfa(dst, imgio.CfaDng{
		width:  m.width
		height: m.height
		pix:    m.pix
		cfa:    m.cfa
		black:  m.black
		white:  m.white
		matrix: m.cam_xyz
		wb:     m.cam_mul
		model:  export_exif(meta, '').model
	}, pw, ph, preview, exif)!
}

struct RawCropJob {
	src      string
	dst      string
	edit     EditState
	db       &lens.Database = unsafe { nil }
	settings Settings
	ctl      &ExportCtl
	on_stage fn (&ExportCtl, ExportStage, int, int) = unsafe { nil }
}

fn raw_crop_worker(done &Done, job RawCropJob, mut app vgui.App, on_done fn (SaveOutcome, string)) {
	defer { done.set() }
	apply_load(load_level(job.settings.export_load))
	mut progress := ExportPoster{ app: app, ctl: job.ctl, on_progress: job.on_stage }
	raw_crop_run(job.src, job.dst, &job.edit, job.db, job.settings, mut progress) or {
		if err is ExportCancelled {
			report(mut app, on_done, .cancelled, i18n.tr('Экспорт отменён'))
		} else {
			report(mut app, on_done, .failed, i18n.trf('Ошибка: {0}', err.msg()))
		}
		return
	}
	report(mut app, on_done, .saved, job.dst)
}

// raw_crop_action - «Сохранить кроп в DNG»: пункт меню и кнопка секции
// кадрирования. Открытый кадр не переключается, DNG появляется в ленте
fn raw_crop_action(mut st State, mut app vgui.App, win &vgui.Window, mut nm vgui.NotificationManager) fn () {
	finish := fn [mut st, mut nm] (res SaveOutcome, msg string) {
		ctl := st.exp
		st.exp = unsafe { nil }
		if !export_finished(mut st, res, msg) {
			match res {
				.saved { nm.show_success(msg) }
				.failed { nm.show_error(msg) }
				.cancelled { nm.show_warning(msg) }
			}
		}
		sync_settings_ui(mut st)
		if res == .saved && st.folder == ctl.bracket_folder {
			refresh_folder(mut st)
		}
	}
	return fn [mut st, mut app, win, mut nm, finish] () {
		if !isnil(st.exp) {
			show_export(mut st, mut app, win)
			return
		}
		if !frame_ready(st) {
			nm.show_warning(i18n.tr('Кадр ещё загружается'))
			return
		}
		g := st.edit.geom
		if g.x0 <= 0 && g.y0 <= 0 && g.x1 >= 1 && g.y1 >= 1 {
			nm.show_info(i18n.tr('Сначала задайте рамку кадрирования'))
			return
		}
		src := st.dev.path
		dst := new_dng_path(src, '-crop')
		title := i18n.tr('Сохранить кроп в DNG')
		answer := vgui.message_box(win, mut app, vgui.MessageBoxConfig{
			title:          title
			message:        i18n.tr('Новый RAW: данные сенсора под рамкой, без правок. Наклон, перспектива и коррекция объектива не запекаются, профиль объектива к нему не применяется.') + '\n' + os.file_name(dst)
			buttons:        [i18n.tr('Создать DNG'), i18n.tr('Отмена')]
			default_button: 0
			cancel_button:  1
		})
		if answer != 0 {
			return
		}
		ctl := &ExportCtl{
			src:            src
			dst:            dst
			stage:          .decode
			plan:           StagePlan{[ExportStage.decode, .dng], [0.8, 0.2]}
			started:        time.now().unix_milli()
			bracket_folder: st.folder
		}
		job := RawCropJob{
			src:      src
			dst:      dst
			edit:     st.edit.clone()
			db:       st.lens_db
			settings: st.settings
			ctl:      ctl
			on_stage: st.exp_progress
		}
		st.exp = ctl
		show_export(mut st, mut app, win)
		export_started(mut st)
		wd := &Done{}
		track(mut st.save_threads, spawn raw_crop_worker(wd, job, mut app, finish), wd)
	}
}

// new_dng_path - свободное имя DNG рядом с исходником: <имя><suffix>.dng,
// занято (файл или сайдкар) - с номером
fn new_dng_path(src string, suffix string) string {
	stem := src.all_before_last('.') + suffix
	mut dst := stem + '.dng'
	for i := 2; os.exists(dst) || os.exists(sidecar_path(dst)); i++ {
		dst = '${stem}-${i}.dng'
	}
	return dst
}
