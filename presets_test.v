module main

// Копирование настроек и пресеты (presets.v): слияние групп, вставка в
// сайдкар неоткрытого кадра и в открытый кадр, файлы пресетов.
import os
import math
import json2
import vgui
import pipeline

fn preset_tmp_dir(name string) string {
	dir := os.join_path(os.temp_dir(), 'vraw_presets_test', name)
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or {}
	return dir
}

// Настройки-источник: каждая группа отличается от нейтральной
fn sample_edit() EditState {
	mut e := neutral_edit()
	e.params.exposure = 1.5
	e.params.eq[2] = 0.5
	e.params.texture = 40
	e.params.fx.vig_amount = -25
	e.use_curve = false
	e.wb_mode = 'cloudy'
	e.wb_temp = 6500
	e.wb_tint = 10
	e.params.vibrance = 30
	e.curve_pts[1] = [vgui.CurvePoint{0, 0}, vgui.CurvePoint{0.5, 0.6},
		vgui.CurvePoint{1, 1}]
	e.params.hsl_sat[3] = -40
	e.nr[1] = 25
	e.params.sharp.amount = 60
	e.params.haze = 20
	e.lens_corr = false
	return e
}

fn test_merge_groups() {
	src := sample_edit()
	dst := neutral_edit()
	// Только тон: экспозиция, эквалайзер, камерная кривая
	t := merge_groups(dst, src, ['tone'])
	assert t.params.exposure == 1.5 && t.params.eq[2] == 0.5 && t.params.texture == 40
	assert t.params.fx.vig_amount == 0 // эффекты - своя группа
	assert merge_groups(dst, src, ['fx']).params.fx.vig_amount == -25
	assert !t.use_curve
	assert t.wb_mode == '' && t.params.vibrance == 0 && t.curve_pts == dst.curve_pts
	assert t.nr == dst.nr && t.lens_corr
	// Цвет, кривые, HSL
	c := merge_groups(dst, src, ['color', 'curves', 'hsl'])
	assert c.wb_mode == 'cloudy' && c.wb_temp == 6500 && c.params.vibrance == 30
	assert c.curve_pts == src.curve_pts && c.params.hsl_sat[3] == -40
	assert c.params.exposure == 0
	// Все группы - все исходные настройки источника
	all := merge_groups(dst, src, copy_groups)
	assert side_state(all) == side_state(src)
	// Кривые скопированы, а не разделены с источником
	mut s2 := src.clone()
	m := merge_groups(dst, s2, ['curves'])
	s2.curve_pts[1][1] = vgui.CurvePoint{0.5, 0.9}
	assert m.curve_pts[1][1].y == f32(0.6)
	// Неизвестная группа ничего не делает
	assert side_state(merge_groups(dst, src, ['nope'])) == side_state(dst)
}

fn test_tone_copy_keeps_camera_curve() {
	mut src := neutral_edit()
	src.params.curve = []f32{len: 256, init: f32(index) * 0.5}
	src.use_curve = true
	dst := merge_groups(neutral_edit(), src, ['tone'])
	assert dst.camera_curve.len == 256
	assert dst.camera_curve[128] == 64
	round := edit_state(json2.decode[SideState](json2.encode(side_state(dst)))!)!
	assert round.camera_curve == dst.camera_curve
	// Приоритет у перенесённой кривой, даже если у целевого кадра другая.
	derived := with_derived(dst, CamLook{curve: []f32{len: 256, init: 200}}, pipeline.CamColor{})
	assert derived.params.curve[128] == 64
	// Старый путь без явной кривой по-прежнему использует JPEG текущего кадра.
	mut old := neutral_edit()
	old.use_curve = true
	old_derived := with_derived(old, CamLook{curve: []f32{len: 256, init: 123}}, pipeline.CamColor{})
	assert old_derived.params.curve[128] == 123
}

fn test_paste_to_file_new_and_existing() {
	dir := preset_tmp_dir('paste')
	raw_path := os.join_path(dir, 'IMG_1.CR3')
	src := sample_edit()
	// Нет сайдкара: «Открыт файл» (нейтральные) + вставка
	assert paste_to_file(raw_path, src, ['tone'], 'Вставка настроек')!
	l := load_sidecar(sidecar_path(raw_path))!
	assert l.history.map(it.name) == ['Открыт файл', 'Вставка настроек']
	assert l.current == 1
	assert l.history[1].state.params.exposure == 1.5
	assert side_state(l.history[0].state) == side_state(neutral_edit())
	// Те же настройки ещё раз - записывать нечего
	assert !paste_to_file(raw_path, src, ['tone'], 'Вставка настроек')!
	// Вторая группа - новая запись; отменённое «будущее» отрезается
	text := encode_history(l.history, 0, Mark{}) // откат к «Открыт файл»
	os.write_file(sidecar_path(raw_path), text)!
	assert paste_to_file(raw_path, src, ['color'], 'Пресет: Облачно')!
	l2 := load_sidecar(sidecar_path(raw_path))!
	assert l2.history.map(it.name) == ['Открыт файл', 'Пресет: Облачно']
	assert l2.history[1].state.wb_mode == 'cloudy'
	assert l2.history[1].state.params.exposure == 0
}

