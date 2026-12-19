module main

// Брекетинг экспозиции из выделенных RAW. Полный размер, общий ББ и
// единая опора для геометрии и движения. Правки исходников не участвуют.
// Новый DNG затем открывается обычным путём, включая профиль и экспорт.
import os
import math
import time
import raw
import bigbuf
import lens
import pipeline
import imgio
import vgui
import i18n

struct BracketShot {
	path   string
	meta   raw.Meta
	width  int
	height int
	flip   int
	wb     [4]f32
	light  f64
}

fn bracket_shot(path string) !BracketShot {
	mut d := raw.open(path)!
	defer { d.close() }
	m := d.meta()
	w, h := d.full_size()
	if !(m.shutter > 0 && m.iso > 0 && m.aperture > 0) {
		return error('${os.file_name(path)} - ' + i18n.tr('Нет данных об экспозиции'))
	}
	return BracketShot{
		path:   path
		meta:   m
		width:  w
		height: h
		flip:   d.flip()
		wb:     d.camera_wb()
		light:  f64(m.shutter) * m.iso / (f64(m.aperture) * m.aperture)
	}
}

// Проверяем совместимость до распаковки. Повторные выдержки допустимы,
// но для брекетинга нужны хотя бы два различных уровня экспозиции.
fn bracket_series(paths []string) ![]BracketShot {
	mut shots := []BracketShot{}
	for path in paths {
		s := bracket_shot(path)!
		if shots.len > 0 {
			a := shots[0]
			if a.width != s.width || a.height != s.height || a.flip != s.flip
				|| a.meta.cam_make != s.meta.cam_make || a.meta.cam_model != s.meta.cam_model
				|| a.meta.lens != s.meta.lens || math.abs(a.meta.focal - s.meta.focal) > 0.1 {
				return error('${os.file_name(path)} - ' + i18n.tr('Несовместимые кадры'))
			}
		}
		shots << s
	}
	shots.sort(a.light < b.light)
	if shots.len < 2 || !(shots.last().light > shots[0].light * 1.01) {
		return error(i18n.tr('Выберите RAW с разной экспозицией'))
	}
	return shots
}

fn bracket_decode(s BracketShot, wb [4]f32, qual int) !raw.DevImage {
	mut d := raw.open(s.path)!
	defer { d.close() }
	mut img := d.develop(demosaic: qual, white_balance: wb)!
	if img.colors != 3 || img.bits != 16 || img.width != s.width || img.height != s.height {
		img.free()
		return error(i18n.tr('Несовместимые кадры'))
	}
	return img
}

// Отдельная функция на один снимок: после сложения его буфер больше
// не нужен. Пик памяти не зависит от числа экспозиций.
fn bracket_merge(mut rgb []f32, ref_img &raw.DevImage, shot BracketShot, base BracketShot, qual int, darkest bool, repeat_weight f32) ! {
	mut img := bracket_decode(shot, base.wb, qual)!
	defer { img.free() }
	gain := f32(base.light / shot.light)
	anchor := ref_img.data_u16()
	src := img.data_u16()
	pose := pipeline.bracket_align(anchor, src, img.width, img.height, gain) or {
		return error('${os.file_name(shot.path)} - ' + i18n.tr('Не удалось совместить кадры'))
	}
	pipeline.bracket_add(mut rgb, anchor, src, img.width, img.height, pose, gain, darkest, repeat_weight)
}

// Выбор опоры по медиане экспозиции. Для двух кадров берём светлый,
// чтобы в тёмных областях вокруг движения не оставался лишний шум.
fn bracket_run(paths []string, dst string, settings Settings, mut progress StageProgress) ! {
	if !progress.stage(.bracket, 0, paths.len) { return ExportCancelled{} }
	shots := bracket_series(paths)!
	idx := shots.len / 2
	base := shots[idx]
	w := base.width
	h := base.height
	qual := settings.demosaic_qual()
	mut ref_img := bracket_decode(base, base.wb, qual)!
	defer { ref_img.free() }
	mut rgb := bigbuf.new_f32(w * h * 3)
	defer { bigbuf.free(mut rgb) }
	pipeline.bracket_start(mut rgb, ref_img.data_u16())
	mut done := 1
	mut count := 0
	for i, shot in shots {
		if i == 0 || shot.light != shots[i - 1].light { count = 0 }
		if i == idx { continue }
		if !progress.stage(.bracket, done, shots.len) { return ExportCancelled{} }
		count++
		n := if shot.light == base.light { count + 1 } else { count }
		bracket_merge(mut rgb, &ref_img, shot, base, qual, shot.light == shots[0].light, 1 / f32(n))!
		done++
	}
	ref_img.free()
	if !progress.stage(.bracket, done, shots.len) { return ExportCancelled{} }
	headroom := f32(base.light / shots[0].light)
	mut pixels := bigbuf.new_u16(w * h * 3)
	defer { bigbuf.free(mut pixels) }
	pipeline.bracket_finish(rgb, mut pixels, headroom)
	bigbuf.free(mut rgb)
	side := math.max(w, h)
	pw := math.max(1, w * math.min(1280, side / 2) / side)
	ph := math.max(1, h * math.min(1280, side / 2) / side)
	small := lens.downscale(unsafe { &u16(pixels.data) }, w, h, pw, ph)
	preview := pipeline.bracket_preview(small, headroom)
	exif := if settings.export_no_exif {
		imgio.Exif{}
	} else {
		export_exif(base.meta, settings.exif_copyright)
	}
	if !progress.stage(.dng, 0, 0) { return ExportCancelled{} }
	imgio.write_dng(dst, w, h, pixels, pw, ph, preview, math.log2(headroom), exif)!
}

