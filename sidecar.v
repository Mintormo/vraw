module main

// Сайдкар: IMG_0991.CR3.vraw.json рядом с RAW. RAW не меняется никогда;
// в сайдкаре - текущие настройки кадра и вся история правок (с позицией,
// куда откатились). Пишется автоматически после каждой правки и перехода
// по истории (sync_sidecar), читается при открытии файла - настройки и
// история восстанавливаются.
//
// Формат - JSON. Настройки кадра в «файловом» виде - SideState (только
// исходные значения, массивы списками); здесь же перевод SideState <->
// EditState. Версия 2 (с 01.11.2026) - компактная и читаемая:
//   {
//     "app": "vraw", "version": 2, "rating": 0, "flag": 0, "current": 2,
//     "state": {"exposure": -0.28},
//     "history": [
//       {"name": "Открыт файл", "state": {}},
//       {"name": "Экспозиция -0.28", "key": "exposure", "state": {"exposure": -0.28}}
//     ]
//   }
// В настройках - только поля, отличные от side_defaults (отсутствует -
// значит по умолчанию), числа - до 6 значащих цифр, точки кривых - парами
// [x, y], запись истории - одной строкой. Каждая запись хранит свои
// настройки целиком (не разницу с предыдущей): испорченная запись не
// тянет за собой остальные. Версия 3 (13.11.2026, sidecar_strokes.v) -
// то же, но мазки кисти один раз, в таблице "strokes", а в настройках -
// их номера; без мазков файл пишется версией 2. Версия 1 (до 01.11.2026:
// все поля, отступ на каждое значение - в 15-30 раз больше) читается
// (SideFile), при первой правке файл перезаписывается заново.
import os
import math
import strings
import json2
import vgui
import pipeline
import lens
import i18n

const sidecar_ext = '.vraw.json'
const sidecar_version = 3
fn sidecar_path(raw_path string) string {
	return raw_path + sidecar_ext
}

// SideState - настройки кадра в файле: только исходные значения (точки
// кривых, а не таблицы - они производные), массивы - списками. Имена
// полей - это ключи JSON, менять нельзя (старые сайдкары). Значений по
// умолчанию в структуре нет (`[][]T{len: 4, init: ...}` в поле ломает
// C-кодоген V внутри json2) - они в side_defaults.
struct SideState {
	exposure      f32
	shadows       f32
	contrast      f32
	saturation    f32
	eq            []f32 // 5 полос тон-эквалайзера, EV
	sh_shadows    f32
	sh_highlights f32
	hsl_hue       []f32 // по 8 диапазонов
	hsl_sat       []f32
	hsl_lum       []f32
	curves        [][]vgui.CurvePoint // точки кривых RGB, R, G, B
	lens_corr     bool
	use_curve     bool
	// Явно скопированная камерная кривая. Пусто - производная от JPEG кадра.
	camera_curve  []f32
	profile       string // стиль проявки (в старых файлах нет - без стиля)
	nr            []f32 // импульсный, яркостный, цветовой, ореолы
	// Баланс белого и резкость (в старых файлах нет: '' - «как снято»,
	// нули - резкость выключена, радиус 0 читается как 1)
	wb_mode       string
	wb_temp       f32
	wb_tint       f32
	sharp_amount  f32
	sharp_radius  f32
	sharp_detail  f32
	sharp_masking f32
	// Удаление дымки (в старых файлах нет: сила 0 - выключено, глубина
	// при нулевой силе 0 читается как 25 - по умолчанию)
	haze       f32
	haze_depth f32
	// Сочность (в старых файлах нет - 0)
	vibrance f32
	// Резкость по каналам и Capture-резкость (в старых файлах нет: по
	// люме, сила 0; радиус 0 читается как 0.75, порог при нулевой силе -
	// как 10)
	sharp_rgb   bool
	dc_amount   f32
	dc_radius   f32
	dc_contrast f32
	// Кадрирование и поворот (в старых файлах нет: без поворота, рамка
	// пуста - весь кадр, свободная пропорция; нули своей пропорции и
	// размеров читаются как 3:2, 1920 x 1080 и 2048)
	rot90         int
	flip_h        bool
	flip_v        bool
	angle         f32
	crop          []f32 // x0, y0, x1, y1 в долях; пусто - весь кадр
	crop_aspect   string
	// Перспектива -100..100 (в старых файлах нет - 0)
	persp_v       f32
	persp_h       f32
	crop_aw       int
	crop_ah       int
	crop_portrait bool
	// Поля размера на выход (size_mode, size_w...) из сайдкаров 30.09.2026
	// json2 при чтении пропускает: размер теперь - настройка экспорта
	// Градиентные фильтры (в старых файлах нет - пусто)
	masks []SideMask
	// Clarity -100..100 (в старых файлах нет - 0)
	clarity f32
	// Текстура -100..100 (в старых файлах нет - 0)
	texture f32
	// Эффекты (pipeline.Effects; в старых файлах нет - выключены, нули
	// формы читаются как значения по умолчанию)
	vig_amount  f32
	vig_mid     f32
	vig_round   f32
	vig_feather f32
	grain       f32
	grain_size  f32
	grain_rough f32
	// Цветокоррекция (pipeline.Grade; в старых файлах нет - пусто, без
	// неё): оттенок, насыщенность, яркость зон теней, средних, светов и
	// общей подряд (12 чисел); смешение 0 без цветокоррекции читается как 50
	grade         []f32
	grade_blend   f32
	grade_balance f32
	// Чёрно-белое (в старых файлах нет - цвет; микшер пуст - нули)
	bw     bool
	bw_mix []f32 // 8 диапазонов, как HSL
	// Удаление пятен (в старых файлах нет - пусто)
	spots []SideSpot
	// Ручная коррекция объектива (lens.Manual; в старых файлах нет -
	// нули, средняя точка 0 без виньетирования читается как 50)
	man_dist     f32
	man_vign     f32
	man_vign_mid f32
	man_ca_r     f32
	man_ca_b     f32
	// Точечный цвет (pipeline.PointColor; в старых файлах нет - пусто)
	pcolor []SidePColor
}

