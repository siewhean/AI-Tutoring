import 'package:universal_ink/universal_ink.dart';

import 'glyphs.dart';

/// A layout refusal with a stable code.
///
/// * `no_fit`: the text or template does not fit the space left in the region
///   at the smallest allowed size;
/// * `empty_region`: the region has no usable area;
/// * `unsupported_template`: not `balance_scale` or `number_line`;
/// * `template_params`: the card lacks the params the template draws.
class LayoutError implements Exception {
  LayoutError(this.code, [this.detail = '']);
  final String code;
  final String detail;
  @override
  String toString() => 'LayoutError($code${detail.isEmpty ? '' : ': $detail'})';
}

/// How a laid out card is shown.
enum CardForm {
  /// Handwritten: [LaidOutCard.strokes] are drawn by the pen and committed.
  ink,

  /// A character has no glyph: the text is set in the system font inside
  /// [LaidOutCard.bounds] and nothing is committed to the page.
  typeset,
}

/// One card, laid out in page units (ARCHITECTURE 4.5).
class LaidOutCard {
  LaidOutCard({
    required List<List<Pt>> strokes,
    required this.bounds,
    required this.caption,
    required this.accessibilityText,
    this.form = CardForm.ink,
    this.typesetText,
    this.typesetCapHeight = 0,
  }) : strokes = List.unmodifiable([for (final s in strokes) List<Pt>.unmodifiable(s)]);

  /// Centreline strokes in page units, in writing order.
  final List<List<Pt>> strokes;

  /// The area the card covers, inside its region.
  final Bounds bounds;

  /// Pack text, shown in the caption strip.
  final String caption;

  /// What a screen reader says for the card.
  final String accessibilityText;

  final CardForm form;

  /// For [CardForm.typeset]: the text and its cap height in page units.
  final String? typesetText;
  final double typesetCapHeight;

  bool get isInk => form == CardForm.ink;
}

/// Lays text out as handwriting inside a region, deterministically: the same
/// text, region and top give the same strokes to 0.01 page units on every
/// platform, and no point falls outside the region.
class TextLayout {
  TextLayout({
    GlyphAtlas? atlas,
    this.padding = 8,
    this.minCap = 12,
  }) : atlas = atlas ?? BuiltInGlyphs.instance;

  final GlyphAtlas atlas;

  /// Space kept clear inside the region's edge, in page units.
  final double padding;

  /// Smallest cap height used before a card is refused with `no_fit`.
  final double minCap;

  /// Step between candidate cap heights.
  static const double capStep = 2;

  /// The usable box of [region] below [top] (page units), or throws
  /// `empty_region`.
  Bounds usable(Bounds region, {double? top}) {
    final y0 = (top ?? region.y0) < region.y0 ? region.y0 : (top ?? region.y0);
    final b = Bounds(region.x0 + padding, y0 + padding, region.x1 - padding, region.y1 - padding);
    if (b.width <= 0 || b.height <= 0) throw LayoutError('empty_region');
    return b;
  }

  /// Whether every character of [text] has a glyph.
  bool supports(String text) => text.split('').every(atlas.supports);

  /// Lays [text] out from the top left of [region] below [top], at the largest
  /// cap height from [maxCap] down to [minCap] (in steps of [capStep]) at which
  /// the wrapped lines fit. With an unsupported character the card is
  /// [CardForm.typeset].
  LaidOutCard layout(
    String text, {
    required Bounds region,
    double? top,
    double maxCap = 28,
    double? minCapOverride,
    String? caption,
    String? accessibilityText,
  }) {
    final box = usable(region, top: top);
    final clean = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (clean.isEmpty) throw LayoutError('no_fit', 'empty text');
    final typeset = !supports(clean);
    final floorCap = minCapOverride ?? minCap;
    for (var cap = maxCap; cap >= floorCap - 1e-9; cap -= capStep) {
      final s = cap / GlyphAtlas.capHeight;
      final lines = _wrap(clean, box.width / s, typeset);
      if (lines == null) continue;
      final height = ((lines.length - 1) * GlyphAtlas.lineHeight + GlyphAtlas.descender) * s;
      if (height > box.height + 1e-9) continue;
      var widest = 0.0;
      for (final l in lines) {
        final w = _width(l, typeset);
        if (w > widest) widest = w;
      }
      final bounds = Bounds(box.x0, box.y0, _r2(box.x0 + widest * s), _r2(box.y0 + height));
      if (typeset) {
        return LaidOutCard(
          strokes: const [],
          bounds: bounds,
          caption: caption ?? clean,
          accessibilityText: accessibilityText ?? clean,
          form: CardForm.typeset,
          typesetText: lines.join('\n'),
          typesetCapHeight: cap,
        );
      }
      final strokes = <List<Pt>>[];
      for (var i = 0; i < lines.length; i++) {
        strokes.addAll(placeLine(lines[i], x: box.x0, top: box.y0 + i * GlyphAtlas.lineHeight * s, scale: s));
      }
      return LaidOutCard(
        strokes: strokes,
        bounds: bounds,
        caption: caption ?? clean,
        accessibilityText: accessibilityText ?? clean,
      );
    }
    throw LayoutError('no_fit', '"$clean" in ${box.width} x ${box.height}');
  }

  /// Width of [line] in glyph units, from the first glyph's origin to the end
  /// of the last glyph (its trailing letter gap left out).
  double width(String line) => _width(line, false);

  /// The strokes of one line with its cap top at [top] and its first glyph's
  /// origin at [x], scaled by [scale] page units per glyph unit.
  List<List<Pt>> placeLine(String line, {required double x, required double top, required double scale}) {
    final out = <List<Pt>>[];
    var pen = 0.0;
    for (final ch in line.split('')) {
      final g = atlas.glyph(ch)!;
      for (final s in g.strokes) {
        out.add([for (final p in s) Pt(_r2(x + (pen + p.x) * scale), _r2(top + p.y * scale))]);
      }
      pen += g.advance;
    }
    return out;
  }

  double _width(String line, bool typeset) {
    if (line.isEmpty) return 0;
    if (typeset) return line.length * _typesetAdvance;
    var w = 0.0;
    for (final ch in line.split('')) {
      w += atlas.advance(ch);
    }
    return w - GlyphAtlas.letterGap;
  }

  /// Average advance used to size typeset text, in glyph units.
  static const double _typesetAdvance = 6.2;

  /// Greedy word wrap to [maxWidth] glyph units; null if one word is wider.
  List<String>? _wrap(String text, double maxWidth, bool typeset) {
    final lines = <String>[];
    var cur = '';
    for (final word in text.split(' ')) {
      if (_width(word, typeset) > maxWidth + 1e-9) return null;
      final next = cur.isEmpty ? word : '$cur $word';
      if (_width(next, typeset) <= maxWidth + 1e-9) {
        cur = next;
      } else {
        lines.add(cur);
        cur = word;
      }
    }
    if (cur.isNotEmpty) lines.add(cur);
    return lines;
  }
}

/// Rounds to 0.01 page units, so golden output does not depend on the last
/// bits of floating point arithmetic.
double _r2(double v) => (v * 100).roundToDouble() / 100;

/// [_r2] for other files in this package.
double roundPage(double v) => _r2(v);
