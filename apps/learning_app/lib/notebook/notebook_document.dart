import 'package:flutter/foundation.dart';

import '../library/notebook_library.dart';
import 'notebook_controller.dart';
import 'paper.dart';

/// Owns all open pages (`NotebookController`) of a single [NotebookMeta]
/// so the user can scroll continuously across pages, draw on any visible page,
/// and keep tool settings synchronized across pages.
class NotebookDocumentController extends ChangeNotifier {
  NotebookDocumentController._(this.store, this._meta, this._pages);

  final NotebookLibraryStore store;
  NotebookMeta _meta;
  final List<NotebookController> _pages;
  int _activePageIndex = 0;
  bool _syncing = false;

  NotebookMeta get meta => _meta;
  List<NotebookController> get pages => List.unmodifiable(_pages);
  int get pageCount => _pages.length;
  int get activePageIndex => _activePageIndex;
  NotebookController get activeController => _pages[_activePageIndex];

  static Future<NotebookDocumentController> open(
    NotebookLibraryStore store,
    NotebookMeta meta,
  ) async {
    final ids = meta.pageIds.isEmpty ? const ['p1'] : meta.pageIds;
    final controllers = <NotebookController>[];
    for (final pid in ids) {
      final c = await NotebookController.open(store.pageFile(meta.id, pid), pageId: pid);
      c.paper = meta.paperOf(pid);
      controllers.add(c);
    }
    final doc = NotebookDocumentController._(store, meta, controllers);
    for (var i = 0; i < controllers.length; i++) {
      doc._attach(controllers[i]);
    }
    return doc;
  }

  void _attach(NotebookController c) {
    c.addListener(() => _onPageChanged(c));
  }

  void _onPageChanged(NotebookController source) {
    if (_syncing) return;
    if (identical(source, activeController)) {
      _syncing = true;
      try {
        for (final other in _pages) {
          if (!identical(other, source)) {
            other.copyToolSettingsFrom(source);
          }
        }
      } finally {
        _syncing = false;
      }
    }
    notifyListeners();
  }

  void setActivePage(int index) {
    final clamped = index.clamp(0, _pages.length - 1);
    if (_activePageIndex == clamped) return;
    _activePageIndex = clamped;
    notifyListeners();
  }

  /// Appends a new blank page to this notebook and makes it active.
  Future<NotebookController> addPage() async {
    final nextId = await store.addPage(_meta.id);
    _meta = store.byId(_meta.id) ?? _meta;
    final c = await NotebookController.open(store.pageFile(_meta.id, nextId), pageId: nextId);
    c.copyToolSettingsFrom(activeController);
    c.paper = _meta.paperOf(nextId);
    _attach(c);
    _pages.add(c);
    _activePageIndex = _pages.length - 1;
    notifyListeners();
    return c;
  }

  /// Puts the active page, or with [allPages] the whole notebook (and its new pages), on
  /// [style] paper. Saved in the notebook index.
  Future<void> setPaper(PaperStyle style, {bool allPages = false}) async {
    final page = activeController.page.pageId;
    await store.setPaper(_meta.id, style, pageId: allPages ? null : page);
    _meta = store.byId(_meta.id) ?? _meta;
    for (final c in _pages) {
      c.paper = _meta.paperOf(c.page.pageId);
    }
    notifyListeners();
  }

  Future<void> close() async {
    for (final c in _pages) {
      await c.close();
      c.dispose();
    }
  }
}
