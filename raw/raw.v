module raw

import i18n

// Обёртка над LibRaw. Ключевое свойство для GUI: один Developer можно
// проявлять повторно с разными параметрами — libraw_unpack выполняется
// один раз, дальше меняются params и перезапускается dcraw_process.

#flag -lraw
#include <libraw/libraw.h>

// Объявляем только те поля C-структур, к которым обращаемся.
// Реальную раскладку C-компилятор берёт из заголовка libraw.
@[typedef]
pub struct C.libraw_output_params_t {
mut:
	half_size      int
	use_camera_wb  int
	user_mul       [4]f32
	no_auto_bright int
	output_bps     int    // бит на канал (vraw всегда берёт 16)
	gamm           [6]f64 // гамма-кривая; [0]=1,[1]=1 - линейный выход
	highlight      int    // пересветы: 0 клип, 1 без клипа, 2 смешение, 3..9 реконструкция
	user_qual      int    // демозаика (DevParams.demosaic)
	user_sat       int    // белый уровень после вычитания чёрного; 0 - из файла
}

@[typedef]
pub struct C.libraw_image_sizes_t {
	width  u16 // видимый размер кадра до half-size, в ориентации сенсора
	height u16
	flip   int // поворот вывода: бит 4 - на 90° (ширина и высота меняются местами)
	// Видимый кадр в буфере сенсора (mosaic.v); raw_pitch - байт в строке
	raw_pitch   u32
	left_margin u16
	top_margin  u16
}

// Встроенные превью файла (у CR3 их три: 160x120, 1620x1080 и полное;
// у полного размер в списке 0x0 - неизвестен до извлечения)
@[typedef]
pub struct C.libraw_thumbnail_item_t {
	twidth  u16
	theight u16
	tlength u32
}

@[typedef]
pub struct C.libraw_thumbnail_list_t {
	thumbcount int
	thumblist  [8]C.libraw_thumbnail_item_t
}

// Цветовые данные камеры (заполняются уже в open - при разборе файла)
@[typedef]
pub struct C.libraw_colordata_t {
	cam_mul [4]f32    // множители ББ «как снято» (R, G, B, G2)
	rgb_cam [3][4]f32 // камера (после ББ) -> линейный sRGB
	cam_xyz [4][3]f32 // XYZ -> камера (Adobe ColorMatrix); нули - камера неизвестна
	black   u32       // уровни (mosaic.v); maximum после проявки - без чёрного
	cblack  [4104]u32 // по каналам, [4] x [5] - узор с [6]
	maximum u32
}

@[typedef]
pub struct C.libraw_data_t {
mut:
	params      C.libraw_output_params_t
	sizes       C.libraw_image_sizes_t
	thumbs_list C.libraw_thumbnail_list_t
	color       C.libraw_colordata_t
	rawdata     C.libraw_rawdata_t
}

@[typedef]
pub struct C.libraw_processed_image_t {
	height    u16
	width     u16
	colors    u16
	bits      u16
	data_size u32
	data      &u8
}

@[typedef]
pub struct C.libraw_iparams_t {
	make     [64]char
	model    [64]char
	software [64]char
	colors   int
	filters  u32 // рисунок Байера; 0 - нет, 9 - X-Trans
}

@[typedef]
pub struct C.libraw_imgother_t {
	iso_speed f32
	shutter   f32 // выдержка, секунды
	aperture  f32
	focal_len f32
	timestamp i64 // time_t: дата съёмки из EXIF (mktime - местное время камеры)
	artist    [64]char
}

@[typedef]
pub struct C.libraw_lensinfo_t {
	LensMake [128]char
	Lens     [128]char
}

fn C.libraw_init(flags u32) &C.libraw_data_t
fn C.libraw_unpack(lr &C.libraw_data_t) int
fn C.libraw_dcraw_process(lr &C.libraw_data_t) int
fn C.libraw_dcraw_make_mem_image(lr &C.libraw_data_t, errc &i32) &C.libraw_processed_image_t
fn C.libraw_dcraw_clear_mem(img &C.libraw_processed_image_t)
fn C.libraw_close(lr &C.libraw_data_t)
fn C.libraw_get_iparams(lr &C.libraw_data_t) &C.libraw_iparams_t
fn C.libraw_get_lensinfo(lr &C.libraw_data_t) &C.libraw_lensinfo_t
fn C.libraw_get_imgother(lr &C.libraw_data_t) &C.libraw_imgother_t
fn C.libraw_unpack_thumb(lr &C.libraw_data_t) int
fn C.libraw_unpack_thumb_ex(lr &C.libraw_data_t, idx int) int
fn C.libraw_dcraw_make_mem_thumb(lr &C.libraw_data_t, errc &i32) &C.libraw_processed_image_t
fn C.libraw_strerror(errorcode int) &char