// SidePColor - точка точечного цвета в файле: центр (оттенок в градусах,
// насыщенность и яркость 0..1) и правки
struct SidePColor {
	hue   f32
	sat   f32
	val   f32
	dhue  f32
	dsat  f32
	dlum  f32
	range f32
}

fn side_pcolor(c pipeline.PointColor) SidePColor {
	return SidePColor{c.hue, c.sat, c.val, c.dhue, c.dsat, c.dlum, c.range}
}

// pcolor_of - точка из файла, значения - в пределах ползунков
fn pcolor_of(s SidePColor) pipeline.PointColor {
	return pipeline.PointColor{
		hue:   if s.hue >= 0 && s.hue < 360 { s.hue } else { f32(0) }
		sat:   clamp01f(s.sat)
		val:   clamp01f(s.val)
		dhue:  clampf(s.dhue, -100, 100)
		dsat:  clampf(s.dsat, -100, 100)
		dlum:  clampf(s.dlum, -100, 100)
		range: clamp_pct(s.range)
	}
}

// SideSpot - пятно в файле (pipeline.Spot): режим строкой ('heal' /
// 'clone'), точки - доли кадра до поворота и кадрирования
struct SideSpot {
	x       f32
	y       f32
	sx      f32
	sy      f32
	r       f32
	feather f32
	opacity f32
	mode    string
}

// SideMask - градиентный фильтр в файле (pipeline.Mask): вид строкой
// ('linear' / 'radial'), точки - доли кадра до поворота и кадрирования
struct SideMask {
	kind       string
	on         bool
	ax         f32
	ay         f32
	bx         f32
	by         f32
	rx         f32
	ry         f32
	angle      f32
	feather    f32
	invert     bool
	// Ограничение диапазоном (в старых файлах нет: выключено, нули
	// диапазона читаются как значения по умолчанию)
	lum_on     bool
	lum_lo     f32
	lum_hi     f32
	lum_soft   f32
	col_on     bool
	hue        f32
	hue_w      f32
	exposure   f32
	contrast   f32
	highlights f32
	shadows    f32
	saturation f32
	temp       f32
	tint       f32
	clarity    f32 // в старых файлах нет - 0
	sharpness  f32 // в старых файлах нет - 0
	// Части (сложение масок; в старых файлах нет - пусто): вид и
	// операция строками
	parts []SidePart
	// Кисть: мазки основы и автомаска (в старых файлах нет - пусто, выкл)
	strokes []SideStroke
	auto    bool
	// Расширить / сузить и имя (в старых файлах нет - 0 и по виду)
	grow f32
	name string
	// Многоугольник: вершины (в старых файлах нет - пусто)
	pts []f32
}

// SidePart - часть фильтра в файле (pipeline.MaskPart)
struct SidePart {
	kind    string
	op      string
	ax      f32
	ay      f32
	bx      f32
	by      f32
	rx      f32
	ry      f32
	angle   f32
	feather f32
	invert  bool
	strokes []SideStroke
	auto    bool
	pts     []f32 // многоугольник: вершины (в старых файлах нет - пусто)
}

fn side_part(p pipeline.MaskPart) SidePart {
	return SidePart{
		kind:    kind_str(p.kind)
		op:      match p.op {
			.add { 'add' }
			.subtract { 'subtract' }
			.intersect { 'intersect' }
		}
		ax:      p.ax
		ay:      p.ay
		bx:      p.bx
		by:      p.by
		rx:      p.rx
		ry:      p.ry
		angle:   p.angle
		feather: p.feather
		invert:  p.invert
		strokes: p.strokes.map(side_stroke(it))
		auto:    p.auto
		pts:     p.pts.clone()
	}
}

// part_of - часть из файла; неизвестная операция - вычесть
fn part_of(s SidePart) pipeline.MaskPart {
	lim := fn (v f32, l f32) f32 {
		return if v < -l { -l } else if v > l { l } else { v }
	}
	return pipeline.MaskPart{
		kind:    kind_of(s.kind)
		op:      match s.op {
			'add' { pipeline.MaskOp.add }
			'intersect' { pipeline.MaskOp.intersect }
			else { pipeline.MaskOp.subtract }
		}
		ax:      s.ax
		ay:      s.ay
		bx:      s.bx
		by:      s.by
		rx:      lim(s.rx, 10)
		ry:      lim(s.ry, 10)
		angle:   s.angle
		feather: lim(s.feather, 100)
		invert:  s.invert
		strokes: s.strokes.map(stroke_of(it))
		auto:    s.auto
		pts:     poly_pts_of(s.pts)
	}
}

// poly_pts_of - вершины многоугольника из файла: пары, в пределах кадра с
// запасом (ручку можно вынести за край), нечётная - отбрасывается
fn poly_pts_of(p []f32) []f32 {
	n := p.len / 2 * 2
	return p[..n].map(clampf(it, -1, 2))
}

// kind_str / kind_of - вид формы строкой (неизвестный - линейный)
fn kind_str(k pipeline.MaskKind) string {
	return match k {
		.linear { 'linear' }
		.radial { 'radial' }
		.brush { 'brush' }
		.polygon { 'polygon' }
	}
}

fn kind_of(s string) pipeline.MaskKind {
	return match s {
		'radial' { pipeline.MaskKind.radial }
		'brush' { pipeline.MaskKind.brush }
		'polygon' { pipeline.MaskKind.polygon }
		else { pipeline.MaskKind.linear }
	}
}

// SideStroke - мазок кисти в файле (pipeline.Stroke)
struct SideStroke {
	pts     []f32
	radius  f32
	feather f32
	flow    f32
	auto    bool  // автомаска (в старых файлах нет - обычный мазок)
	cols    []f32 // автомаска: цвет под кистью, по 3 на точку
}

fn side_stroke(t pipeline.Stroke) SideStroke {
	return SideStroke{
		pts:     t.pts.clone()
		radius:  t.radius
		feather: t.feather
		flow:    t.flow
		auto:    t.auto
		cols:    t.cols.clone()
	}
}