fn test_paste_to_file_broken_sidecar() {
	dir := preset_tmp_dir('broken')
	raw_path := os.join_path(dir, 'IMG_2.CR3')
	os.write_file(sidecar_path(raw_path), '{испорчен')!
	paste_to_file(raw_path, sample_edit(), ['tone'], 'Вставка настроек') or {
		assert err.msg().contains('сайдкар')
		// Испорченный файл не перезаписан
		assert os.read_file(sidecar_path(raw_path))! == '{испорчен'
		return
	}
	assert false
}

// Вставка в открытый кадр - обычная правка: запись в истории и сайдкаре
fn test_paste_settings_current() {
	dir := preset_tmp_dir('current')
	mut st := &State{}
	st.edit = neutral_edit()
	st.side_path = sidecar_path(os.join_path(dir, 'IMG_3.CR3'))
	start_history(mut st)
	mut cv := vgui.canvas(4, 3)
	mut hist := vgui.canvas(4, 3)
	mut nm := vgui.notification_manager_at(.top_left)
	mut app := &vgui.App{}
	paste_settings(mut st, sample_edit(), ['tone', 'sharp'], 'Вставка настроек', mut cv, mut
		hist, mut nm, mut app)
	assert st.history.map(it.name) == ['Открыт файл', 'Вставка настроек']
	assert st.edit.params.exposure == 1.5 && st.edit.params.sharp.amount == 60
	assert st.edit.wb_mode == ''
	assert os.exists(st.side_path)
	// Повтор - без новой записи
	paste_settings(mut st, sample_edit(), ['tone', 'sharp'], 'Вставка настроек', mut cv, mut
		hist, mut nm, mut app)
	assert st.history.len == 2
}

fn test_presets_files() {
	dir := preset_tmp_dir('files')
	assert preset_file_name('  Пейзаж: вечер/2 ') == 'Пейзаж_ вечер_2.json'
	assert preset_file_name(' .. ') == ''
	path := save_preset(dir, 'Пейзаж', sample_edit(), ['hsl', 'color', 'bogus'])!
	assert os.file_name(path) == 'Пейзаж.json'
	save_preset(dir, 'авто', neutral_edit(), ['tone'])!
	os.write_file(os.join_path(dir, 'readme.txt'), 'не пресет')!
	ps := list_presets(dir)
	assert ps.map(it.name) == ['авто', 'Пейзаж']
	e, groups := load_preset(path)!
	assert groups == ['color', 'hsl'] // порядок copy_groups, чужие отброшены
	assert e.params.hsl_sat[3] == -40 && e.wb_mode == 'cloudy'
	// Чужой JSON - ошибка
	bad := os.join_path(dir, 'bad.json')
	os.write_file(bad, '{"app": "other"}')!
	load_preset(bad) or {
		assert err.msg().contains('не пресет')
		return
	}
	assert false
}

fn test_groups_text() {
	assert groups_text(8) == '8 групп из 14'
	assert groups_text(1) == '1 группа из 14'
}

