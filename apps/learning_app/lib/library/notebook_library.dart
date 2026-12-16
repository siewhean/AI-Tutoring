import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../design/tokens.dart';
import '../notebook/custom_colours.dart';
import '../notebook/notebook_prefs.dart';
import '../notebook/paper.dart';

/// The orders the library can list notebooks in.
enum LibrarySort {
  opened('Recently Opened'),
  title('Title'),
  created('Date Created');

  const LibrarySort(this.label);
  final String label;
}

class NotebookMeta {
  const NotebookMeta({
    required this.id,
    required this.title,
    required this.coverColorHex,
    required this.pageIds,
    required this.createdAt,
    required this.updatedAt,
    this.paper = PaperStyle.ruled,
    this.pagePaper = const {},
  });

  final String id;
  final String title;
  final String coverColorHex;
  final List<String> pageIds;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// The paper new pages get, and every page without its own choice.
  final PaperStyle paper;

  /// Pages that chose a different paper from [paper], by page id.
  final Map<String, PaperStyle> pagePaper;

  /// The paper page [pageId] is drawn on.
  PaperStyle paperOf(String pageId) => pagePaper[pageId] ?? paper;

  NotebookMeta copyWith({
    String? title,
    String? coverColorHex,
    List<String>? pageIds,
    DateTime? updatedAt,
    PaperStyle? paper,
    Map<String, PaperStyle>? pagePaper,
  }) =>
      NotebookMeta(
        id: id,
        title: title ?? this.title,
        coverColorHex: coverColorHex ?? this.coverColorHex,
        pageIds: pageIds ?? this.pageIds,
        createdAt: createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        paper: paper ?? this.paper,
        pagePaper: pagePaper ?? this.pagePaper,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'cover_color_hex': coverColorHex,
        'page_ids': pageIds,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        'paper': paper.id,
        if (pagePaper.isNotEmpty) 'page_paper': {for (final e in pagePaper.entries) e.key: e.value.id},
      };

  factory NotebookMeta.fromJson(Map<String, dynamic> j) => NotebookMeta(
        id: j['id'] as String,
        title: j['title'] as String,
        coverColorHex: (j['cover_color_hex'] as String?) ?? Tokens.notebookCoverHex.first,
        pageIds: [
          for (final p in (j['page_ids'] as List?) ?? const ['p1']) p as String
        ],
        createdAt: DateTime.tryParse((j['created_at'] as String?) ?? '') ?? DateTime.now().toUtc(),
        updatedAt: DateTime.tryParse((j['updated_at'] as String?) ?? '') ?? DateTime.now().toUtc(),
        paper: PaperStyle.fromId(j['paper'] as String?),
        pagePaper: {
          for (final e in ((j['page_paper'] as Map?) ?? const {}).entries)
            e.key as String: PaperStyle.fromId(e.value as String?),
        },
      );
}

/// A page taken out of a notebook, kept on disk so it can be put back.
class DeletedPage {
  const DeletedPage(this.notebookId, this.pageId, this.index, this.stamp, this.paper);
  final String notebookId, pageId;
  final int index; // where it was
  final String stamp; // prefix of its kept files
  final PaperStyle? paper; // its own paper, when it had one
}

/// Manages multiple notebooks under `<docs>/notebooks/index.json` and
/// `<docs>/notebooks/<notebookId>/p*.jsonl`, automatically migrating legacy
/// flat `p*.jsonl` files into a default notebook with zero data loss.
class NotebookLibraryStore extends ChangeNotifier {
  NotebookLibraryStore._(this.rootDir, List<NotebookMeta> notebooks, this._clock, this.colours)
      : _notebooks = notebooks;

  final Directory rootDir;

  /// Custom pen and highlighter colours, shared by every notebook.
  final CustomColours colours;

  /// Notebook settings (where the tools sit), shared by every notebook.
  NotebookPrefs prefs = NotebookPrefs.memory();
  final DateTime Function() _clock;
  List<NotebookMeta> _notebooks;

  List<NotebookMeta> get notebooks => List.unmodifiable(_notebooks);

  /// How the library lists notebooks; kept in index.json.
  LibrarySort get sort => _sort;
  LibrarySort _sort = LibrarySort.opened;

  Future<void> setSort(LibrarySort s) async {
    if (s == _sort) return;
    _sort = s;
    notifyListeners();
    await _save();
  }

  /// [notebooks] in the [sort] order.
  List<NotebookMeta> get sorted {
    final list = [..._notebooks];
    switch (_sort) {
      case LibrarySort.opened:
        list.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      case LibrarySort.title:
        list.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
      case LibrarySort.created:
        list.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    }
    return list;
  }