// stroke_of - мазок из файла: нечётная точка отбрасывается, значения - в
// пределах ползунков; цвета не на каждую точку отбрасываются (автомаска
// без них - обычный мазок)
fn stroke_of(s SideStroke) pipeline.Stroke {
	n := s.pts.len / 2 * 2
	ok := s.cols.len == n / 2 * 3
	return pipeline.Stroke{
		auto:    s.auto && ok
		cols:    if ok { s.cols.clone() } else { []f32{} }
		pts:     s.pts[..n].clone()
		radius:  if s.radius < 0 { f32(0) } else if s.radius > 1 { f32(1) } else { s.radius }
		feather: clamp_pct(s.feather)
		flow:    if s.flow < 0 { f32(0) } else if s.flow > 1 { f32(1) } else { s.flow }
	}
}

fn side_mask(m pipeline.Mask) SideMask {
	return SideMask{
		kind:       kind_str(m.kind)
		on:         m.on
		ax:         m.ax
		ay:         m.ay
		bx:         m.bx
		by:         m.by
		rx:         m.rx
		ry:         m.ry
		angle:      m.angle
		feather:    m.feather
		invert:     m.invert
		lum_on:     m.lum_on
		lum_lo:     m.lum_lo
		lum_hi:     m.lum_hi
		lum_soft:   m.lum_soft
		col_on:     m.col_on
		hue:        m.hue
		hue_w:      m.hue_w
		exposure:   m.exposure
		contrast:   m.contrast
		highlights: m.highlights
		shadows:    m.shadows
		saturation: m.saturation
		temp:       m.temp
		tint:       m.tint
		clarity:    m.clarity
		sharpness:  m.sharpness
		parts:      m.parts.map(side_part(it))
		strokes:    m.strokes.map(side_stroke(it))
		auto:       m.auto
		grow:       m.grow
		name:       m.name
		pts:        m.pts.clone()
	}
}

fn side_spot(p pipeline.Spot) SideSpot {
	return SideSpot{
		x:       p.x
		y:       p.y
		sx:      p.sx
		sy:      p.sy
		r:       p.r
		feather: p.feather
		opacity: p.opacity
		mode:    if p.mode == .clone { 'clone' } else { 'heal' }
	}
}

// spot_of - пятно из файла: радиус и проценты - в пределах ползунков,
// центры - в кадре
fn spot_of(s SideSpot) pipeline.Spot {
	return pipeline.Spot{
		x:       clampf(s.x, 0, 1)
		y:       clampf(s.y, 0, 1)
		sx:      clampf(s.sx, 0, 1)
		sy:      clampf(s.sy, 0, 1)
		r:       clampf(s.r, pipeline.spot_r_min, pipeline.spot_r_max)
		feather: clamp_pct(s.feather)
		opacity: clamp_pct(s.opacity)
		mode:    if s.mode == 'clone' { .clone } else { .heal }
	}
}

// clamp_persp - перспектива в пределах ползунка (-100..100)
fn clamp_persp(v f32) f32 {
	return if v < -100 { -100 } else if v > 100 { 100 } else { v }
}

fn clamp_pct(v f32) f32 {
	return if v < 0 { 0 } else if v > 100 { 100 } else { v }
}

// mask_of - фильтр из файла; значения правок - в пределах ползунков
fn mask_of(s SideMask) pipeline.Mask {
	c := fn (v f32, lim f32) f32 {
		return if v < -lim { -lim } else if v > lim { lim } else { v }
	}
	return pipeline.Mask{
		kind:       kind_of(s.kind)
		on:         s.on
		ax:         s.ax
		ay:         s.ay
		bx:         s.bx
		by:         s.by
		rx:         c(s.rx, 10)
		ry:         c(s.ry, 10)
		angle:      s.angle
		feather:    c(s.feather, 100)
		invert:     s.invert
		lum_on:     s.lum_on
		lum_lo:     if s.lum_on || s.lum_hi > 0 { clamp_pct(s.lum_lo) } else { f32(0) }
		lum_hi:     if s.lum_on || s.lum_hi > 0 { clamp_pct(s.lum_hi) } else { f32(100) }
		lum_soft:   if s.lum_on || s.lum_soft > 0 { c(s.lum_soft, 50) } else { f32(10) }
		col_on:     s.col_on
		hue:        if s.hue >= 0 && s.hue < 360 { s.hue } else { f32(0) }
		hue_w:      if s.hue_w >= 5 { c(s.hue_w, 90) } else { f32(30) }
		exposure:   c(s.exposure, 4)
		contrast:   c(s.contrast, 100)
		highlights: c(s.highlights, 100)
		shadows:    c(s.shadows, 100)
		saturation: c(s.saturation, 100)
		temp:       c(s.temp, 100)
		tint:       c(s.tint, 100)
		clarity:    c(s.clarity, 100)
		sharpness:  c(s.sharpness, 100)
		parts:      s.parts.map(part_of(it))
		strokes:    s.strokes.map(stroke_of(it))
		auto:       s.auto
		grow:       c(s.grow, 100)
		name:       clean_mask_name(s.name)
		pts:        poly_pts_of(s.pts)
	}
}

// validate - размеры массивов (испорченный или чужой файл - ошибка, а не
// выход за границы при применении)
fn (s SideState) validate() ! {
	if s.eq.len != 5 || s.hsl_hue.len != 8 || s.hsl_sat.len != 8 || s.hsl_lum.len != 8
		|| s.nr.len != 4 || s.curves.len != 4 || (s.crop.len != 0 && s.crop.len != 4)
		|| (s.grade.len != 0 && s.grade.len != 3 * pipeline.grade_zones)
		|| (s.bw_mix.len != 0 && s.bw_mix.len != 8)
		|| (s.camera_curve.len != 0 && s.camera_curve.len != 256) {
		return error(i18n.tr('неверный размер массивов настроек'))
	}
	// С допуском: доли у края кадра - 1 ± погрешность f32
	if s.crop.len == 4 && !(s.crop[0] >= -0.001 && s.crop[0] < s.crop[2] && s.crop[2] <= 1.001
		&& s.crop[1] >= -0.001 && s.crop[1] < s.crop[3] && s.crop[3] <= 1.001) {
		return error(i18n.tr('неверная рамка кадрирования'))
	}
	for c in s.curves {
		if c.len < 2 {
			return error(i18n.tr('в кривой меньше двух точек'))
		}
	}
}

