import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Things placed on a page beside its ink (typed notes, photos), saved whole as one JSON file
/// through a temporary file, so a force close never leaves half a file. Every change is a step
/// that Undo and Redo can take back; each step carries a seq from the page so the page can undo
/// these and its ink in the order they happened.
abstract class ItemLayer<T> extends ChangeNotifier {
  ItemLayer(this.file, List<T> items) : _items = items;

  final File? file;
  List<T> _items;
  final List<(int, List<T>)> _undo = [], _redo = []; // (seq, the items before)

  /// The key the items are saved under.
  String get jsonKey;
  String idOf(T item);
  Map<String, dynamic> encode(T item);

  List<T> get items => List.unmodifiable(_items);

  /// Bumps on every change, so painters know to repaint.
  int get version => _version;
  int _version = 0;

  /// Reads the items saved in [file]; an unreadable file never blocks the page.
  static Future<List<T>> read<T>(File? file, String key, T Function(Map<String, dynamic>) decode) async {
    final items = <T>[];
    if (file != null && await file.exists()) {
      try {
        final decoded = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        for (final b in (decoded[key] as List?) ?? const []) {
          items.add(decode((b as Map).cast<String, dynamic>()));
        }
      } on Object {
        // Left empty; the ink still opens.
      }
    }
    return items;
  }

  T? byId(String id) {
    for (final b in _items) {
      if (idOf(b) == id) return b;
    }
    return null;
  }

  /// When the newest step that Undo would take back happened, or null for none.
  int? get undoSeq => _undo.isEmpty ? null : _undo.last.$1;

  /// When the newest undone step happened (its undo), or null for none.
  int? get redoSeq => _redo.isEmpty ? null : _redo.last.$1;

  /// Adds [item], or replaces the one with its id in place. [seq] orders it among the page's steps.
  Future<void> putItem(T item, int seq) {
    final id = idOf(item);
    final at = _items.indexWhere((b) => idOf(b) == id);
    final next = [..._items];
    if (at < 0) {
      next.add(item);
    } else {
      next[at] = item;
    }
    return change(next, seq);
  }

  Future<void> remove(String id, int seq) => change([
        for (final b in _items)
          if (idOf(b) != id) b
      ], seq);

  @protected
  Future<void> change(List<T> next, int seq) async {
    if (listEquals(next, _items)) return;
    _undo.add((seq, _items));
    _redo.clear();
    _items = next;
    _version++;
    notifyListeners();
    await save();
  }

  /// Starts this (new, empty) page with [items], as a copy of another page; not an undo step.
  Future<void> seed(List<T> items) async {
    _items = List.of(items);
    _version++;
    notifyListeners();
    await save();
  }

  /// Forgets what Redo could bring back (a new step was made).
  void clearRedo() => _redo.clear();

  Future<void> undo(int seq) async {
    if (_undo.isEmpty) return;
    final (_, before) = _undo.removeLast();
    _redo.add((seq, _items));
    _items = before;
    _version++;
    notifyListeners();
    await save();
  }

  Future<void> redo(int seq) async {
    if (_redo.isEmpty) return;
    final (_, after) = _redo.removeLast();
    _undo.add((seq, _items));
    _items = after;
    _version++;
    notifyListeners();
    await save();
  }

  @protected
  Future<void> save() async {
    final f = file;
    if (f == null) return;
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(
        jsonEncode({
          'version': 1,
          jsonKey: [for (final b in _items) encode(b)]
        }),
        flush: true);
    await tmp.rename(f.path);
  }
}
