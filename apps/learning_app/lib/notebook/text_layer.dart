import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';

/// A typed note on the page: where its top-left corner sits and how wide it wraps (page
/// units), its text, size and colour.
@immutable
class TextBox {
  const TextBox({
    required this.id,
    required this.at,
    required this.text,
    this.width = defaultWidth,
    this.size = defaultSize,
    this.color = '#1C1C1E',
  });

  final String id;
  final Offset at;
  final double width;
  final String text;
  final double size;
  final String color;

  /// Wide enough for a line of working; the box wraps beyond it.
  static const double defaultWidth = 320;

  /// One line of type per rule (rules are 32 apart).
  static const double defaultSize = 20;

  TextBox copyWith({Offset? at, String? text, double? width}) =>
      TextBox(id: id, at: at ?? this.at, text: text ?? this.text, width: width ?? this.width, size: size, color: color);

  Map<String, dynamic> toJson() =>
      {'id': id, 'x': at.dx, 'y': at.dy, 'width': width, 'text': text, 'size': size, 'color': color};

  factory TextBox.fromJson(Map<String, dynamic> j) => TextBox(
        id: j['id'] as String,
        at: Offset((j['x'] as num).toDouble(), (j['y'] as num).toDouble()),
        width: (j['width'] as num?)?.toDouble() ?? defaultWidth,
        text: j['text'] as String? ?? '',
        size: (j['size'] as num?)?.toDouble() ?? defaultSize,
        color: j['color'] as String? ?? '#1C1C1E',
      );

  @override
  bool operator ==(Object other) =>
      other is TextBox &&
      other.id == id &&
      other.at == at &&
      other.width == width &&
      other.text == text &&
      other.size == size &&
      other.color == color;

  @override
  int get hashCode => Object.hash(id, at, width, text, size, color);
}

/// The typed notes of one page, saved beside its ink as `<page>.text.json` (written whole,
/// through a temporary file, so a force close never leaves half a file). Every change is a
/// step that Undo and Redo can take back; each step carries a [seq] from the page so the page
/// can undo text and ink in the order they happened.
class TextLayer extends ChangeNotifier {
  TextLayer._(this.file, this._boxes);

  final File? file;
  List<TextBox> _boxes;
  final List<(int, List<TextBox>)> _undo = [], _redo = []; // (seq, the boxes before)

  List<TextBox> get boxes => List.unmodifiable(_boxes);

  static Future<TextLayer> open(File? file) async {
    final boxes = <TextBox>[];
    if (file != null && await file.exists()) {
      try {
        final decoded = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        for (final b in (decoded['boxes'] as List?) ?? const []) {
          boxes.add(TextBox.fromJson((b as Map).cast<String, dynamic>()));
        }
      } on Object {
        // An unreadable file never blocks the page; the ink still opens.
      }
    }
    return TextLayer._(file, boxes);
  }

  TextBox? byId(String id) {
    for (final b in _boxes) {
      if (b.id == id) return b;
    }
    return null;
  }

  /// When the newest step that Undo would take back happened, or null for none.
  int? get undoSeq => _undo.isEmpty ? null : _undo.last.$1;

  /// When the newest undone step happened (its undo), or null for none.
  int? get redoSeq => _redo.isEmpty ? null : _redo.last.$1;

  /// Adds or replaces [box] (an empty text removes it). [seq] orders it among the page's steps.
  Future<void> put(TextBox box, int seq) async {
    final next = [
      for (final b in _boxes)
        if (b.id != box.id) b,
      if (box.text.trim().isNotEmpty) box,
    ];
    await _change(next, seq);
  }

  Future<void> remove(String id, int seq) => _change([
        for (final b in _boxes)
          if (b.id != id) b
      ], seq);

  Future<void> _change(List<TextBox> next, int seq) async {
    if (listEquals(next, _boxes)) return;
    _undo.add((seq, _boxes));
    _redo.clear();
    _boxes = next;
    notifyListeners();
    await _save();
  }

  /// Starts this (new, empty) page with [boxes], as a copy of another page; not an undo step.
  Future<void> seed(List<TextBox> boxes) async {
    _boxes = List.of(boxes);
    notifyListeners();
    await _save();
  }

  /// Forgets what Redo could bring back (a new step was made).
  void clearRedo() => _redo.clear();

  Future<void> undo(int seq) async {
    if (_undo.isEmpty) return;
    final (_, before) = _undo.removeLast();
    _redo.add((seq, _boxes));
    _boxes = before;
    notifyListeners();
    await _save();
  }

  Future<void> redo(int seq) async {
    if (_redo.isEmpty) return;
    final (_, after) = _redo.removeLast();
    _undo.add((seq, _boxes));
    _boxes = after;
    notifyListeners();
    await _save();
  }

  Future<void> _save() async {
    final f = file;
    if (f == null) return;
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(
        jsonEncode({
          'version': 1,
          'boxes': [for (final b in _boxes) b.toJson()]
        }),
        flush: true);
    await tmp.rename(f.path);
  }
}