struct SideEntry {
	name  string
	key   string
	state SideState
}

// SideFile - документ сайдкара версии 1 (только чтение старых файлов,
// decode_sidecar_v1): все поля настроек в каждой записи. state (=
// history[current].state) - и в версии 2 отдельно, чтобы пакетной
// обработке и копированию настроек не разбирать историю. Поле
// camera_curve из старых сайдкаров (его читал убранный консольный vraw)
// json2 при чтении пропускает. Рейтинг, флажок и позиция - в начале
// документа (с 03.10.2026): ленте при открытии папки хватает первых строк
// файла (read_side_head), разбирать историю не нужно.
struct SideFile {
mut:
	app     string = 'vraw'
	version int    = 1
	rating  int // звёзды 0..5 (отбор, вне истории правок)
	flag    int // 1 - отобран, -1 - отклонён, 0 - нет
	current int
	state   SideState
	history []SideEntry
}

// Mark - пометка отбора кадра: звёзды и флажок. Не правка (в историю не
// идёт), но живёт в том же сайдкаре.
struct Mark {
	rating int // 0..5
	flag   int // 1 - отобран, -1 - отклонён, 0 - нет
}

// side_state - настройки снимка в формате файла (без производных полей)
fn side_state(e EditState) SideState {
	p := e.params
	return SideState{
		exposure:      p.exposure
		shadows:       p.shadows
		contrast:      p.contrast
		saturation:    p.saturation
		eq:            p.eq[..].clone()
		sh_shadows:    p.sh_shadows
		sh_highlights: p.sh_highlights
		hsl_hue:       p.hsl_hue[..].clone()
		hsl_sat:       p.hsl_sat[..].clone()
		hsl_lum:       p.hsl_lum[..].clone()
		curves:        e.curve_pts.map(it.clone())
		lens_corr:     e.lens_corr
		use_curve:     e.use_curve
		camera_curve:  e.camera_curve.clone()
		profile:       e.profile
		nr:            e.nr[..].clone()
		wb_mode:       e.wb_mode
		wb_temp:       e.wb_temp
		wb_tint:       e.wb_tint
		sharp_amount:  p.sharp.amount
		sharp_radius:  p.sharp.radius
		sharp_detail:  p.sharp.detail
		sharp_masking: p.sharp.masking
		haze:          p.haze
		haze_depth:    p.haze_depth
		vibrance:      p.vibrance
		sharp_rgb:     p.sharp.rgb
		dc_amount:     p.sharp.dc_amount
		dc_radius:     p.sharp.dc_radius
		dc_contrast:   p.sharp.dc_contrast
		rot90:         e.geom.rot90
		flip_h:        e.geom.flip_h
		flip_v:        e.geom.flip_v
		angle:         e.geom.angle
		crop:          [e.geom.x0, e.geom.y0, e.geom.x1, e.geom.y1]
		persp_v:       e.geom.pv
		persp_h:       e.geom.ph
		crop_aspect:   e.crop_aspect
		crop_aw:       e.crop_aw
		crop_ah:       e.crop_ah
		crop_portrait: e.crop_portrait
		masks:         p.masks.map(side_mask(it))
		clarity:       p.clarity
		texture:       p.texture
		vig_amount:    p.fx.vig_amount
		vig_mid:       p.fx.vig_mid
		vig_round:     p.fx.vig_round
		vig_feather:   p.fx.vig_feather
		grain:         p.fx.grain
		grain_size:    p.fx.grain_size
		grain_rough:   p.fx.grain_rough
		grade:         side_grade(p.grade)
		grade_blend:   p.grade.blend
		grade_balance: p.grade.balance
		bw:            p.bw
		bw_mix:        p.bw_mix[..].clone()
		spots:         e.spots.map(side_spot(it))
		man_dist:      e.lman.dist
		man_vign:      e.lman.vign
		man_vign_mid:  e.lman.vign_mid
		man_ca_r:      e.lman.ca_r
		man_ca_b:      e.lman.ca_b
		pcolor:        p.pcolor.map(side_pcolor(it))
	}
}

// side_grade - зоны цветокоррекции списком (пусто - её нет)
fn side_grade(g pipeline.Grade) []f32 {
	if !g.active() {
		return []f32{}
	}
	mut a := []f32{cap: 3 * pipeline.grade_zones}
	for z in g.zones {
		a << z.hue
		a << z.sat
		a << z.lum
	}
	return a
}

// grade_of - цветокоррекция из файла (значения - в пределах ползунков)
fn grade_of(s SideState) pipeline.Grade {
	mut g := pipeline.Grade{
		balance: clampf(s.grade_balance, -100, 100)
	}
	if s.grade.len == 3 * pipeline.grade_zones {
		for i in 0 .. pipeline.grade_zones {
			g.zones[i] = pipeline.GradeZone{
				hue: clampf(s.grade[3 * i], 0, 360)
				sat: clampf(s.grade[3 * i + 1], 0, 100)
				lum: clampf(s.grade[3 * i + 2], -100, 100)
			}
		}
	}
	if g.active() || s.grade_blend > 0 {
		g.blend = clampf(s.grade_blend, 0, 100)
	}
	return g
}

// side_fx - эффекты из файла: в старом файле полей нет (нули) - форма по
// умолчанию; у выключенного эффекта нулевая форма - тоже по умолчанию
fn side_fx(s SideState) pipeline.Effects {
	d := pipeline.Effects{}
	vig := s.vig_amount != 0
	gr := s.grain != 0
	return pipeline.Effects{
		vig_amount:  s.vig_amount
		vig_mid:     if vig || s.vig_mid > 0 { s.vig_mid } else { d.vig_mid }
		vig_round:   s.vig_round
		vig_feather: if vig || s.vig_feather > 0 { s.vig_feather } else { d.vig_feather }
		grain:       s.grain
		grain_size:  if gr || s.grain_size > 0 { s.grain_size } else { d.grain_size }
		grain_rough: if gr || s.grain_rough > 0 { s.grain_rough } else { d.grain_rough }
	}
}