// Импорт и экспорт: чужой файл отвергается, одноимённый пресет с другими
// настройками не затирается (номер в имени), повтор того же - без копии
fn test_presets_import_export() {
	src_dir := preset_tmp_dir('io_src')
	lib := preset_tmp_dir('io_lib')
	out := preset_tmp_dir('io_out')
	a := save_preset(src_dir, 'Пейзаж', sample_edit(), ['tone', 'hsl'])!
	// Импорт в пустую библиотеку - имя из файла
	assert import_preset(a, lib)! == 'Пейзаж'
	e, groups := load_preset(os.join_path(lib, 'Пейзаж.json'))!
	assert groups == ['tone', 'hsl'] && e.params.exposure == 1.5
	// Тот же файл ещё раз - тот же пресет, без копии
	assert import_preset(a, lib)! == 'Пейзаж'
	assert list_presets(lib).len == 1
	// Другой пресет с тем же именем - «Пейзаж (2)»
	b := save_preset(out, 'Пейзаж', neutral_edit(), ['tone'])!
	assert import_preset(b, lib)! == 'Пейзаж (2)'
	assert list_presets(lib).map(it.name) == ['Пейзаж', 'Пейзаж (2)']
	_, g2 := load_preset(os.join_path(lib, 'Пейзаж (2).json'))!
	assert g2 == ['tone']
	// Чужой JSON не импортируется
	bad := os.join_path(src_dir, 'bad.json')
	os.write_file(bad, '{"app": "other"}')!
	if _ := import_preset(bad, lib) {
		assert false
	}
	assert list_presets(lib).len == 2
	// Экспорт всех: копии как есть; повтор не плодит файлов
	os.rm(b)!
	assert export_presets(list_presets(lib), out)! == 2
	assert os.read_file(os.join_path(out, 'Пейзаж.json'))! == os.read_file(os.join_path(lib,
		'Пейзаж.json'))!
	export_presets(list_presets(lib), out)!
	assert os.ls(out)!.len == 2
	// Экспорт одного
	dst := os.join_path(out, 'один.json')
	export_preset(list_presets(lib)[0], dst)!
	_, g3 := load_preset(dst)!
	assert g3 == ['tone', 'hsl']
	// Удаление: файл пропадает из списка, остальные на месте
	delete_preset(list_presets(lib)[0])!
	assert list_presets(lib).map(it.name) == ['Пейзаж (2)']
	if _ := delete_preset(Preset{ name: 'нет', path: os.join_path(lib, 'нет.json') }) {
		assert false
	}
}

fn test_rename_preset() {
	dir := os.join_path(os.temp_dir(), 'vraw_rename_${os.getpid()}')
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut e := neutral_edit()
	e.params.exposure = 0.7
	save_preset(dir, 'Старое', e, ['tone'])!
	save_preset(dir, 'Другой', neutral_edit(), ['hsl'])!
	old := list_presets(dir).filter(it.name == 'Старое')[0]
	// Новое имя: файл переименован, поле name обновлено, настройки те же
	path := rename_preset(old, ' Новое: имя ')!
	assert os.file_name(path) == 'Новое_ имя.json'
	assert !os.exists(old.path)
	assert preset_display_name(path) == 'Новое: имя'
	e2, g := load_preset(path)!
	assert g == ['tone'] && e2.params.exposure == 0.7
	assert list_presets(dir).map(it.name) == ['Другой', 'Новое_ имя']
	p := list_presets(dir)[1]
	// Занятое имя и пустое - ошибка, файлы не тронуты
	if _ := rename_preset(p, 'Другой') {
		assert false
	}
	if _ := rename_preset(p, '  ') {
		assert false
	}
	assert list_presets(dir).len == 2 && os.exists(p.path)
	// Смена регистра - тот же пресет, не «занято»
	p2 := rename_preset(p, 'НОВОЕ_ ИМЯ')!
	assert list_presets(dir).map(it.name) == ['Другой', 'НОВОЕ_ ИМЯ']
	assert preset_display_name(p2) == 'НОВОЕ_ ИМЯ'
	// Чужой файл не переименовывается
	bad := os.join_path(dir, 'bad.json')
	os.write_file(bad, '{"app": "other"}')!
	if _ := rename_preset(Preset{ name: 'bad', path: bad }, 'Хороший') {
		assert false
	}
	assert os.exists(bad)
}

// ББ сдвигом: майреды от «как снято», «как снято» - нулевой сдвиг,
// пределы ползунков
fn test_wb_shift_math() {
	mut e := neutral_edit()
	e.wb_mode = 'custom'
	e.wb_temp = 6250 // 160 майред при «как снято» 5000 K (200): сдвиг -40
	e.wb_tint = 8
	sh := wb_shift_of(e, 5000, 3)
	assert sh.on && math.abs(sh.mired + 40) < 0.01 && sh.tint == 5
	assert wb_shift_of(neutral_edit(), 5000, 3) == WbShift{
		on: true
	}
	mut src := neutral_edit()
	src.wb_shift = sh
	// Лампа 2800 K (357 майред): 317,1 майред - 3153 K
	r := wb_apply_shift(src, 2800, -2)
	assert r.wb_mode == 'custom' && r.wb_temp == 3153 && r.wb_tint == 3
	assert !r.wb_shift.on
	// Нулевой сдвиг - «как снято»
	src.wb_shift = WbShift{
		on: true
	}
	z := wb_apply_shift(src, 4000, 7)
	assert z.wb_mode == '' && z.wb_temp == 0 && z.wb_tint == 0
	// За пределами ползунков - край
	src.wb_shift = WbShift{
		on:    true
		mired: -400
		tint:  500
	}
	c := wb_apply_shift(src, 9000, 0)
	assert c.wb_temp == pipeline.wb_temp_max && c.wb_tint == pipeline.wb_tint_max
	// Без сдвига - как есть
	assert wb_apply_shift(sample_edit(), 3000, 0).wb_temp == 6500
}

