import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

/// Colours the student saved from the colour picker: up to [max] for the pen and [max] for
/// the highlighter, shared by every page and notebook and kept in `colours.json`.
class CustomColours extends ChangeNotifier {
  CustomColours._(this._file, this._pen, this._highlight);

  /// Kept in memory only (tests, and a page opened outside a library).
  CustomColours.memory() : this._(null, [], []);

  static const max = 8;
  static final _hex = RegExp(r'^#[0-9A-F]{6}$');

  final File? _file;
  final List<String> _pen;
  final List<String> _highlight;

  List<String> get pen => List.unmodifiable(_pen);
  List<String> get highlight => List.unmodifiable(_highlight);
  List<String> of({required bool highlight}) => highlight ? this.highlight : pen;

  /// Reads the saved colours; a missing or damaged file means none saved yet.
  static Future<CustomColours> open(File file) async {
    final pen = <String>[], highlight = <String>[];
    try {
      if (await file.exists()) {
        final json = (jsonDecode(await file.readAsString()) as Map).cast<String, dynamic>();
        void read(String key, List<String> into) {
          for (final v in (json[key] as List?) ?? const []) {
            final hex = '$v'.toUpperCase();
            if (_hex.hasMatch(hex) && !into.contains(hex) && into.length < max) into.add(hex);
          }
        }

        read('pen', pen);
        read('highlight', highlight);
      }
    } on Object {
      // Start empty rather than fail to open the notebook.
    }
    return CustomColours._(file, pen, highlight);
  }

  bool isFull({required bool highlight}) => (highlight ? _highlight : _pen).length >= max;

  /// Saves [hex] at the end of the tool's list. Returns false when it is already there or
  /// the list is full (the student removes one first: nothing is dropped behind their back).
  Future<bool> add(String hex, {required bool highlight}) async {
    final list = highlight ? _highlight : _pen;
    final h = hex.toUpperCase();
    if (!_hex.hasMatch(h) || list.contains(h) || list.length >= max) return false;
    list.add(h);
    notifyListeners();
    await _save();
    return true;
  }

  Future<void> remove(String hex, {required bool highlight}) async {
    final list = highlight ? _highlight : _pen;
    if (!list.remove(hex.toUpperCase())) return;
    notifyListeners();
    await _save();
  }

  Future<void> _save() async {
    final f = _file;
    if (f == null) return;
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode({'pen': _pen, 'highlight': _highlight}), flush: true);
    await tmp.rename(f.path);
  }
}

/// The colour picker's field: hue runs left to right, and top to bottom runs from light to
/// dark. Every pen colour in it reads clearly on the page (at least 4.5:1 on white), so a
/// student can't pick an ink that later can't be seen; highlighter colours stay bright.
abstract final class ColourField {
  static const double penMinContrast = 4.5;
  static const double penMaxContrast = 15.0;

  /// The colour at ([x], [y]), both 0 to 1, as #RRGGBB.
  static String hexAt(double x, double y, {required bool highlight}) => hexOf(colourAt(x, y, highlight: highlight));

  static Color colourAt(double x, double y, {required bool highlight}) {
    final hue = x.clamp(0.0, 1.0) * 360;
    final t = y.clamp(0.0, 1.0);
    if (highlight) return _hsl(hue, 1.0, 0.86 - 0.26 * t);
    final contrast = penMinContrast + (penMaxContrast - penMinContrast) * t;
    final target = 1.05 / contrast - 0.05; // relative luminance that gives that contrast on white
    var lo = 0.0, hi = 0.5;
    for (var i = 0; i < 24; i++) {
      final mid = (lo + hi) / 2;
      if (luminance(_hsl(hue, 0.85, mid)) > target) {
        hi = mid;
      } else {
        lo = mid;
      }
    }
    return _hsl(hue, 0.85, lo);
  }

  /// Where [hex] sits in the field, for the marker; null for a colour the field doesn't hold.
  static (double, double)? positionOf(String hex, {required bool highlight}) {
    final c = parse(hex);
    if (c == null) return null;
    final (h, _, l) = _toHsl(c);
    final x = h / 360;
    final double y;
    if (highlight) {
      y = ((0.86 - l) / 0.26).clamp(0.0, 1.0);
    } else {
      final contrast = 1.05 / (luminance(c) + 0.05);
      y = ((contrast - penMinContrast) / (penMaxContrast - penMinContrast)).clamp(0.0, 1.0);
    }
    // Only colours the field really holds (a preset black, say, has no place in it).
    final back = colourAt(x, y, highlight: highlight);
    final off = [(back.r - c.r).abs(), (back.g - c.g).abs(), (back.b - c.b).abs()].reduce(math.max);
    return off < 0.08 ? (x, y) : null;
  }

  static double contrastOnWhite(Color c) => 1.05 / (luminance(c) + 0.05);

  /// WCAG relative luminance.
  static double luminance(Color c) {
    double ch(double v) => v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
    return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
  }

  static String hexOf(Color c) {
    String two(double v) => (v * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    return '#${two(c.r)}${two(c.g)}${two(c.b)}'.toUpperCase();
  }

  static Color? parse(String hex) {
    final m = RegExp(r'^#([0-9a-fA-F]{6})$').firstMatch(hex);
    if (m == null) return null;
    return Color(0xFF000000 | int.parse(m.group(1)!, radix: 16));
  }

  /// A spoken name for a saved colour, such as "dark blue", so VoiceOver can tell them apart.
  static String describe(String hex) {
    final c = parse(hex);
    if (c == null) return 'colour';
    final (h, s, l) = _toHsl(c);
    final shade = l < 0.25
        ? 'dark '
        : l > 0.7
            ? 'light '
            : '';
    if (s < 0.12) return l < 0.2 ? 'black' : '${shade}grey';
    const names = [
      (15.0, 'red'),
      (40.0, 'orange'),
      (65.0, 'yellow'),
      (90.0, 'lime'),
      (150.0, 'green'),
      (185.0, 'teal'),
      (205.0, 'cyan'),
      (250.0, 'blue'),
      (280.0, 'violet'),
      (320.0, 'purple'),
      (345.0, 'pink'),
      (361.0, 'red'),
    ];
    final name = names.firstWhere((n) => h < n.$1).$2;
    return '$shade$name';
  }

  static Color _hsl(double h, double s, double l) {
    final c = (1 - (2 * l - 1).abs()) * s;
    final hp = (h % 360) / 60;
    final x = c * (1 - (hp % 2 - 1).abs());
    final (r, g, b) = switch (hp.floor()) {
      0 => (c, x, 0.0),
      1 => (x, c, 0.0),
      2 => (0.0, c, x),
      3 => (0.0, x, c),
      4 => (x, 0.0, c),
      _ => (c, 0.0, x),
    };
    final m = l - c / 2;
    return Color.from(alpha: 1, red: r + m, green: g + m, blue: b + m);
  }

  static (double, double, double) _toHsl(Color c) {
    final r = c.r, g = c.g, b = c.b;
    final mx = math.max(r, math.max(g, b)), mn = math.min(r, math.min(g, b));
    final l = (mx + mn) / 2;
    if (mx == mn) return (0, 0, l);
    final d = mx - mn;
    final s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn);
    double h;
    if (mx == r) {
      h = ((g - b) / d) % 6;
    } else if (mx == g) {
      h = (b - r) / d + 2;
    } else {
      h = (r - g) / d + 4;
    }
    return ((h * 60 + 360) % 360, s, l);
  }
}