// edit_state - обратно в EditState с проверкой размеров массивов.
// Производные поля (params.curve, tc_*, wb) заполняет with_derived.
fn edit_state(s SideState) !EditState {
	s.validate()!
	mut e := EditState{
		params:    pipeline.Params{
			exposure:      s.exposure
			shadows:       s.shadows
			contrast:      s.contrast
			saturation:    s.saturation
			vibrance:      s.vibrance
			sh_shadows:    s.sh_shadows
			sh_highlights: s.sh_highlights
			clarity:       s.clarity
			texture:       s.texture
			fx:            side_fx(s)
			grade:         grade_of(s)
			bw:            s.bw
			haze:          s.haze
			haze_depth:    if s.haze_depth > 0 || s.haze != 0 { s.haze_depth } else { f32(25) }
			masks:         s.masks.map(mask_of(it))
			sharp:         pipeline.Sharpen{
				amount:      s.sharp_amount
				radius:      if s.sharp_radius > 0 { s.sharp_radius } else { f32(1.0) }
				detail:      s.sharp_detail
				masking:     s.sharp_masking
				rgb:         s.sharp_rgb
				dc_amount:   s.dc_amount
				dc_radius:   if s.dc_radius > 0 { s.dc_radius } else { f32(0.75) }
				dc_contrast: if s.dc_contrast > 0 || s.dc_amount > 0 {
					s.dc_contrast
				} else {
					f32(10)
				}
			}
			pcolor:        s.pcolor#[..pipeline.pcolor_max].map(pcolor_of(it))
		}
		lens_corr: s.lens_corr
		use_curve: s.use_curve
		camera_curve: s.camera_curve.clone()
		profile:   if s.profile in pipeline.style_keys { s.profile } else { '' }
		wb_mode:   s.wb_mode
		wb_temp:   s.wb_temp
		wb_tint:   s.wb_tint
		geom:      pipeline.Geom{
			rot90:  ((s.rot90 % 4) + 4) % 4
			flip_h: s.flip_h
			flip_v: s.flip_v
			angle:  if math.abs(s.angle) <= pipeline.geom_angle_max { s.angle } else { f32(0) }
			x0:     if s.crop.len == 4 { clamp01f(s.crop[0]) } else { f32(0) }
			y0:     if s.crop.len == 4 { clamp01f(s.crop[1]) } else { f32(0) }
			x1:     if s.crop.len == 4 { clamp01f(s.crop[2]) } else { f32(1) }
			y1:     if s.crop.len == 4 { clamp01f(s.crop[3]) } else { f32(1) }
			pv:     clamp_persp(s.persp_v)
			ph:     clamp_persp(s.persp_h)
		}
		crop_aspect:   if s.crop_aspect in crop_aspects { s.crop_aspect } else { '' }
		crop_aw:       if s.crop_aw > 0 { s.crop_aw } else { 3 }
		crop_ah:       if s.crop_ah > 0 { s.crop_ah } else { 2 }
		crop_portrait: s.crop_portrait
		spots:         s.spots.map(spot_of(it))
		lman:          lens.Manual{
			dist:     clamp_persp(s.man_dist)
			vign:     clamp_persp(s.man_vign)
			vign_mid: if s.man_vign_mid > 0 || s.man_vign != 0 { clamp_pct(s.man_vign_mid) } else { f32(50) }
			ca_r:     clamp_persp(s.man_ca_r)
			ca_b:     clamp_persp(s.man_ca_b)
		}
	}
	for i in 0 .. 5 {
		e.params.eq[i] = s.eq[i]
	}
	for i in 0 .. 8 {
		e.params.hsl_hue[i] = s.hsl_hue[i]
		e.params.hsl_sat[i] = s.hsl_sat[i]
		e.params.hsl_lum[i] = s.hsl_lum[i]
		if s.bw_mix.len == 8 {
			e.params.bw_mix[i] = clampf(s.bw_mix[i], -100, 100)
		}
	}
	for i in 0 .. 4 {
		e.nr[i] = s.nr[i]
	}
	for c in s.curves {
		e.curve_pts << c.clone()
	}
	return e
}

// encode_sidecar - история State как JSON-документ сайдкара
fn encode_sidecar(st &State) string {
	return encode_history(st.history, st.hist_pos, st.mark)
}

// encode_history - история и текущая позиция как JSON-документ сайдкара
// версии 2 (и для кадра, который не открыт: вставка настроек, presets.v).
// Рейтинг, флажок и позиция - во второй строке: ленте хватает начала
// файла (read_side_head).
fn encode_history(history []HistEntry, pos int, mark Mark) string {
	defs := side_obj(side_defaults())
	mut entries := []string{cap: history.len}
	mut cur := ''
	mut table := StrokeTable{}
	for i, h in history {
		state := state_line(h.state, defs, mut table)
		if i == pos {
			cur = state
		}
		mut e := '{"name": ${json2.encode(h.name)}'
		if h.key != '' {
			e += ', "key": ${json2.encode(h.key)}'
		}
		entries << e + ', "state": ${state}}'
	}
	mut b := strings.new_builder(256 + 128 * history.len)
	// Без мазков - версия 2 (её читает и прежний vraw), с ними - 3
	version := if table.lines.len > 0 { sidecar_version } else { 2 }
	b.write_string('{\n  "app": "vraw", "version": ${version}, "rating": ${mark.rating}, ')
	b.write_string('"flag": ${mark.flag}, "current": ${pos},\n')
	if table.lines.len > 0 {
		b.write_string('  "strokes": [\n    ')
		b.write_string(table.lines.join(',\n    '))
		b.write_string('\n  ],\n')
	}
	b.write_string('  "state": ${cur},\n  "history": [\n    ')
	b.write_string(entries.join(',\n    '))
	b.write_string('\n  ]\n}\n')
	return b.str()
}