  /// A picture of a notebook's first page, saved when the notebook closes.
  File coverFile(String notebookId) => File('${rootDir.path}/$notebookId/cover.png');

  /// Goes up each time a cover is saved, so the library shows the new one.
  int coverVersion(String notebookId) => _coverVersions[notebookId] ?? 0;
  final Map<String, int> _coverVersions = {};

  void coverSaved(String notebookId) {
    _coverVersions[notebookId] = coverVersion(notebookId) + 1;
    notifyListeners();
  }

  static Future<NotebookLibraryStore> open(
    Directory documentsDir, {
    DateTime Function()? clock,
  }) async {
    final now = clock ?? () => DateTime.now().toUtc();
    final root = await Directory('${documentsDir.path}/notebooks').create(recursive: true);
    final indexFile = File('${root.path}/index.json');
    final colours = await CustomColours.open(File('${root.path}/colours.json'));
    final prefs = await NotebookPrefs.open(File('${root.path}/settings.json'));
    final notebooks = <NotebookMeta>[];
    var sort = LibrarySort.opened;

    if (await indexFile.exists()) {
      try {
        final decoded = jsonDecode(await indexFile.readAsString()) as Map<String, dynamic>;
        sort = LibrarySort.values.firstWhere((s) => s.name == decoded['sort'], orElse: () => LibrarySort.opened);
        for (final item in (decoded['notebooks'] as List?) ?? const []) {
          notebooks.add(NotebookMeta.fromJson((item as Map).cast<String, dynamic>()));
        }
      } on Object {
        // Fall through to recovery / default below if index.json was corrupted.
      }
    }

    if (notebooks.isEmpty) {
      final migrated = await _migrateLegacyPages(root, now());
      if (migrated != null) {
        notebooks.add(migrated);
      } else {
        final ts = now();
        await Directory('${root.path}/nb-default').create(recursive: true);
        notebooks.add(NotebookMeta(
          id: 'nb-default',
          title: 'Linear Equations',
          coverColorHex: Tokens.notebookCoverHex.first,
          pageIds: const ['p1'],
          createdAt: ts,
          updatedAt: ts,
        ));
      }
      final store = NotebookLibraryStore._(root, notebooks, now, colours)
        .._sort = sort
        ..prefs = prefs;
      await store._save();
      return store;
    }

    // Pages written by an older build after the library existed (it still saved flat
    // p*.jsonl files) are never dropped: they become a notebook of their own.
    final recovered =
        await _migrateLegacyPages(root, now(), id: _freeId(root, notebooks, now()), title: recoveredTitle);
    final store = NotebookLibraryStore._(root, recovered == null ? notebooks : [recovered, ...notebooks], now, colours)
      .._sort = sort
      ..prefs = prefs;
    if (recovered != null) await store._save();
    return store;
  }

  /// The title of a notebook made from loose pages found after the library existed.
  static const String recoveredTitle = 'Recovered pages';

  static String _freeId(Directory root, List<NotebookMeta> notebooks, DateTime ts) {
    final base = 'nb-recovered-${ts.microsecondsSinceEpoch.toRadixString(36)}';
    var id = base;
    for (var i = 2; notebooks.any((nb) => nb.id == id) || Directory('${root.path}/$id').existsSync(); i++) {
      id = '$base-$i';
    }
    return id;
  }

  /// Moves loose `p*.jsonl` pages (and their regions and backgrounds) in [root] into a new
  /// notebook folder [id]. Returns null when there are none. Never overwrites a file.
  static Future<NotebookMeta?> _migrateLegacyPages(Directory root, DateTime ts,
      {String id = 'nb-default', String title = 'Linear Equations'}) async {
    final legacy = <int, File>{};
    final rx = RegExp(r'^p(\d+)\.jsonl$');
    await for (final entity in root.list()) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      final m = rx.firstMatch(name);
      if (m != null) {
        legacy[int.parse(m.group(1)!)] = entity;
      }
    }
    if (legacy.isEmpty) return null;
    // A folder left from an earlier library (its index lost) is never written into.
    if (id == 'nb-default' && await _hasPages(Directory('${root.path}/nb-default'))) {
      id = _freeId(root, const [], ts);
    }

