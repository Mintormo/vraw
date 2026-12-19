module main

import os
import json2
import vgui
import i18n

// Пропавшие пути остаются в истории и возвращаются в меню при обновлении.
fn test_recent_menus_hide_missing_paths() ! {
	dir := os.join_path(os.temp_dir(), 'vraw_recent_${os.getpid()}')
	path := os.join_path(dir, 'frame.CR3')
	mut st := &State{
		m_recent_files: vgui.menu_submenu('')
		m_recent_dirs:  vgui.menu_submenu('')
	}
	st.settings.recent_files = [os.join_path(dir, 'missing.CR3'), path]
	st.settings.recent_dirs = [os.join_path(dir, 'missing'), dir]
	rebuild_recent_menus(mut st)
	for menu in [st.m_recent_files, st.m_recent_dirs] {
		assert menu.children.len == 1
		assert menu.children[0].text == i18n.tr('Пусто')
	}

	os.mkdir(dir)!
	defer { os.rmdir_all(dir) or {} }
	os.write_file(path, '')!
	refresh_folder(mut st)
	for menu in [st.m_recent_files, st.m_recent_dirs] {
		assert menu.children.len == 3
		assert menu.children[0].enabled
		assert menu.children[1].kind == .separator
		assert menu.children[2].text == i18n.tr('Очистить список')
	}
	assert st.m_recent_files.children[0].text.starts_with('frame.CR3')
	assert st.m_recent_dirs.children[0].text == menu_dir(dir)
}

// Список недавних: новое - первым, без повторов, не длиннее предела
fn test_recent_push() {
	mut l := []string{}
	for p in ['a', 'b', 'c'] {
		l = recent_push(l, p, 3)
	}
	assert l == ['c', 'b', 'a']
	l = recent_push(l, 'a', 3)
	assert l == ['a', 'c', 'b']
	l = recent_push(l, 'd', 3)
	assert l == ['d', 'a', 'c']
}

// Предел: варианты из recent_counts, чужое - по умолчанию; список в
// настройках обрезается по пределу, пустые строки убираются
fn test_recent_settings() ! {
	assert recent_limit(0) == recent_default
	assert recent_limit(7) == recent_default
	assert recent_limit(5) == 5
	s := Settings{
		recent_files:   ['1', '', '2', '3', '4', '5', '6', '7']
		recent_files_n: 5
		recent_dirs_n:  7
	}
	back := settings_from(json2.decode[Settings](json2.encode(s))!)
	assert back.recent_files == ['1', '2', '3', '4', '5']
	assert back.recent_files_n == 5
	assert back.recent_dirs_n == 0
	assert short_dir(os.join_path(os.home_dir(), 'Снимки')) == '~/Снимки'
	assert short_dir('/media/диск') == '/media/диск'
	// Длинный путь - «…/» и две последние папки
	assert menu_dir('/media/igor/Disk/Фото/2026/2026-10-18 Прогулка по парку') == '…/2026/2026-10-18 Прогулка по парку'
	assert menu_dir('/media/диск') == '/media/диск'
}