// side_defaults - настройки по умолчанию ФОРМАТА версии 2: поля, равные
// им, в файл не пишутся, отсутствующие читаются так. Менять нельзя -
// записанные файлы прочитались бы иначе (новое поле добавлять можно - со
// значением, которое старые файлы и так подразумевают). Сейчас совпадает
// с side_state(neutral_edit()) (тест test_sidecar_defaults_neutral), так что
// у нетронутого снимка настройки пустые - «{}».
fn side_defaults() SideState {
	return SideState{
		saturation:   1
		eq:           []f32{len: 5}
		hsl_hue:      []f32{len: 8}
		hsl_sat:      []f32{len: 8}
		hsl_lum:      []f32{len: 8}
		curves:       [][]vgui.CurvePoint{len: 4, init: identity_curve()}
		camera_curve: []f32{}
		lens_corr:    true
		use_curve:    true
		nr:           []f32{len: 4}
		sharp_radius: 1
		haze_depth:   25
		dc_radius:    0.75
		dc_contrast:  10
		crop:         [f32(0), 0, 1, 1]
		crop_aw:      3
		crop_ah:      2
		vig_mid:      50
		vig_feather:  50
		grain_size:   25
		grain_rough:  50
		grade_blend:  50
		bw_mix:       []f32{len: 8}
		man_vign_mid: 50
	}
}

// side_obj - настройки объектом JSON в виде файла v2: числа округлены до
// 6 значащих цифр, точки кривых - парами [x, y]
fn side_obj(s SideState) map[string]json2.Any {
	a := json2.decode[json2.Any](json2.encode(s)) or { return map[string]json2.Any{} }
	mut m := round_any(a).as_map()
	// Пустая кривая не является настройкой и не должна раздувать старые
	// сайдкары. Непустая записывается только после явного копирования.
	if s.camera_curve.len == 0 {
		m.delete('camera_curve')
	}
	if c := m['curves'] {
		mut cs := []json2.Any{}
		for pts in c.as_array() {
			cs << json2.Any(pts.as_array().map(pt_pair(it)))
		}
		m['curves'] = json2.Any(cs)
	}
	return m
}

// pt_pair - точка кривой {"x": .., "y": ..} парой [x, y]
fn pt_pair(p json2.Any) json2.Any {
	m := p.as_map()
	return json2.Any([m['x'] or { json2.Any(0) }, m['y'] or { json2.Any(0) }])
}

// pair_pt - обратно: пара [x, y] - точкой {"x": .., "y": ..} (не пара -
// как есть: разбор SideState отвергнет)
fn pair_pt(p json2.Any) json2.Any {
	if p is []json2.Any && p.len == 2 {
		return json2.Any({
			'x': p[0]
			'y': p[1]
		})
	}
	return p
}

// side_sparse - настройки без полей, равных умолчанию (defs - side_obj
// от side_defaults)
fn side_sparse(s SideState, defs map[string]json2.Any) map[string]json2.Any {
	mut r := map[string]json2.Any{}
	for k, v in side_obj(s) {
		if d := defs[k] {
			if d.json_str() == v.json_str() {
				continue
			}
		}
		r[k] = v
	}
	return r
}

// side_from_obj - SideState из настроек файла v2: умолчания, поверх -
// поля файла (чужие ключи разбор пропускает, неверные типы - ошибка)
fn side_from_obj(obj json2.Any, defs map[string]json2.Any) !SideState {
	if obj !is map[string]json2.Any {
		return error(i18n.tr('пустая или испорченная история'))
	}
	mut m := defs.clone()
	for k, v in obj.as_map() {
		m[k] = v
	}
	if c := m['curves'] {
		mut cs := []json2.Any{}
		for pts in c.as_array() {
			cs << json2.Any(pts.as_array().map(pair_pt(it)))
		}
		m['curves'] = json2.Any(cs)
	}
	return json2.decode[SideState](json2.encode(json2.Any(m)))!
}

// round_any - числа до 6 значащих цифр (вглубь массивов и
// объектов); json2 читает все числа как f64
fn round_any(a json2.Any) json2.Any {
	return match a {
		f64 {
			json2.Any(round_sig(a))
		}
		[]json2.Any {
			json2.Any(a.map(round_any(it)))
		}
		map[string]json2.Any {
			mut r := map[string]json2.Any{}
			for k, v in a {
				r[k] = round_any(v)
			}
			json2.Any(r)
		}
		else {
			a
		}
	}
}

// round_sig - 6 значащих цифр: убирает шум f32 (1.5500001 -> 1.55);
// точность 1e-6 - ниже любой видимой разницы
fn round_sig(v f64) f64 {
	if v == 0 || math.is_nan(v) || math.is_inf(v, 0) {
		return v
	}
	return '${v:.6g}'.f64()
}

// any_line - JSON одной строкой с пробелами после «,» и «:» (как пишет
// человек; json2.encode без prettify пробелов не ставит)
fn any_line(a json2.Any) string {
	match a {
		map[string]json2.Any {
			mut parts := []string{cap: a.len}
			for k, v in a {
				parts << '${json2.encode(k)}: ${any_line(v)}'
			}
			return '{' + parts.join(', ') + '}'
		}
		[]json2.Any {
			return '[' + a.map(any_line(it)).join(', ') + ']'
		}
		else {
			return a.json_str()
		}
	}
}

// LoadedSidecar - прочитанный сайдкар: снимки ещё без производных полей
struct LoadedSidecar {
mut:
	history []HistEntry
	current int
	mark    Mark
}