// Файл пресета: сдвиг - версия 2 и поля wb_*; без группы цвета или без
// сдвига - версия 1, как раньше; импорт сдвиг сохраняет
fn test_preset_wb_shift_file() {
	dir := preset_tmp_dir('wbshift')
	mut e := sample_edit()
	e.wb_shift = wb_shift_of(e, 5000, 4)
	path := save_preset(dir, 'Тепло', e, ['color', 'hsl'])!
	text := os.read_file(path)!
	assert text.contains('"version": 2') && text.contains('"wb_shift": true')
	l, groups := load_preset(path)!
	assert groups == ['color', 'hsl']
	assert l.wb_shift.on && math.abs(l.wb_shift.mired - e.wb_shift.mired) < 0.01
	assert l.wb_shift.tint == 6
	assert l.wb_temp == 6500 // ББ исходного кадра - для справки
	no_color := save_preset(dir, 'Без цвета', e, ['hsl'])!
	t2 := os.read_file(no_color)!
	assert t2.contains('"version": 1') && t2.contains('"wb_shift": false')
	l2, _ := load_preset(no_color)!
	assert !l2.wb_shift.on
	plain := save_preset(dir, 'Числом', sample_edit(), ['color'])!
	assert os.read_file(plain)!.contains('"version": 1')
	other := preset_tmp_dir('wbshift_import')
	name := import_preset(path, other)!
	l3, _ := load_preset(os.join_path(other, name + '.json'))!
	assert l3.wb_shift == l.wb_shift
	// Версия новее программы - ошибка
	bad := os.join_path(dir, 'new.json')
	os.write_file(bad, text.replace('"version": 2', '"version": 3'))!
	load_preset(bad) or {
		assert err.msg().contains('новее')
		return
	}
	assert false
}

// Вставка пресета со сдвигом: открытый кадр - от его «как снято», ББ
// числом в истории и сайдкаре; неоткрытый кадр без RAW - ошибка
fn test_paste_wb_shift() {
	dir := preset_tmp_dir('wbshift_paste')
	mut st := &State{}
	st.edit = neutral_edit()
	st.side_path = sidecar_path(os.join_path(dir, 'IMG_5.CR3'))
	st.shot_temp = 2800
	st.shot_tint = -2
	start_history(mut st)
	mut cv := vgui.canvas(4, 3)
	mut hist := vgui.canvas(4, 3)
	mut nm := vgui.notification_manager_at(.top_left)
	mut app := &vgui.App{}
	mut src := neutral_edit()
	src.params.vibrance = 10
	src.wb_shift = WbShift{
		on:    true
		mired: -40
		tint:  5
	}
	paste_settings(mut st, src, ['color'], 'Пресет: Тепло', mut cv, mut hist, mut nm, mut
		app)
	assert st.edit.wb_mode == 'custom' && st.edit.wb_temp == 3153 && st.edit.wb_tint == 3
	assert !st.edit.wb_shift.on && st.edit.params.vibrance == 10
	side := load_sidecar(st.side_path)!
	assert side.history[side.current].state.wb_temp == 3153
	// Без группы цвета сдвиг не трогает ББ
	paste_settings(mut st, src, ['tone'], 'Пресет: Тон', mut cv, mut hist, mut nm, mut
		app)
	assert st.edit.wb_temp == 3153
	// Неоткрытый кадр: «как снято» из заголовка RAW, нет файла - ошибка
	src_for_frame(st, os.join_path(dir, 'IMG_6.CR3'), src, ['color']) or {
		assert err.msg().len > 0
		return
	}
	assert false
}

// Сдвиг на настоящем RAW: «как снято» читается из заголовка
fn test_file_as_shot() {
	path := os.getenv_opt('VRAW_TEST_CR3') or { os.join_path(@VMODROOT, 'IMG_0991.CR3') }
	if !os.exists(path) {
		eprintln('нет тестового CR3, пропуск')
		return
	}
	t, k := file_as_shot(path)!
	assert t >= pipeline.wb_temp_min && t <= pipeline.wb_temp_max
	assert math.abs(k) <= pipeline.wb_tint_max
	mut src := neutral_edit()
	src.wb_shift = WbShift{
		on:    true
		mired: -20
	}
	st := &State{}
	r := src_for_frame(st, path, src, ['color'])!
	assert r.wb_mode == 'custom' && math.abs(r.wb_tint - k) < 0.001
	assert r.wb_temp > t
	file_as_shot('/нет/такого.CR3') or { return }
	assert false
}
