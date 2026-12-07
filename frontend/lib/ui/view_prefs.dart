// Per-viewer view preferences (grid vs list, sort order) in localStorage. Not
// shared; falls back cleanly when storage is unavailable.

import 'package:web/web.dart' as html;

String? _get(String key) {
  try {
    return html.window.localStorage.getItem(key);
  } catch (_) {
    return null;
  }
}

void _set(String key, String value) {
  try {
    html.window.localStorage.setItem(key, value);
  } catch (_) {}
}

enum LibraryView { grid, list }

LibraryView readLibraryView() =>
    _get('sanctum_library_view') == 'list' ? LibraryView.list : LibraryView.grid;

void writeLibraryView(LibraryView v) =>
    _set('sanctum_library_view', v == LibraryView.list ? 'list' : 'grid');

enum SystemSort { name, books }

SystemSort readSystemSort() =>
    _get('sanctum_system_sort') == 'books' ? SystemSort.books : SystemSort.name;

void writeSystemSort(SystemSort s) =>
    _set('sanctum_system_sort', s == SystemSort.books ? 'books' : 'name');

/// Per-system book browser: list of rows (default) vs a grid of covers.
LibraryView readBookView() =>
    _get('sanctum_book_view') == 'grid' ? LibraryView.grid : LibraryView.list;

void writeBookView(LibraryView v) =>
    _set('sanctum_book_view', v == LibraryView.grid ? 'grid' : 'list');