// decode_sidecar - сайдкар из JSON с проверкой: чужой файл, новая
// версия, испорченная история или массивы - ошибка. Версия 1 - полным
// разбором SideFile, 2 - через json2.Any с умолчаниями (side_from_obj).
fn decode_sidecar(text string) !LoadedSidecar {
	root := json2.decode[json2.Any](text) or { return error(i18n.tr('не JSON сайдкара vraw')) }
	if root !is map[string]json2.Any {
		return error(i18n.tr('не JSON сайдкара vraw'))
	}
	m := root.as_map()
	app := m['app'] or { json2.Any('') }
	if app !is string || app.str() != 'vraw' {
		return error(i18n.tr('не сайдкар vraw'))
	}
	version := (m['version'] or { json2.Any(0) }).int()
	if version > sidecar_version {
		return error(i18n.trf('версия {0} новее программы', '${version}'))
	}
	if version < 2 {
		mut v1 := decode_sidecar_v1(text)!
		share_strokes(mut v1.history)
		return v1
	}
	hist := m['history'] or { json2.Any(0) }
	current := (m['current'] or { json2.Any(-1) }).int()
	if hist !is []json2.Any || hist.as_array().len == 0 || current < 0
		|| current >= hist.as_array().len {
		return error(i18n.tr('пустая или испорченная история'))
	}
	defs := side_obj(side_defaults())
	table := stroke_table_of(m['strokes'] or { json2.Any(0) })!
	mut hs := []HistEntry{}
	for h in hist.as_array() {
		if h !is map[string]json2.Any {
			return error(i18n.tr('пустая или испорченная история'))
		}
		hm := h.as_map()
		hs << HistEntry{
			name:  (hm['name'] or { json2.Any('') }).str()
			key:   (hm['key'] or { json2.Any('') }).str()
			state: state_of_obj(hm['state'] or { json2.Any(map[string]json2.Any{}) }, defs,
				table)!
		}
	}
	if table.len == 0 {
		share_strokes(mut hs) // версия 2: мазки записаны в каждой записи
	}
	return LoadedSidecar{
		history: hs
		current: current
		mark:    clamp_mark((m['rating'] or { json2.Any(0) }).int(), (m['flag'] or { json2.Any(0) }).int())
	}
}

// decode_sidecar_v1 - сайдкар версии 1 (до 01.11.2026): SideFile, все
// поля; отсутствующие поля - нули (их читает edit_state, как в старых
// файлах)
fn decode_sidecar_v1(text string) !LoadedSidecar {
	// camera_curve в старом v1 был производным полем и мог иметь любой
	// размер. Удаляем его до разбора нового SideState, где поле валидируется.
	mut root := (json2.decode[json2.Any](text) or {
		return error(i18n.tr('не JSON сайдкара vraw'))
	}).as_map().clone()
	if state := root['state'] {
		if state is map[string]json2.Any {
			mut sm := state.clone()
			sm.delete('camera_curve')
			root['state'] = json2.Any(sm)
		}
	}
	if history := root['history'] {
		if history is []json2.Any {
			mut hs := history.clone()
			for i, item in hs {
				if item is map[string]json2.Any {
					mut hm := item.clone()
					if st := hm['state'] {
						if st is map[string]json2.Any {
							mut sm := st.clone()
							sm.delete('camera_curve')
							hm['state'] = json2.Any(sm)
						}
					}
					hs[i] = json2.Any(hm)
				}
			}
			root['history'] = json2.Any(hs)
		}
	}
	f := json2.decode[SideFile](json2.encode(json2.Any(root))) or {
		return error(i18n.tr('не JSON сайдкара vraw'))
	}
	if f.history.len == 0 || f.current < 0 || f.current >= f.history.len {
		return error(i18n.tr('пустая или испорченная история'))
	}
	mut hs := []HistEntry{}
	for h in f.history {
		hs << HistEntry{
			name:  h.name
			key:   h.key
			state: edit_state(h.state)!
		}
	}
	return LoadedSidecar{
		history: hs
		current: f.current
		mark:    clamp_mark(f.rating, f.flag)
	}
}

// clamp_mark - пометка из файла в допустимых пределах
fn clamp_mark(rating int, flag int) Mark {
	return Mark{
		rating: if rating < 0 { 0 } else if rating > 5 { 5 } else { rating }
		flag:   if flag > 0 { 1 } else if flag < 0 { -1 } else { 0 }
	}
}

// SideHead - начало сайдкара для ленты: пометка и есть ли правки
// (current > 0 - настройки отличаются от «Открыт файл»)
struct SideHead {
	mark   Mark
	edited bool
}

// SideMarks - то же полным разбором (сайдкары до 03.10.2026: «current»
// стоял после настроек); остальные поля json2 пропускает
struct SideMarks {
	app     string
	rating  int
	flag    int
	current int
}

// head_int - целое значение ключа «"key": N» в начале JSON
fn head_int(head string, key string) ?int {
	k := '"${key}":'
	i := head.index(k) or { return none }
	mut j := i + k.len
	for j < head.len && head[j] == ` ` {
		j++
	}
	mut e := j
	if e < head.len && head[e] == `-` {
		e++
	}
	for e < head.len && head[e] >= `0` && head[e] <= `9` {
		e++
	}
	if e == j || (e == j + 1 && head[j] == `-`) || e >= head.len {
		return none // число могло оборваться на краю прочитанного
	}
	return head[j..e].int()
}

// read_side_head - пометка и признак правок кадра по его сайдкару:
// первые полкилобайта (~20 мкс), у старого файла - полный разбор
// (~0.6 мс на 100 КБ). Нет файла или он испорчен - без пометки и правок.
fn read_side_head(raw_path string) SideHead {
	path := sidecar_path(raw_path)
	mut f := os.open(path) or { return SideHead{} }
	mut buf := []u8{len: 512}
	n := f.read(mut buf) or { 0 }
	f.close()
	head := buf[..n].bytestr()
	if head.contains('"app": "vraw"') {
		if cur := head_int(head, 'current') {
			return SideHead{
				mark:   clamp_mark(head_int(head, 'rating') or { 0 }, head_int(head, 'flag') or { 0 })
				edited: cur > 0
			}
		}
	}
	text := os.read_file(path) or { return SideHead{} }
	m := json2.decode[SideMarks](text) or { return SideHead{} }
	if m.app != 'vraw' {
		return SideHead{}
	}
	return SideHead{
		mark:   clamp_mark(m.rating, m.flag)
		edited: m.current > 0
	}
}

