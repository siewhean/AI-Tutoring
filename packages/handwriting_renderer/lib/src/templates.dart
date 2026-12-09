import 'dart:math' as math;

import 'package:universal_ink/universal_ink.dart';

import 'glyphs.dart';
import 'layout.dart';

/// The two alpha templates (ARCHITECTURE 4.5): `balance_scale` and
/// `number_line`. Each is drawn in its own virtual box, scaled uniformly to the
/// space left in the region, and labelled with the card's params in the same
/// glyphs as the rest of the AI's writing. Params reach here only after the
/// server's answer gate and the client's envelope check, so the template draws
/// nothing the student may not see.
class Templates {
  Templates(this.text);

  final TextLayout text;

  static const supported = {'balance_scale', 'number_line'};

  LaidOutCard layout(
    String template,
    Map<String, Object?> params, {
    required Bounds region,
    double? top,
    double? targetCapHeight,
    required String caption,
  }) =>
      switch (template) {
        'balance_scale' =>
          balanceScale(params, region: region, top: top, targetCapHeight: targetCapHeight, caption: caption),
        'number_line' =>
          numberLine(params, region: region, top: top, targetCapHeight: targetCapHeight, caption: caption),
        _ => throw LayoutError('unsupported_template', template),
      };

  /// A level balance:
  /// * `{a, b, c, v}`: `{a}{v} + {b}` on the left pan, `{c}` on the right;
  /// * `{a, b, d, v}`: `- {b}` shown above both pans, `{a}{v}` on left, `{d}` on right;
  /// * `{a, s, v}`: `÷ {a}` shown above both pans, `{v}` on left, `{s}` on right.
  LaidOutCard balanceScale(
    Map<String, Object?> params, {
    required Bounds region,
    double? top,
    double? targetCapHeight,
    required String caption,
  }) {
    final maxScale = targetCapHeight == null ? 1.5 : (targetCapHeight / 20.0).clamp(0.45, 1.5);
    final a = params['a'], b = params['b'], c = params['c'], d = params['d'], s = params['s'], v = params['v'];
    if (a is int && b is int && c is int && v is String) {
      final left = '$a$v + $b', right = '$c';
      for (final str in [left, right]) {
        if (!text.supports(str)) throw LayoutError('template_params', 'no glyph in "$str"');
      }
      const vw = 300.0, vh = 180.0;
      final f = _Frame.fit(text.usable(region, top: top), vw, vh, minScale: 0.35, maxScale: maxScale);

      final strokes = <List<Pt>>[
        f.poly([[40, 110], [260, 110]]), // beam, level
        f.poly([[150, 110], [125, 172], [175, 172], [150, 110]]), // fulcrum
        f.poly([[100, 172], [200, 172]]), // ground
        f.poly([[60, 110], [60, 96]]), // left post
        f.arc(60, 88, 40, 8, 180, 0), // left pan, open upward
        f.poly([[240, 110], [240, 96]]),
        f.arc(240, 88, 40, 8, 180, 0),
      ];
      strokes.addAll(_label(f, left, cx: 60, baseline: 84, maxWidth: 76, maxCap: 20));
      strokes.addAll(_label(f, right, cx: 240, baseline: 84, maxWidth: 76, maxCap: 20));
      return LaidOutCard(
        strokes: strokes,
        bounds: f.bounds(vw, vh),
        caption: caption,
        accessibilityText: 'Balance scale, level. Left pan: $left. Right pan: $right.',
      );
    }

    final String left, right, op;
    final bool isFinal;
    if (a is int && b is int && d is int && v is String && c == null && s == null) {
      left = '$a$v';
      right = '$d';
      op = '- $b';
      isFinal = false;
    } else if (a is int && s is int && v is String && c == null && d == null) {
      left = v;
      right = '$s';
      op = '÷ $a';
      isFinal = true;
    } else {
      throw LayoutError('template_params', 'balance_scale needs {a,b,c,v}, {a,b,d,v}, or {a,s,v}');
    }
    for (final str in [left, right, op, '=']) {
      if (!text.supports(str)) throw LayoutError('template_params', 'no glyph in "$str"');
    }
    const vw = 300.0, vh = 180.0;
    final f = _Frame.fit(text.usable(region, top: top), vw, vh, minScale: 0.35, maxScale: maxScale);
    final strokes = <List<Pt>>[
      f.poly([[40, 110], [260, 110]]), // beam, level
      f.poly([[150, 110], [125, 172], [175, 172], [150, 110]]), // fulcrum
      f.poly([[100, 172], [200, 172]]), // ground
      if (isFinal) f.poly([[100, 177], [200, 177]]), // subtle double underline for final solved state
      f.poly([[60, 110], [60, 96]]), // left post
      f.arc(60, 88, 40, 8, 180, 0), // left pan, open upward
      f.poly([[240, 110], [240, 96]]),
      f.arc(240, 88, 40, 8, 180, 0),
    ];
    for (final cx in const [60.0, 240.0]) {
      strokes.addAll(_label(f, op, cx: cx, baseline: 34, maxWidth: 68, maxCap: 15));
      strokes.add(f.poly([[cx, 40], [cx, 54]]));
      strokes.add(f.poly([[cx - 4, 49], [cx, 54], [cx + 4, 49]]));
    }
    final panCap = isFinal ? 22.0 : 20.0;
    strokes.addAll(_label(f, left, cx: 60, baseline: 84, maxWidth: 76, maxCap: panCap));
    strokes.addAll(_label(f, '=', cx: 150, baseline: 84, maxWidth: 24, maxCap: 18));
    strokes.addAll(_label(f, right, cx: 240, baseline: 84, maxWidth: 76, maxCap: panCap));
    return LaidOutCard(
      strokes: strokes,
      bounds: f.bounds(vw, vh),
      caption: caption,
      accessibilityText: 'Balance scale, level after $op on both sides. Left pan: $left. Right pan: $right.',
    );
  }

