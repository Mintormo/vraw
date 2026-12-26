module raw

import math
import bigbuf
import i18n

// Исходная мозаика сенсора - для обрезанного RAW (rawcrop.v): отсчёты до
// демозаики, уровни и цвет камеры. Только байеровские сенсоры: у X-Trans,
// sRAW, Linear DNG и повёрнутых сенсоров Fuji - ошибка.

@[typedef]
pub struct C.libraw_internal_output_params_t {
	fuji_width u16
}

@[typedef]
pub struct C.libraw_rawdata_t {
	raw_image  &u16
	ph1_cblack voidptr
	ioparams   C.libraw_internal_output_params_t
	color      C.libraw_colordata_t // как после unpack: проявка его не меняет
}

fn C.libraw_COLOR(lr &C.libraw_data_t, row int, col int) int

// crop_mark - начало тега Software обрезанного RAW: по нему vraw узнаёт
// свой файл. Дальше - белый уровень исходного кадра (после вычитания
// чёрного): LibRaw подстраивает его под самый яркий пиксель, и кроп без
// светов вышел бы ярче исходника
const crop_mark = 'vraw raw-crop white='

// crop_software - тег Software обрезанного RAW
pub fn crop_software(white int) string {
	return '${crop_mark}${white}'
}

fn crop_white_of(software string) int {
	return if software.starts_with(crop_mark) { software[crop_mark.len..].int() } else { 0 }
}

// Mosaic - вырезка мозаики в ориентации сенсора. cfa и black - по ячейке
// 2x2 (строка за строкой); pix - вне сборщика, освобождать free()
pub struct Mosaic {
pub:
	x       int // вырезка в видимом кадре сенсора (чётные)
	y       int
	width   int // чётные
	height  int
	cfa     [4]int // 0 R, 1 G, 2 B
	black   [4]int
	white   int // белый уровень вместе с чёрным
	cam_mul [3]f32
	cam_xyz [9]f32
pub mut:
	pix []u16
}

pub fn (mut m Mosaic) free() {
	bigbuf.free(mut m.pix)
}

// sensor_size - видимый кадр в ориентации сенсора (без поворота по flip)
pub fn (d &Developer) sensor_size() (int, int) {
	return if d.flip() & 4 != 0 { d.full_h, d.full_w } else { d.full_w, d.full_h }
}

// sensor_box - прямоугольник кадра в ориентации вывода -> он же в
// ориентации сенсора (как flip_index в LibRaw)
pub fn (d &Developer) sensor_box(x int, y int, w int, h int) (int, int, int, int) {
	sw, sh := d.sensor_size()
	f := d.flip()
	mut a, mut b, mut c, mut e := x, y, w, h
	if f & 4 != 0 {
		a, b, c, e = y, x, h, w
	}
	if f & 2 != 0 {
		b = sh - b - e
	}
	if f & 1 != 0 {
		a = sw - a - c
	}
	return a, b, c, e
}

// white_level - белый уровень последней проявки (после вычитания чёрного)
pub fn (d &Developer) white_level() int {
	return if isnil(d.lr) { 0 } else { int(d.lr.color.maximum) }
}

// mosaic - вырезка мозаики: прямоугольник в ориентации сенсора,
// расширенный до чётных границ (рисунок фильтра не сдвигается)
pub fn (mut d Developer) mosaic(x int, y int, w int, h int) !Mosaic {
	if isnil(d.lr) {
		return error(i18n.tr('файл не открыт'))
	}
	d.unpack()!
	unsupported := i18n.tr('Кроп в DNG доступен только для RAW с байеровским сенсором')
	rd := &d.lr.rawdata
	ip := C.libraw_get_iparams(d.lr)
	if isnil(rd.raw_image) || !isnil(rd.ph1_cblack) || rd.ioparams.fuji_width != 0
		|| ip.colors != 3 || ip.filters < 1000 {
		return error(unsupported)
	}
	// Рисунок фильтра обязан повторяться через 2 (бывает период 8 строк)
	mut cfa := [4]int{}
	mut plane := [4]int{}
	for r in 0 .. 16 {
		for c in 0 .. 2 {
			v := C.libraw_COLOR(d.lr, r, c)
			i := (r & 1) * 2 + c
			if r < 2 {
				plane[i] = v
				cfa[i] = if v == 3 { 1 } else { v }
			} else if v != plane[i] {
				return error(unsupported)
			}
		}
	}
	// Чёрный: общий + по каналу + повторяющийся узор (cblack[4] x [5])
	col := &rd.color
	br := int(col.cblack[4])
	bc := int(col.cblack[5])
	if br > 2 || bc > 2 {
		return error(unsupported)
	}
	mut black := [4]int{}
	for i in 0 .. 4 {
		black[i] = int(col.black) + int(col.cblack[plane[i]])
		if br > 0 && bc > 0 {
			black[i] += int(col.cblack[6 + (i / 2 % br) * bc + i % 2 % bc])
		}
	}
	sw, sh := d.sensor_size()
	x0 := math.max(0, x) & ~1
	y0 := math.max(0, y) & ~1
	cw := (math.min(sw, x + w + 1) & ~1) - x0
	ch := (math.min(sh, y + h + 1) & ~1) - y0
	if cw < mosaic_min || ch < mosaic_min {
		return error(i18n.trf('неверный размер кадра {0}x{1}', '${cw}', '${ch}'))
	}
	pitch := int(d.lr.sizes.raw_pitch) / 2
	left := int(d.lr.sizes.left_margin)
	top := int(d.lr.sizes.top_margin)
	mut pix := bigbuf.new_u16(cw * ch)
	for j in 0 .. ch {
		unsafe {
			vmemcpy(&u16(pix.data) + j * cw, rd.raw_image + (top + y0 + j) * pitch + left + x0,
				cw * 2)
		}
	}
	cd := d.color()
	return Mosaic{
		x:       x0
		y:       y0
		width:   cw
		height:  ch
		cfa:     cfa
		black:   black
		white:   int(col.maximum)
		cam_mul: cd.cam_mul
		cam_xyz: cd.cam_xyz
		pix:     pix
	}
}

// mosaic_min - наименьшая сторона вырезки: на меньшей демозаике не хватает
// соседей, а LibRaw отказывается от крошечных кадров
const mosaic_min = 64