    final targetDir = await Directory('${root.path}/$id').create(recursive: true);
    final sortedNums = legacy.keys.toList()..sort();
    final pageIds = <String>[];
    for (final n in sortedNums) {
      final pid = 'p$n';
      pageIds.add(pid);
      await _moveIfExists(File('${root.path}/$pid.jsonl'), File('${targetDir.path}/$pid.jsonl'));
      await _moveIfExists(File('${root.path}/$pid.regions.jsonl'), File('${targetDir.path}/$pid.regions.jsonl'));
      await _moveIfExists(File('${root.path}/$pid.bg.png'), File('${targetDir.path}/$pid.bg.png'));
    }

    return NotebookMeta(
      id: id,
      title: title,
      coverColorHex: Tokens.notebookCoverHex.first,
      pageIds: pageIds,
      createdAt: ts,
      updatedAt: ts,
    );
  }

  static Future<bool> _hasPages(Directory dir) async {
    if (!await dir.exists()) return false;
    await for (final e in dir.list()) {
      if (e is File && e.path.endsWith('.jsonl')) return true;
    }
    return false;
  }

  static Future<void> _moveIfExists(File src, File dst) async {
    if (!await src.exists()) return;
    if (await dst.exists()) return;
    await src.rename(dst.path);
  }

  File pageFile(String notebookId, String pageId) => File('${rootDir.path}/$notebookId/$pageId.jsonl');

  NotebookMeta? byId(String id) {
    for (final nb in _notebooks) {
      if (nb.id == id) return nb;
    }
    return null;
  }

  Future<NotebookMeta> createNotebook({
    required String title,
    String? coverColorHex,
  }) async {
    final cleanTitle = title.trim().isEmpty ? 'Untitled Notebook' : title.trim();
    final id = 'nb-${_clock().microsecondsSinceEpoch.toRadixString(36)}';
    await Directory('${rootDir.path}/$id').create(recursive: true);
    final ts = _clock();
    final meta = NotebookMeta(
      id: id,
      title: cleanTitle,
      coverColorHex: coverColorHex ?? Tokens.notebookCoverHex[_notebooks.length % Tokens.notebookCoverHex.length],
      pageIds: const ['p1'],
      createdAt: ts,
      updatedAt: ts,
    );
    _notebooks = [meta, ..._notebooks];
    await _save();
    notifyListeners();
    return meta;
  }

  Future<void> renameNotebook(String id, String title) async {
    final clean = title.trim();
    if (clean.isEmpty) return;
    _replace(id, (nb) => nb.copyWith(title: clean, updatedAt: _clock()));
    await _save();
    notifyListeners();
  }

  Future<void> updateCoverColor(String id, String coverColorHex) async {
    _replace(id, (nb) => nb.copyWith(coverColorHex: coverColorHex, updatedAt: _clock()));
    await _save();
    notifyListeners();
  }

  Future<void> deleteNotebook(String id) async {
    _notebooks = [
      for (final nb in _notebooks)
        if (nb.id != id) nb
    ];
    final dir = Directory('${rootDir.path}/$id');
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
    if (_notebooks.isEmpty) {
      final ts = _clock();
      await Directory('${rootDir.path}/nb-default').create(recursive: true);
      _notebooks = [
        NotebookMeta(
          id: 'nb-default',
          title: 'Linear Equations',
          coverColorHex: Tokens.notebookCoverHex.first,
          pageIds: const ['p1'],
          createdAt: ts,
          updatedAt: ts,
        ),
      ];
    }
    await _save();
    notifyListeners();
  }

  /// Sets the paper of one page ([pageId]) or, with no page, of the whole notebook: the
  /// notebook's default and every page.
  Future<void> setPaper(String notebookId, PaperStyle style, {String? pageId}) async {
    _replace(notebookId, (nb) {
      if (pageId == null) return nb.copyWith(paper: style, pagePaper: const {}, updatedAt: _clock());
      final pages = {...nb.pagePaper};
      if (style == nb.paper) {
        pages.remove(pageId);
      } else {
        pages[pageId] = style;
      }
      return nb.copyWith(pagePaper: pages, updatedAt: _clock());
    });
    await _save();
    notifyListeners();
  }

  /// Adds a blank page at the end, or at [at], and returns its id. Ids never reuse a deleted
  /// page's, so its kept ink is never picked up again.
  Future<String> addPage(String notebookId, {int? at}) async {
    final nb = byId(notebookId);
    if (nb == null) throw ArgumentError('Unknown notebook $notebookId');
    final nextId = _freePageId(nb);
    _replace(notebookId, (cur) {
      final ids = [...cur.pageIds];
      ids.insert((at ?? ids.length).clamp(0, ids.length), nextId);
      return cur.copyWith(pageIds: ids, updatedAt: _clock());
    });
    await _save();
    notifyListeners();
    return nextId;
  }

  String _freePageId(NotebookMeta nb) {
    var maxNum = 0;
    void see(String pid) {
      final m = RegExp(r'^p(\d+)$').firstMatch(pid);
      final n = m == null ? 0 : int.parse(m.group(1)!);
      if (n > maxNum) maxNum = n;
    }

    nb.pageIds.forEach(see);
    final dir = Directory('${rootDir.path}/${nb.id}');
    if (dir.existsSync()) {
      for (final e in dir.listSync()) {
        final name = e.uri.pathSegments.last;
        final m = RegExp(r'p(\d+)\.').firstMatch(name);
        if (m != null) see('p${m.group(1)}');
      }
    }
    return 'p${maxNum + 1}';
  }

  /// Takes page [pageId] out of the notebook. Its files are kept, renamed aside, so
  /// [restorePage] can put it back; nothing a student wrote is destroyed.
  Future<DeletedPage> deletePage(String notebookId, String pageId) async {
    final nb = byId(notebookId);
    if (nb == null) throw ArgumentError('Unknown notebook $notebookId');
    final index = nb.pageIds.indexOf(pageId);
    if (index < 0) throw ArgumentError('Unknown page $pageId');
    if (nb.pageIds.length == 1) throw StateError('A notebook keeps at least one page');
    final stamp = 'deleted-${_clock().microsecondsSinceEpoch.toRadixString(36)}';
    final dir = Directory('${rootDir.path}/$notebookId');
    for (final f in _pageFiles(dir, pageId)) {
      await f.rename('${dir.path}/$stamp-${f.uri.pathSegments.last}');
    }
    final paper = nb.pagePaper[pageId];
    _replace(
        notebookId,
        (cur) => cur.copyWith(
              pageIds: [
                for (final p in cur.pageIds)
                  if (p != pageId) p
              ],
              pagePaper: {...cur.pagePaper}..remove(pageId),
              updatedAt: _clock(),
            ));
    await _save();
    notifyListeners();
    return DeletedPage(notebookId, pageId, index, stamp, paper);
  }

  /// Puts a deleted page back where it was, with its ink and paper.
  Future<void> restorePage(DeletedPage d) async {
    final dir = Directory('${rootDir.path}/${d.notebookId}');
    if (dir.existsSync()) {
      for (final e in dir.listSync()) {
        final name = e.uri.pathSegments.last;
        if (e is File && name.startsWith('${d.stamp}-${d.pageId}.')) {
          await e.rename('${dir.path}/${name.substring(d.stamp.length + 1)}');
        }
      }
    }
    _replace(d.notebookId, (cur) {
      final ids = [...cur.pageIds]..insert(d.index.clamp(0, cur.pageIds.length), d.pageId);
      final paper = d.paper;
      return cur.copyWith(
          pageIds: ids, pagePaper: paper == null ? null : {...cur.pagePaper, d.pageId: paper}, updatedAt: _clock());
    });
    await _save();
    notifyListeners();
  }

  /// Moves the page at [from] to [to] (indexes in the page order after removing it).
  Future<void> movePage(String notebookId, int from, int to) async {
    _replace(notebookId, (cur) {
      final ids = [...cur.pageIds];
      final p = ids.removeAt(from);
      ids.insert(to.clamp(0, ids.length), p);
      return cur.copyWith(pageIds: ids, updatedAt: _clock());
    });
    await _save();
    notifyListeners();
  }

  static Iterable<File> _pageFiles(Directory dir, String pageId) sync* {
    if (!dir.existsSync()) return;
    for (final e in dir.listSync()) {
      if (e is File && e.uri.pathSegments.last.startsWith('$pageId.')) yield e;
    }
  }

  Future<void> touchNotebook(String notebookId) async {
    _replace(notebookId, (cur) => cur.copyWith(updatedAt: _clock()));
    await _save();
    notifyListeners();
  }

  void _replace(String id, NotebookMeta Function(NotebookMeta) fn) {
    _notebooks = [
      for (final nb in _notebooks) nb.id == id ? fn(nb) : nb,
    ];
  }

  Future<void> _save() async {
    final tmp = File('${rootDir.path}/index.json.tmp');
    final dst = File('${rootDir.path}/index.json');
    final payload = jsonEncode({
      'version': 1,
      'sort': _sort.name,
      'notebooks': [for (final nb in _notebooks) nb.toJson()],
    });
    await tmp.writeAsString(payload, flush: true);
    await tmp.rename(dst.path);
  }
}