// LIBRAW_OUT_OF_ORDER_CALL - вызов не в том состоянии конвейера
const libraw_out_of_order_call = -4

fn err_text(code int) string {
	return unsafe { cstring_to_vstring(&char(C.libraw_strerror(code))) }
}

// Параметры проявки (аналоги ключей dcraw). Результат всегда - сырьё
// для собственного пайплайна: 16 бит на канал, линейная гамма, без
// авто-яркости; вся тональная работа - в pipeline.
@[params]
pub struct DevParams {
pub mut:
	half          bool // проявка в половинном размере (быстрое превью)
	use_camera_wb bool = true // баланс белого из камеры (-w)
	// highlight: работа с пересветами (аналог dcraw -H).
	// 0 - клип (дефолт), 1 - без клипа, 2 - смешение (blend),
	// 3..9 - реконструкция (меньше - белее, больше - цветнее).
	highlight int
	// demosaic: алгоритм демозаики LibRaw (user_qual): -1 - по умолчанию
	// (AHD), 0 линейный, 1 VNG, 2 PPG, 3 AHD, 4 DCB, 11 DHT, 12 AAHD.
	// В half-size демозаики нет (пиксель - ячейка 2×2), там не действует.
	demosaic int = -1
	// Общий ББ опорного кадра серии. Нули - штатный выбор LibRaw.
	white_balance [4]f32
}

// Developer держит открытый RAW-файл и позволяет проявлять его
// многократно с разными параметрами.
@[heap]
pub struct Developer {
mut:
	lr       &C.libraw_data_t = unsafe { nil }
	unpacked bool
	// Полный размер кадра в ориентации вывода - снимается в open():
	// после half-проявки LibRaw держит в sizes уже уменьшенные значения
	full_w int
	full_h int
	// Обрезанный RAW (mosaic.v): белый уровень исходного кадра, 0 - обычный
	crop_white int
pub:
	path string
}

// Результат проявки (16-битный линейный RGB). Владеет C-буфером LibRaw —
// после использования обязателен вызов free().
pub struct DevImage {
pub:
	width  int
	height int
	colors int
	bits   int // бит на канал (16)
mut:
	img &C.libraw_processed_image_t = unsafe { nil }
}

pub fn open(path string) !&Developer {
	lr := C.libraw_init(0)
	if isnil(lr) {
		return error(i18n.tr('не удалось инициализировать LibRaw'))
	}
	code := open_path(lr, path)
	if code != 0 {
		C.libraw_close(lr)
		return error(i18n.trf('открытие «{0}»: {1}', '${path}', '${err_text(code)}'))
	}
	ip := C.libraw_get_iparams(lr)
	mut fw := int(lr.sizes.width)
	mut fh := int(lr.sizes.height)
	if lr.sizes.flip & 4 != 0 {
		fw, fh = fh, fw
	}
	return &Developer{
		lr:         lr
		path:       path
		full_w:     fw
		full_h:     fh
		crop_white: crop_white_of(unsafe { cstring_to_vstring(&char(&ip.software[0])) })
	}
}

// unpack - распаковка сырья, один раз на файл
fn (mut d Developer) unpack() ! {
	if d.unpacked {
		return
	}
	code := C.libraw_unpack(d.lr)
	if code != 0 {
		return error(i18n.trf('распаковка RAW: {0}', '${err_text(code)}'))
	}
	d.unpacked = true
}

pub fn (mut d Developer) develop(p DevParams) !DevImage {
	if isnil(d.lr) {
		return error(i18n.tr('файл не открыт'))
	}
	unsafe {
		d.lr.params.use_camera_wb = if p.use_camera_wb && p.white_balance[0] == 0 { 1 } else { 0 }
		for i in 0 .. 4 {
			d.lr.params.user_mul[i] = p.white_balance[i]
		}
		d.lr.params.half_size = if p.half { 1 } else { 0 }
		d.lr.params.highlight = p.highlight
		d.lr.params.user_qual = p.demosaic
		d.lr.params.user_sat = d.crop_white
		d.lr.params.output_bps = 16
		d.lr.params.gamm[0] = 1.0
		d.lr.params.gamm[1] = 1.0
		d.lr.params.no_auto_bright = 1
	}
	d.unpack()!
	code := C.libraw_dcraw_process(d.lr)
	if code != 0 {
		return error(i18n.trf('проявка: {0}', '${err_text(code)}'))
	}
	mut errc := i32(0) // C int: i32, не int V (64 бит)
	img := C.libraw_dcraw_make_mem_image(d.lr, &errc)
	if errc != 0 || isnil(img) {
		return error(i18n.trf('получение RGB-изображения: {0}', '${err_text(int(errc))}'))
	}
	mut w := int(img.width)
	mut h := int(img.height)
	if p.half {
		w, h = d.crop_half_edge(img)
	}
	return DevImage{
		width:  w
		height: h
		colors: int(img.colors)
		bits:   int(img.bits)
		img:    img
	}
}

