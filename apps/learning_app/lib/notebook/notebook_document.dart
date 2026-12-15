import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../library/notebook_library.dart';
import 'notebook_controller.dart';
import 'page_export.dart';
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
      c.colours = store.colours;
      c.prefs = store.prefs;
      controllers.add(c);
    }
    final doc = NotebookDocumentController._(store, meta, controllers);
    for (var i = 0; i < controllers.length; i++) {
      doc._attach(controllers[i]);
    }
    await doc._keepBlankPageAtEnd();
    return doc;
  }

  Future<void>? _appending;
  bool _closed = false;

  /// Done once any blank page being added at the end is in place.
  Future<void> get settled => _appending ?? Future<void>.value();

  /// Like a paper pad: once anything is on the last page, a blank page waits below it, so
  /// the student never has to add one by hand. It is not made active.
  Future<void> _keepBlankPageAtEnd() {
    if (_closed || _appending != null || _pages.isEmpty || !_pages.last.hasContent) return settled;
    return _appending = _appendBlank();
  }

  Future<void> _appendBlank() async {
    try {
      final id = await store.addPage(_meta.id);
      _meta = store.byId(_meta.id) ?? _meta;
      final c = await NotebookController.open(store.pageFile(_meta.id, id), pageId: id);
      c.copyToolSettingsFrom(activeController);
      c.paper = _meta.paperOf(id);
      c.colours = store.colours;
      c.prefs = store.prefs;
      if (_closed) {
        await c.close();
        c.dispose();
        return;
      }
      _attach(c);
      _pages.add(c);
      notifyListeners();
    } finally {
      _appending = null;
    }
  }

  /// The pages worth exporting: all of them but a blank page waiting at the end.
  List<NotebookController> get pagesForExport =>
      _pages.length > 1 && !_pages.last.hasContent ? _pages.sublist(0, _pages.length - 1) : List.of(_pages);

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
    if (identical(source, _pages.last)) unawaited(_keepBlankPageAtEnd());
    notifyListeners();
  }

  /// Saves a small picture of page 1 as the notebook's cover in the library.
  Future<void> saveCover() async {
    final img = await PageExport.render(_pages.first, scale: coverScale);
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    if (png == null) return;
    final f = store.coverFile(_meta.id);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsBytes(png.buffer.asUint8List(), flush: true);
    await tmp.rename(f.path);
    store.coverSaved(_meta.id);
  }

  /// Pixels per page unit for the cover: about 270 by 360, sharp on a library card.
  static const double coverScale = 0.35;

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
    c.colours = store.colours;
    c.prefs = store.prefs;
    _attach(c);
    _pages.add(c);
    _activePageIndex = _pages.length - 1;
    notifyListeners();
    return c;
  }

  /// Takes the page at [index] out (a notebook keeps at least one). Its ink is kept on disk;
  /// pass the result to [restorePage] to undo.
  Future<DeletedPage> deletePage(int index) async {
    if (_pages.length == 1) throw StateError('A notebook keeps at least one page');
    final c = _pages.removeAt(index);
    if (_activePageIndex > index) _activePageIndex--;
    _activePageIndex = _activePageIndex.clamp(0, _pages.length - 1);
    notifyListeners(); // its tutor stops first, while the page is still open
    await c.close(); // then nothing more is written to its files before they are set aside
    final deleted = await store.deletePage(_meta.id, c.page.pageId);
    _meta = store.byId(_meta.id) ?? _meta;
    c.dispose();
    notifyListeners();
    return deleted;
  }

  /// Puts a deleted page back where it was and makes it active.
  Future<void> restorePage(DeletedPage d) async {
    await store.restorePage(d);
    _meta = store.byId(_meta.id) ?? _meta;
    final c = await NotebookController.open(store.pageFile(_meta.id, d.pageId), pageId: d.pageId);
    c.copyToolSettingsFrom(activeController);
    c.paper = _meta.paperOf(d.pageId);
    c.colours = store.colours;
    c.prefs = store.prefs;
    _attach(c);
    final at = d.index.clamp(0, _pages.length);
    _pages.insert(at, c);
    _activePageIndex = at;
    notifyListeners();
  }

  /// A copy of the page at [index] (its ink, worksheet and paper) right after it, made active.
  Future<NotebookController> duplicatePage(int index) async {
    final src = _pages[index];
    final id = await store.addPage(_meta.id, at: index + 1);
    final paper = _meta.paperOf(src.page.pageId);
    _meta = store.byId(_meta.id) ?? _meta;
    if (paper != _meta.paper) {
      await store.setPaper(_meta.id, paper, pageId: id);
      _meta = store.byId(_meta.id) ?? _meta;
    }
    final c = await NotebookController.open(store.pageFile(_meta.id, id), pageId: id);
    c.copyToolSettingsFrom(activeController);
    c.paper = paper;
    await c.copyInk(src.page.strokes.values);
    await c.text.seed(src.text.boxes);
    await c.photos.copyFrom(src.photos);
    await src.copyBackgroundTo(c);
    _attach(c);
    _pages.insert(index + 1, c);
    _activePageIndex = index + 1;
    notifyListeners();
    return c;
  }

  /// Moves the page at [from] to [to]; the active page stays the same page.
  Future<void> movePage(int from, int to) async {
    if (from == to) return;
    final active = activeController;
    final c = _pages.removeAt(from);
    _pages.insert(to.clamp(0, _pages.length), c);
    _activePageIndex = _pages.indexOf(active);
    notifyListeners();
    await store.movePage(_meta.id, from, to);
    _meta = store.byId(_meta.id) ?? _meta;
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
    _closed = true;
    await settled;
    for (final c in List.of(_pages)) {
      await c.close();
      c.dispose();
    }
  }
}
