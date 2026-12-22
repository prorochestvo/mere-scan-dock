import 'dart:io';

import 'package:flutter/foundation.dart';

import '../document/document.dart';

/// The ordered pages of the open document, with one selected page.
///
/// Out-of-range indexes are ignored. Removing a page deletes its file.
class PageList extends ChangeNotifier {
  final List<ProcessedPage> _pages = [];
  int? _selected;

  int get length => _pages.length;
  bool get isEmpty => _pages.isEmpty;

  /// The selected index, or null when no page is selected.
  int? get selected => _selected;

  /// An unmodifiable copy of the pages in order.
  List<ProcessedPage> snapshot() => List.unmodifiable(_pages);

  /// Appends [page] and selects it.
  void add(ProcessedPage page) {
    _pages.add(page);
    _selected = _pages.length - 1;
    notifyListeners();
  }

  void select(int i) {
    if (!_inRange(i) || _selected == i) return;
    _selected = i;
    notifyListeners();
  }

  /// Moves a page with `ReorderableListView` index semantics: when
  /// [newIndex] is after [oldIndex], it counts the page that is being moved.
  void reorder(int oldIndex, int newIndex) {
    if (!_inRange(oldIndex) || newIndex < 0 || newIndex > _pages.length) {
      return;
    }
    if (newIndex > oldIndex) newIndex -= 1;
    if (newIndex == oldIndex) return;
    final page = _pages.removeAt(oldIndex);
    _pages.insert(newIndex, page);
    final s = _selected;
    if (s != null) {
      if (s == oldIndex) {
        _selected = newIndex;
      } else if (oldIndex < s && newIndex >= s) {
        _selected = s - 1;
      } else if (oldIndex > s && newIndex <= s) {
        _selected = s + 1;
      }
    }
    notifyListeners();
  }

  /// Turns page [i] one quarter turn clockwise.
  void rotate(int i) {
    if (!_inRange(i)) return;
    _pages[i] = _pages[i].copyWith(
      quarterTurns: (_pages[i].quarterTurns + 1) % 4,
    );
    notifyListeners();
  }

  /// Removes page [i] and deletes its file. A selected page is replaced by
  /// the next page, else the previous one, else nothing.
  void remove(int i) {
    if (!_inRange(i)) return;
    _deleteQuietly(_pages.removeAt(i).file);
    final s = _selected;
    if (_pages.isEmpty) {
      _selected = null;
    } else if (s != null) {
      if (s == i) {
        _selected = i < _pages.length ? i : i - 1;
      } else if (i < s) {
        _selected = s - 1;
      }
    }
    notifyListeners();
  }

  /// Removes all pages and deletes their files.
  void clear() {
    if (_pages.isEmpty) return;
    for (final p in _pages) {
      _deleteQuietly(p.file);
    }
    _pages.clear();
    _selected = null;
    notifyListeners();
  }

  bool _inRange(int i) => i >= 0 && i < _pages.length;

  void _deleteQuietly(File file) {
    try {
      file.deleteSync();
    } on FileSystemException {
      // Best effort, as in the session cleanup.
    }
  }
}