  /// A number line through 0 and every int param, with a dot at each param.
  LaidOutCard numberLine(
    Map<String, Object?> params, {
    required Bounds region,
    double? top,
    double? targetCapHeight,
    required String caption,
  }) {
    final values = {for (final p in params.values) if (p is int) p}.toList()..sort();
    if (values.isEmpty) throw LayoutError('template_params', 'number_line needs an int param');
    var lo = math.min(0, values.first), hi = math.max(0, values.last);
    if (hi - lo < 10) hi = lo + 10;
    var step = 1;
    for (final s in const [1, 2, 5, 10, 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000]) {
      step = s;
      if ((hi - lo) / s <= 20) break;
    }
    lo = (lo / step).floor() * step;
    hi = (hi / step).ceil() * step;

    const vw = 300.0, vh = 80.0, x0 = 20.0, x1 = 280.0, y = 36.0;
    final maxScale = targetCapHeight == null ? 1.6 : (targetCapHeight / 16.0).clamp(0.45, 1.6);
    final f = _Frame.fit(text.usable(region, top: top), vw, vh, minScale: 0.5, maxScale: maxScale);
    double xOf(int n) => x0 + (x1 - x0) * (n - lo) / (hi - lo);

    final strokes = <List<Pt>>[
      f.poly([[x0 - 12, y], [x1 + 12, y]]),
      f.poly([[x0 - 6, y - 5], [x0 - 12, y], [x0 - 6, y + 5]]), // arrow heads
      f.poly([[x1 + 6, y - 5], [x1 + 12, y], [x1 + 6, y + 5]]),
    ];
    for (var n = lo; n <= hi; n += step) {
      strokes.add(f.poly([[xOf(n), y - 6], [xOf(n), y + 6]]));
    }
    for (final n in values) {
      strokes.add(f.arc(xOf(n), y, 3.5, 3.5, -90, 270)); // the marked value
    }
    // Labels: the ends, 0 and each param, skipping any that would overlap.
    final labelled = <int>{lo, hi, 0, ...values}.toList()..sort();
    var lastRight = double.negativeInfinity;
    for (final n in labelled) {
      final s = '$n';
      final cap = 10.0;
      final w = text.width(s) * cap / GlyphAtlas.capHeight;
      final left = xOf(n) - w / 2;
      if (left < lastRight + 4) continue;
      strokes.addAll(_label(f, s, cx: xOf(n), baseline: y + 26, maxWidth: 60, maxCap: cap));
      lastRight = left + w;
    }
    return LaidOutCard(
      strokes: strokes,
      bounds: f.bounds(vw, vh),
      caption: caption,
      accessibilityText: 'Number line from $lo to $hi, marked at ${values.join(', ')}.',
    );
  }

  /// [s] centred on [cx], sitting on [baseline], in virtual units.
  List<List<Pt>> _label(_Frame f, String s,
      {required double cx, required double baseline, required double maxWidth, required double maxCap}) {
    final units = text.width(s);
    final cap = math.min(maxCap, maxWidth / units * GlyphAtlas.capHeight);
    final vs = cap / GlyphAtlas.capHeight; // virtual units per glyph unit
    final left = cx - units * vs / 2;
    return text.placeLine(s, x: f.x(left), top: f.y(baseline - cap), scale: vs * f.k);
  }
}

/// Maps a template's virtual box onto page units: uniform scale [k], centred
/// horizontally, top aligned.
class _Frame {
  _Frame(this.ox, this.oy, this.k);

  factory _Frame.fit(Bounds box, double vw, double vh, {required double minScale, required double maxScale}) {
    final k = math.min(maxScale, math.min(box.width / vw, box.height / vh));
    if (k < minScale) throw LayoutError('no_fit', 'template needs ${vw * minScale} x ${vh * minScale}');
    return _Frame(box.x0 + (box.width - vw * k) / 2, box.y0, k);
  }

  final double ox, oy, k;

  double x(double vx) => ox + vx * k;
  double y(double vy) => oy + vy * k;

  Pt pt(num vx, num vy) => Pt(roundPage(x(vx.toDouble())), roundPage(y(vy.toDouble())));

  List<Pt> poly(List<List<num>> xy) => [for (final p in xy) pt(p[0], p[1])];

  List<Pt> arc(double cx, double cy, double rx, double ry, double a0, double a1) {
    final n = math.max(2, ((a1 - a0).abs() / 15).ceil());
    return [
      for (var i = 0; i <= n; i++)
        () {
          final a = (a0 + (a1 - a0) * i / n) * math.pi / 180;
          return pt(cx + rx * math.cos(a), cy + ry * math.sin(a));
        }(),
    ];
  }

  Bounds bounds(double vw, double vh) =>
      Bounds(roundPage(ox), roundPage(oy), roundPage(ox + vw * k), roundPage(oy + vh * k));
}