// crop_half_edge убирает неполные крайние столбец и строку half-size
// проявки. Half-size собирает пиксель из ячейки Байера 2×2; при нечётном
// размере кадра (у R8: 5999×3999) LibRaw округляет вверх, и последняя
// ячейка неполная - в ней нет синего (B = 0) и занижен зелёный. На
// превью это оранжевая полоса по правому и нижнему краю, а геометрия
// объектива размазывает её на несколько пикселей. Режем до размера
// «вниз» (полный / 2) прямо в буфере LibRaw: строки сдвигаются к началу
// по возрастанию, новое смещение строки не больше старого - перекрытие
// безопасно (memmove). Возвращает новые ширину и высоту.
fn (d &Developer) crop_half_edge(img &C.libraw_processed_image_t) (int, int) {
	w := int(img.width)
	h := int(img.height)
	nw := if d.full_w / 2 < w { d.full_w / 2 } else { w }
	nh := if d.full_h / 2 < h { d.full_h / 2 } else { h }
	if nw < 1 || nh < 1 {
		return w, h
	}
	// Без мозаики (Linear DNG) LibRaw может вернуть полный RGB даже
	// с half_size. Уменьшаем на месте: иначе в превью попадёт только
	// верхняя левая четверть. Неполные пары по краям пропускаем.
	if w == d.full_w && h == d.full_h && img.bits == 16 {
		ch := int(img.colors)
		unsafe {
			p := &u16(img.data)
			for y in 0 .. nh {
				for x in 0 .. nw {
					for c in 0 .. ch {
						i := (y * w + x) * 2 * ch + c
						j := i + w * ch
						p[(y * nw + x) * ch + c] = u16((int(p[i]) + p[i + ch] + p[j] + p[j + ch] + 2) / 4)
					}
				}
			}
		}
		return nw, nh
	}
	if nw != w {
		bpp := int(img.colors) * int(img.bits) / 8
		unsafe {
			base := img.data
			for y in 1 .. nh {
				vmemmove(base + y * nw * bpp, base + y * w * bpp, nw * bpp)
			}
		}
	}
	return nw, nh
}

// Метаданные кадра для подбора профиля коррекции объектива (lensfun).
// Доступны сразу после open(), проявка не нужна.
pub struct Meta {
pub:
	cam_make  string
	cam_model string
	lens      string // модель объектива из EXIF, например 'RF24-50mm F4.5-6.3 IS STM'
	focal     f32    // фокусное, мм
	aperture  f32    // диафрагма (0, если не записана)
	shot      i64    // дата съёмки, unix-секунды (0 - нет); LibRaw переводит
	// EXIF mktime'ом, так что time.unix(shot).local() - часы камеры
	// Для EXIF готового файла: производитель объектива, выдержка
	// (секунды), ISO, автор из EXIF камеры (0 и пусто - не записано)
	lens_make string
	shutter   f32
	iso       f32
	artist    string
	// Обрезанный RAW (mosaic.v): центр кадра - не ось объектива, профиль
	// к нему не подходит
	cropped bool
}

pub fn (d &Developer) meta() Meta {
	if isnil(d.lr) {
		return Meta{}
	}
	ip := C.libraw_get_iparams(d.lr)
	li := C.libraw_get_lensinfo(d.lr)
	ot := C.libraw_get_imgother(d.lr)
	return Meta{
		cam_make:  unsafe { cstring_to_vstring(&char(&ip.make[0])) }
		cam_model: unsafe { cstring_to_vstring(&char(&ip.model[0])) }
		lens:      unsafe { cstring_to_vstring(&char(&li.Lens[0])) }
		focal:     ot.focal_len
		aperture:  ot.aperture
		shot:      ot.timestamp
		lens_make: unsafe { cstring_to_vstring(&char(&li.LensMake[0])) }
		shutter:   ot.shutter
		iso:       ot.iso_speed
		artist:    unsafe { cstring_to_vstring(&char(&ot.artist[0])) }.trim_space()
		cropped:   d.crop_white > 0
	}
}