// write_mark - пометка кадра, который не открыт: в его сайдкар (нет
// сайдкара - новый с одной записью «Открыт файл»); испорченный сайдкар
// не перезаписывается
fn write_mark(raw_path string, mark Mark) ! {
	side := sidecar_path(raw_path)
	loaded := load_sidecar(side) or { return error(i18n.trf('сайдкар не прочитан ({0})', '${err.msg()}')) }
	if loaded.history.len == 0 {
		if mark == Mark{} {
			return // сайдкара нет и пометки нет - писать нечего
		}
		write_atomic(side, encode_history([HistEntry{
			name:  i18n.tr('Открыт файл')
			state: neutral_edit()
		}], 0, mark))!
		return
	}
	if loaded.mark == mark {
		return
	}
	write_atomic(side, encode_history(loaded.history, loaded.current, mark))!
}

// load_sidecar читает сайдкар; пустая история - файла нет, ошибка -
// файл есть, но прочитать нельзя (перезапишется при следующей правке).
fn load_sidecar(path string) !LoadedSidecar {
	if !os.exists(path) {
		return LoadedSidecar{}
	}
	text := os.read_file(path)!
	return decode_sidecar(text)!
}

// SideCurrent - текущие настройки кадра по сайдкару (has - сайдкар есть)
struct SideCurrent {
	state   EditState
	current int
	has     bool
}

// load_side_current - только текущие настройки и позиция: миниатюрам,
// пакету, сравнению, предзагрузке история не нужна. Нет файла - has false.
fn load_side_current(path string) !SideCurrent {
	if !os.exists(path) {
		return SideCurrent{}
	}
	text := os.read_file(path)!
	return decode_side_current(text)!
}

// decode_side_current - разбирается только начало файла версий 2 и 3
// (шапка, таблица мазков, "state") - до истории, она больше всего
// остального; иначе (версия 1, чужая разметка) - весь файл
fn decode_side_current(text string) !SideCurrent {
	at := text.index('\n  "history": [') or { -1 }
	if at > 0 {
		head := text[..at].trim_right(' \n,') + '\n}'
		root := json2.decode[json2.Any](head) or { json2.Any(0) }
		if root is map[string]json2.Any {
			m := root.as_map()
			app := (m['app'] or { json2.Any('') }).str()
			version := (m['version'] or { json2.Any(0) }).int()
			cur := (m['current'] or { json2.Any(-1) }).int()
			if app == 'vraw' && version >= 2 && version <= sidecar_version && cur >= 0 {
				if st := m['state'] {
					table := stroke_table_of(m['strokes'] or { json2.Any(0) })!
					return SideCurrent{
						state:   state_of_obj(st, side_obj(side_defaults()), table)!
						current: cur
						has:     true
					}
				}
			}
		}
	}
	full := decode_sidecar(text)!
	if full.history.len == 0 {
		return SideCurrent{}
	}
	return SideCurrent{
		state:   full.history[full.current].state
		current: full.current
		has:     true
	}
}

// sync_sidecar записывает историю и пометку в сайдкар (после правки,
// перехода или пометки). Только что открытый файл без правок и пометки
// сайдкар не создаёт; если сайдкар
// уже есть - он обновляется всегда (откат к «Открыт файл» тоже правка
// состояния). Запись атомарная: временный файл + переименование, чтобы
// сбой посреди записи не оставил обрезанный JSON. Ошибка записи
// (папка только для чтения) показывается один раз на файл.
fn sync_sidecar(mut st State) {
	if st.side_path.len == 0 || st.history.len == 0 {
		return
	}
	// Без правок и пометки сайдкар не создаётся
	if st.history.len == 1 && st.mark == Mark{} && !os.exists(st.side_path) {
		return
	}
	write_atomic(st.side_path, encode_sidecar(st)) or {
		sidecar_error(mut st, err)
		return
	}
	mark_edited(mut st) // отметка «изменён» на миниатюре ленты (при правках)
	sync_thumb(mut st) // кадрирование и поворот - на миниатюре
}

// write_atomic - запись через временный файл и переименование: сбой
// посреди записи не оставит обрезанный файл
fn write_atomic(path string, text string) ! {
	tmp := path + '.tmp'
	os.write_file(tmp, text) or {
		os.rm(tmp) or {}
		return err
	}
	os.mv(tmp, path) or {
		os.rm(tmp) or {}
		return err
	}
}

fn sidecar_error(mut st State, err IError) {
	if st.side_err {
		return
	}
	st.side_err = true
	if !isnil(st.nm) {
		mut nm := st.nm
		nm.show_warning(i18n.trf('Правки не сохранены рядом с RAW: {0}', '${err.msg()}'))
	}
}

fn clamp01f(v f32) f32 {
	return if v < 0 { 0 } else if v > 1 { 1 } else { v }
}

fn clampf(v f32, lo f32, hi f32) f32 {
	return if v < lo { lo } else if v > hi { hi } else { v }
}

// with_derived заполняет производные поля снимка: камерную кривую
// кадра (при use_curve), силу коррекции виньетирования, таблицы кривых из
// точек и матрицу баланса белого по цвету камеры кадра. Нужна снимкам из файла - иначе
// сравнение с живым st.edit (record) всегда давало бы «изменилось».
fn with_derived(e EditState, look CamLook, cam pipeline.CamColor) EditState {
	mut d := e.clone()
	curve := if e.camera_curve.len == 256 { e.camera_curve } else { look.curve }
	d.params.curve = if e.use_curve { curve.clone() } else { []f32{} }
	// Цветовая подгонка относится к исходному JPEG. Для скопированной
	// кривой оставляем цвет текущего кадра, если у него есть JPEG.
	d.params.cam_sat = if e.use_curve && look.curve.len > 0 { look.sat } else { f32(1) }
	d.params.cam_hue = if e.use_curve && look.curve.len > 0 { look.hue.clone() } else { []f32{} }
	d.params.cam_hsat = if e.use_curve && look.curve.len > 0 { look.hsat.clone() } else { []f32{} }
	d.params.style = pipeline.style_by_key(e.profile)
	d.vign = look.vign
	d.lens_zoom = look.zoom
	d.params.tc_rgb = tone_lut(e.curve_pts[0])
	d.params.tc_r = tone_lut(e.curve_pts[1])
	d.params.tc_g = tone_lut(e.curve_pts[2])
	d.params.tc_b = tone_lut(e.curve_pts[3])
	wb_derive(mut d, cam)
	return d
}
