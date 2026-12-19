module imgio

// Самостоятельный Linear DNG для брекетинга. IFD0 - JPEG для браузеров,
// SubIFD - одна несжатая полоса линейного RGB16 без кривой превью.
// Запись по частям, чтобы не держать ещё одну копию полного кадра.
import os
import math
import i18n

fn dng_signed(tag int, values []f64) IfdEntry {
	mut bytes := []u8{}
	for v in values {
		put_u32_le(mut bytes, u32(int(math.round(v * 1000000))))
		put_u32_le(mut bytes, 1000000)
	}
	return IfdEntry{tag, 10, values.len, bytes}
}

fn dng_image_tags(w int, h int, preview bool, size int) []IfdEntry {
	bits := if preview { 8 } else { 16 }
	return [
		long_entry(254, if preview { u32(1) } else { u32(0) }),
		long_entry(256, u32(w)),
		long_entry(257, u32(h)),
		shorts_entry(258, [bits, bits, bits]),
		short_entry(259, if preview { 7 } else { 1 }),
		short_entry(262, if preview { 6 } else { 34892 }), // YCbCr / LinearRaw
		short_entry(277, 3),
		long_entry(278, u32(h)),
		long_entry(279, u32(size)),
		rational_entry(282, 72, 1),
		rational_entry(283, 72, 1),
		short_entry(284, 1),
		short_entry(296, 2),
	]
}

// Профиль описывает уже выполненное преобразование LibRaw в линейный
// sRGB с ББ: матрица XYZ D65 -> RGB, нейтральная точка (1,1,1).
fn dng_header(w int, h int, pw int, ph int, jpeg []u8, ev f64, exif Exif) []u8 {
	mut tags := dng_image_tags(pw, ph, true, jpeg.len)
	tags << shorts_entry(530, [1, 1]) // JPEG качества 92 у stb - YCbCr 4:4:4
	tags << IfdEntry{50706, 1, 4, [u8(1), 4, 0, 0]}
	tags << IfdEntry{50707, 1, 4, [u8(1), 1, 0, 0]}
	tags << ascii_entry(50708, 'vraw Linear RGB')
	tags << dng_signed(50721, [3.2404542, -1.5371385, -0.4985314, -0.9692660, 1.8760108, 0.0415560,
		0.0556434, -0.2040259, 1.0572252])
	tags << shorts_entry(50728, [1, 1, 1])
	tags << dng_signed(50730, [ev])
	tags << short_entry(50778, 21) // D65
	mut sub := dng_image_tags(w, h, false, w * h * 6)
	sub << shorts_entry(50717, [65535, 65535, 65535]) // WhiteLevel по числу каналов
	sub << shorts_entry(50719, [0, 0])
	sub << longs_entry(50720, [u32(w), u32(h)])
	// Размер IFD не зависит от значений смещений. Сначала считаем
	// размещение, затем вписываем смещения полос в оба каталога.
	// По 12 байт на ещё не добавленные SubIFDs (330) и StripOffsets (273).
	extra := [IfdEntry{40960, 7, 4, '0100'.bytes()}]
	sub_at := exif_tiff(exif, tags, extra).len + 2 * 12
	preview_at := sub_at + ifd_size(sub) + 12
	raw_at := preview_at + jpeg.len + jpeg.len % 2
	tags << long_entry(330, u32(sub_at))
	tags << long_entry(273, u32(preview_at))
	sub << long_entry(273, u32(raw_at))
	mut out := exif_tiff(exif, tags, extra)
	put_ifd(mut out, sub)
	out << jpeg
	if out.len % 2 == 1 {
		out << 0
	}
	return out
}

// write_dng создаёт только новый файл. ev - поправка для показа
// (BaselineExposure), preview - готовый RGB8 размером pw × ph.
pub fn write_dng(path string, w int, h int, rgb []u16, pw int, ph int, preview []u8, ev f64, exif Exif) ! {
	if w < 1 || h < 1 || w > 65535 || h > 65535 || rgb.len != w * h * 3
		|| pw < 1 || ph < 1 || pw > 65535 || ph > 65535 || preview.len != pw * ph * 3 || w * h * 6 > 0xff000000 {
		return error(i18n.trf('неверный размер кадра {0}x{1}', '${w}', '${h}'))
	}
	jpeg := stb_jpg(pw, ph, preview, 92)!
	head := dng_header(w, h, pw, ph, jpeg, ev, exif)
	if head.len + rgb.len * 2 > 0xffffffff {
		return error(i18n.trf('неверный размер кадра {0}x{1}', '${w}', '${h}'))
	}
	mut f := os.open_file(path, 'wbx')!
	mut ok := false
	defer {
		f.close()
		if !ok {
			os.rm(path) or {}
		}
	}
	unsafe { f.write_full_buffer(head.data, uint(head.len))! }
	unsafe { f.write_full_buffer(rgb.data, uint(rgb.len * 2))! }
	f.flush()
	if os.file_size(path) != u64(head.len + rgb.len * 2) {
		return error(i18n.trf('не удалось сохранить ({0})', path))
	}
	ok = true
}