// ColorData - цвет камеры для баланса белого: множители «как снято» и
// матрицы LibRaw (строки - выход, по три значения подряд)
pub struct ColorData {
pub:
	cam_mul [3]f32 // R, G, B
	rgb_cam [9]f32 // камера -> линейный sRGB
	cam_xyz [9]f32 // XYZ -> камера
}

// camera_wb - все четыре множителя для одинакового ББ всей серии.
pub fn (d &Developer) camera_wb() [4]f32 {
	if isnil(d.lr) || d.lr.color.cam_mul[0] <= 0 || d.lr.color.cam_mul[1] <= 0 || d.lr.color.cam_mul[2] <= 0 {
		return [4]f32{}
	}
	mut wb := d.lr.color.cam_mul
	if wb[3] <= 0 {
		wb[3] = wb[1]
	}
	return wb
}

// color - цветовые данные кадра; доступны сразу после open()
pub fn (d &Developer) color() ColorData {
	if isnil(d.lr) {
		return ColorData{}
	}
	c := d.lr.color
	mut mul := [3]f32{}
	mut rc := [9]f32{}
	mut cx := [9]f32{}
	for i in 0 .. 3 {
		mul[i] = c.cam_mul[i]
		for j in 0 .. 3 {
			rc[i * 3 + j] = c.rgb_cam[i][j]
			cx[i * 3 + j] = c.cam_xyz[i][j]
		}
	}
	return ColorData{
		cam_mul: mul
		rgb_cam: rc
		cam_xyz: cx
	}
}

// thumb - самое большое встроенное в RAW превью камеры как поток байт JPEG
// (Canon кладёт полноразмерный JPEG с камерной обработкой). Копия, буфер
// LibRaw освобождается внутри. Проявка не нужна, достаточно open().
// Превью выбирается явно (thumb_min с огромным порогом): голый
// libraw_unpack_thumb после unpack_thumb_ex отдаёт ПОСЛЕДНЕЕ выбранное
// превью - после thumb_min(1000) это был бы 1620x1080, а не полный JPEG
// (так GUI строил камерную кривую не по тому превью).
pub fn (mut d Developer) thumb() ![]u8 {
	if isnil(d.lr) {
		return error(i18n.tr('файл не открыт'))
	}
	if d.lr.thumbs_list.thumbcount > 0 {
		return d.thumb_min(1 << 30)
	}
	code := C.libraw_unpack_thumb(d.lr)
	if code != 0 {
		return error(i18n.trf('извлечение превью: {0}', '${err_text(code)}'))
	}
	return d.thumb_jpeg()
}

// thumb_min - самое маленькое встроенное превью, у которого длинная
// сторона не меньше min_side (JPEG). Для миниатюр и камерной кривой не
// нужно декодировать полный JPEG 24 Мп (~0.85 с): у CR3 есть 1620x1080
// (~15 мс) и 160x120. Превью с неизвестным размером (0x0 - у CR3 это
// полный JPEG) считается самым большим. Без списка превью - thumb().
pub fn (mut d Developer) thumb_min(min_side int) ![]u8 {
	if isnil(d.lr) {
		return error(i18n.tr('файл не открыт'))
	}
	tl := d.lr.thumbs_list
	mut best := -1
	mut best_side := 0
	for i in 0 .. tl.thumbcount {
		if i >= 8 {
			break
		}
		it := tl.thumblist[i]
		mut side := int(it.twidth)
		if int(it.theight) > side {
			side = int(it.theight)
		}
		if side == 0 {
			side = 1 << 30 // размер неизвестен - полный кадр
		}
		// Лучший - наименьший из достаточных; пока достаточного нет - наибольший
		better := if best < 0 {
			true
		} else if best_side >= min_side {
			side >= min_side && side < best_side
		} else {
			side > best_side
		}
		if better {
			best = i
			best_side = side
		}
	}
	if best < 0 {
		return d.thumb()
	}
	code := C.libraw_unpack_thumb_ex(d.lr, best)
	if code == libraw_out_of_order_call {
		// unpack_thumb_ex после dcraw_process LibRaw 0.21 запрещает (обычный
		// unpack_thumb - нет): превью - вторым хендлом, открытие ~1-6 мс
		mut t := open(d.path)!
		defer {
			t.close()
		}
		return t.thumb_min(min_side)
	}
	if code != 0 {
		return error(i18n.trf('извлечение превью: {0}', '${err_text(code)}'))
	}
	return d.thumb_jpeg()
}