fn bracket_path(src string) string {
	stem := src.all_before_last('.') + '-HDR'
	mut dst := stem + '.dng'
	for i := 2; os.exists(dst) || os.exists(sidecar_path(dst)); i++ {
		dst = '${stem}-${i}.dng'
	}
	return dst
}

struct BracketJob {
	paths    []string
	dst      string
	settings Settings
	ctl      &ExportCtl
	on_stage fn (&ExportCtl, ExportStage, int, int) = unsafe { nil }
}

fn bracket_worker(done &Done, job BracketJob, mut app vgui.App, on_done fn (SaveOutcome, string)) {
	defer { done.set() }
	apply_load(load_level(job.settings.export_load))
	mut progress := ExportPoster{ app: app, ctl: job.ctl, on_progress: job.on_stage }
	bracket_run(job.paths, job.dst, job.settings, mut progress) or {
		if err is ExportCancelled {
			report(mut app, on_done, .cancelled, i18n.tr('Экспорт отменён'))
		} else {
			report(mut app, on_done, .failed, i18n.trf('Ошибка: {0}', err.msg()))
		}
		return
	}
	report(mut app, on_done, .saved, job.dst)
}

// Действие меню использует штатный диалог прогресса и отмену экспорта.
// Завершение не переключает снимок, если за время работы ушли на другой.
fn bracket_menu(mut st State, mut app vgui.App, win &vgui.Window, mut nm vgui.NotificationManager) &vgui.MenuItem {
	mut item := vgui.menu_action(i18n.tr('Брекетинг экспозиции (HDR)...'))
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
			if st.file_gen == ctl.bracket_gen && st.frames.any(it.path == msg) {
				st.open_path(msg)
			}
		}
	}
	item.on_click = fn [mut st, mut app, win, mut nm, finish] () {
		if !isnil(st.exp) {
			show_export(mut st, mut app, win)
			return
		}
		mut paths := strip_selection(st).map(st.frames[it].path)
		if paths.len < 2 {
			nm.show_info(i18n.tr('Выберите RAW с разной экспозицией'))
			return
		}
		paths.sort()
		dst := bracket_path(paths[0])
		answer := vgui.message_box(win, mut app, vgui.MessageBoxConfig{
			title:          i18n.tr('Брекетинг экспозиции (HDR)...')
			message:        i18n.trf('Выделенные в ленте ({0})', '${paths.len}') + '\n' + i18n.tr('Автовыравнивание и подавление двоения') + '\n' + dst
			buttons:        [i18n.tr('Создать DNG'), i18n.tr('Отмена')]
			default_button: 0
			cancel_button:  1
		})
		if answer != 0 { return }
		ctl := &ExportCtl{
			src:            i18n.trf('Выделенные в ленте ({0})', '${paths.len}')
			dst:            dst
			stage:          .bracket
			plan:           StagePlan{[ExportStage.bracket, .dng], [f64(paths.len), 0.4]}
			started:        time.now().unix_milli()
			bracket_folder: st.folder
			bracket_gen:    st.file_gen
		}
		job := BracketJob{ paths: paths, dst: dst, settings: st.settings, ctl: ctl, on_stage: st.exp_progress }
		st.exp = ctl
		show_export(mut st, mut app, win)
		export_started(mut st)
		wd := &Done{}
		track(mut st.save_threads, spawn bracket_worker(wd, job, mut app, finish), wd)
	}
	return item
}
