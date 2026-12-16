import 'dart:io';
import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';

import 'item_layer.dart';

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

/// The typed notes of one page, saved beside its ink as `<page>.text.json`.
class TextLayer extends ItemLayer<TextBox> {
  TextLayer._(super.file, super.items);

  static Future<TextLayer> open(File? file) async =>
      TextLayer._(file, await ItemLayer.read(file, 'boxes', TextBox.fromJson));

  @override
  String get jsonKey => 'boxes';
  @override
  String idOf(TextBox item) => item.id;
  @override
  Map<String, dynamic> encode(TextBox item) => item.toJson();

  List<TextBox> get boxes => items;

  /// Adds or replaces [box] (an empty text removes it). [seq] orders it among the page's steps.
  Future<void> put(TextBox box, int seq) => change([
        for (final b in items)
          if (b.id != box.id) b,
        if (box.text.trim().isNotEmpty) box,
      ], seq);
}