// ThumbData - встроенное превью после распаковки LibRaw. Обычно это JPEG,
// но некоторые DNG содержат уже готовую 8-битную bitmap-миниатюру.
pub struct ThumbData {
pub:
	data   []u8
	width  int
	height int
	colors int
	bits   int
	jpeg   bool
}

// thumb_min_data - вариант thumb_min, сохраняющий bitmap-превью. Это нужно
// браузеру, чтобы не отбрасывать встроенную миниатюру DNG только потому, что
// она не упакована в JPEG.
pub fn (mut d Developer) thumb_min_data(min_side int) !ThumbData {
	if isnil(d.lr) {
		return error(i18n.tr('файл не открыт'))
	}
	tl := d.lr.thumbs_list
	mut best := -1
	mut best_side := 0
	for i in 0 .. tl.thumbcount {
		if i >= 8 {
			break
		}
		it := tl.thumblist[i]
		mut side := int(it.twidth)
		if int(it.theight) > side {
			side = int(it.theight)
		}
		if side == 0 {
			side = 1 << 30
		}
		better := if best < 0 {
			true
		} else if best_side >= min_side {
			side >= min_side && side < best_side
		} else {
			side > best_side
		}
		if better {
			best = i
			best_side = side
		}
	}
	code := if best < 0 {
		C.libraw_unpack_thumb(d.lr)
	} else {
		C.libraw_unpack_thumb_ex(d.lr, best)
	}
	if code == libraw_out_of_order_call {
		mut t := open(d.path)!
		defer {
			t.close()
		}
		return t.thumb_min_data(min_side)
	}
	if code != 0 {
		return error(i18n.trf('извлечение превью: {0}', '${err_text(code)}'))
	}
	return d.thumb_data()
}

// full_size - полный размер кадра в ориентации вывода (снят в open)
pub fn (d &Developer) full_size() (int, int) {
	return d.full_w, d.full_h
}

// flip - ориентация кадра (EXIF через LibRaw): 0 - как есть, 3 - 180°,
// 5 - 90° против часовой, 6 - 90° по часовой. Встроенные превью лежат
// в ориентации сенсора - поворачивать их по flip.
pub fn (d &Developer) flip() int {
	if isnil(d.lr) {
		return 0
	}
	return d.lr.sizes.flip
}

// thumb_jpeg - копия распакованного превью (после unpack_thumb[_ex])
fn (mut d Developer) thumb_jpeg() ![]u8 {
	t := d.thumb_data()!
	if !t.jpeg {
		return error(i18n.tr('встроенное превью - не JPEG'))
	}
	return t.data
}

// thumb_data - копия результата libraw_dcraw_make_mem_thumb, включая
// bitmap-миниатюры. Буфер LibRaw освобождается до возврата.
fn (mut d Developer) thumb_data() !ThumbData {
	mut errc := i32(0) // C int: i32, не int V (64 бит)
	img := C.libraw_dcraw_make_mem_thumb(d.lr, &errc)
	if errc != 0 || isnil(img) {
		return error(i18n.trf('получение превью: {0}', '${err_text(int(errc))}'))
	}
	defer {
		C.libraw_dcraw_clear_mem(img)
	}
	is_jpeg := img.data_size >= 4 && unsafe { img.data[0] == 0xff && img.data[1] == 0xd8 }
	mut out := []u8{len: int(img.data_size)}
	unsafe { vmemcpy(out.data, img.data, int(img.data_size)) }
	return ThumbData{
		data:   out
		width:  int(img.width)
		height: int(img.height)
		colors: int(img.colors)
		bits:   int(img.bits)
		jpeg:   is_jpeg
	}
}

// data_u16 - пиксели: width * height * colors значений u16
pub fn (im &DevImage) data_u16() &u16 {
	return unsafe { &u16(im.img.data) }
}

pub fn (mut im DevImage) free() {
	if !isnil(im.img) {
		C.libraw_dcraw_clear_mem(im.img)
		im.img = unsafe { nil }
	}
}

pub fn (mut d Developer) close() {
	if !isnil(d.lr) {
		C.libraw_close(d.lr)
		d.lr = unsafe { nil }
	}
	d.unpacked = false
}
