import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart' show Rect;

import '../design/tokens.dart';
import '../notebook/notebook_controller.dart';
import '../notebook/page_export.dart';
import '../notebook/paper.dart';
import '../notebook/text_boxes.dart';
import '../ocr/on_device_ocr.dart' show normalizeMathOcr;
import '../ocr/printed_text.dart';
import 'notebook_library.dart';

/// A line of words found on a page: what it says and where (page units).
typedef PageLine = ({String text, Rect box});

/// Where a search matched: the notebook, the page (0-based), and the line it matched.
typedef SearchHit = ({NotebookMeta notebook, int pageIndex, String text, Rect box});

/// Finds words in the student's own handwriting (and typed notes and photos) across every
/// notebook. Each page is read once on the iPad with Apple Vision, and the reading is kept
/// beside the page (`pN.search.json`) until the page changes. Nothing leaves the device.
class HandwritingSearch {
  HandwritingSearch(this.store, {PrintedTextReader? reader}) : reader = reader ?? AppleVisionTextReader();

  final NotebookLibraryStore store;
  final PrintedTextReader reader;

  /// The most hits a search returns.
  static const maxHits = 60;

  /// Pixels per page unit for reading: enough for small writing, light on memory.
  static const double readScale = 2;

  /// Hits for [query], notebook by notebook and page by page. [cancelled] stops early when the
  /// student has typed something newer.
  Future<List<SearchHit>> search(String query, {bool Function()? cancelled}) async {
    final q = _norm(query);
    if (q.length < 2) return const [];
    final hits = <SearchHit>[];
    for (final nb in store.notebooks) {
      for (var i = 0; i < nb.pageIds.length; i++) {
        if (cancelled?.call() ?? false) return hits;
        for (final line in await linesOf(nb, nb.pageIds[i])) {
          if (matches(line.text, q)) {
            hits.add((notebook: nb, pageIndex: i, text: line.text, box: line.box));
            if (hits.length >= maxHits) return hits;
          }
        }
      }
    }
    return hits;
  }

  /// Whether [line] holds the (already normalised) query [q]. Spaces don't matter, so "2x+3"
  /// finds "2x + 3 = 7", and Vision's maths look-alikes (−, ×) read as plain - and x.
  static bool matches(String line, String q) {
    final l = _norm(line);
    if (l.contains(q)) return true;
    final m = normalizeMathOcr(line);
    String bare(String s) => s.replaceAll(' ', '');
    return bare(l).contains(bare(q)) || bare(m).contains(bare(q));
  }

  static String _norm(String s) => s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

  /// The lines on a page, read again only when one of its files has changed.
  Future<List<PageLine>> linesOf(NotebookMeta nb, String pageId) async {
    final file = store.pageFile(nb.id, pageId);
    if (!await file.exists()) return const [];
    final cache = File('${file.parent.path}/$pageId.search.json');
    final key = await _keyOf(file.parent, pageId);
    try {
      if (await cache.exists()) {
        final j = (jsonDecode(await cache.readAsString()) as Map).cast<String, dynamic>();
        if (j['key'] == key) {
          return [
            for (final l in (j['lines'] as List).cast<Map<String, dynamic>>())
              (text: l['text'] as String, box: _rect(l['box'])),
          ];
        }
      }
    } on Object {
      // Read the page again.
    }
    final (lines, complete) = await _read(file, pageId);
    if (!complete) return lines; // handwriting couldn't be read here: try again next time
    try {
      await cache.writeAsString(jsonEncode({
        'key': key,
        'lines': [
          for (final l in lines)
            {
              'text': l.text,
              'box': [l.box.left, l.box.top, l.box.right, l.box.bottom],
            },
        ],
      }));
    } on Object {
      // Searching still works; it reads the page again next time.
    }
    return lines;
  }

  /// The page's typed lines and what Vision reads on it; complete is false when reading the
  /// picture isn't available (then only the typed lines are there).
  Future<(List<PageLine>, bool)> _read(File file, String pageId) async {
    final c = await NotebookController.open(file, pageId: pageId);
    try {
      final typed = [
        for (final b in c.text.boxes)
          for (final l in TextBoxes.tutorLines(b, pageId))
            (text: l.text, box: Rect.fromLTRB(l.bounds.x0, l.bounds.y0, l.bounds.x1, l.bounds.y1)),
      ];
      if (c.page.strokes.isEmpty && c.photos.photos.isEmpty && !c.hasBackground) return (typed, true);
      c.paper = PaperStyle.blank; // rules only get in the way of reading
      final img = await PageExport.render(c, scale: readScale, withText: false);
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      if (png == null) return (typed, false);
      final read = await reader.read(png.buffer.asUint8List());
      if (read == null) return (typed, false);
      return (
        [
          ...typed,
          for (final l in read)
            (
              text: l.text,
              box: Rect.fromLTRB(l.box.left * Tokens.pageWidth, l.box.top * Tokens.pageHeight,
                  l.box.right * Tokens.pageWidth, l.box.bottom * Tokens.pageHeight),
            ),
        ],
        true
      );
    } finally {
      await c.close();
      c.dispose();
    }
  }

  /// The page's files (ink, notes, photos, background), by name, size and time.
  static Future<String> _keyOf(Directory dir, String pageId) async {
    final parts = <String>[];
    await for (final e in dir.list()) {
      if (e is! File) continue;
      final name = e.uri.pathSegments.last;
      if (!name.startsWith('$pageId.') || name.endsWith('.search.json') || name.endsWith('.tmp')) continue;
      final st = await e.stat();
      parts.add('$name:${st.size}:${st.modified.microsecondsSinceEpoch}');
    }
    parts.sort();
    return parts.join('|');
  }

  static Rect _rect(Object? v) {
    final l = (v as List).cast<num>();
    return Rect.fromLTRB(l[0].toDouble(), l[1].toDouble(), l[2].toDouble(), l[3].toDouble());
  }
}
