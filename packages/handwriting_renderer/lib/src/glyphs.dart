import 'dart:math' as math;

/// A point in glyph units or page units (y grows downward).
class Pt {
  const Pt(this.x, this.y);
  final double x;
  final double y;

  @override
  bool operator ==(Object other) => other is Pt && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(x, y);

  @override
  String toString() => '($x, $y)';
}

/// One glyph as centreline strokes in glyph units: cap height 10 (y 0 to 10,
/// baseline at y 10), x height from y 4, descenders to y 13. A stroke with one
/// point is a dot.
class GlyphPath {
  GlyphPath(List<List<Pt>> strokes, {double? advance})
      : strokes = List.unmodifiable([for (final s in strokes) List<Pt>.unmodifiable(s)]),
        advance = advance ?? _maxX(strokes) + GlyphAtlas.letterGap;

  final List<List<Pt>> strokes;

  /// Horizontal distance to the next glyph's origin, in glyph units.
  final double advance;

  static double _maxX(List<List<Pt>> strokes) {
    var m = 0.0;
    for (final s in strokes) {
      for (final p in s) {
        if (p.x > m) m = p.x;
      }
    }
    return m;
  }
}

/// The fixed glyph set (ARCHITECTURE 4.5): centreline paths for the
/// characters the alpha pack uses. Anything else is unsupported and the card
/// falls back to typeset text.
abstract interface class GlyphAtlas {
  /// Space between glyphs, in glyph units.
  static const double letterGap = 1.6;

  /// Width of a space, in glyph units.
  static const double spaceAdvance = 4.0;

  /// Cap height in glyph units.
  static const double capHeight = 10;

  /// Distance from one baseline to the next, in glyph units.
  static const double lineHeight = 16;

  /// Lowest descender, in glyph units.
  static const double descender = 13;

  /// The centreline strokes of [ch], or null if the atlas has no glyph for it.
  /// A space has a glyph with no strokes.
  GlyphPath? glyph(String ch);

  /// [glyph]'s advance; throws for an unsupported character.
  double advance(String ch);

  bool supports(String ch);
}

/// The built in atlas. Arcs are sampled at fixed angles and every coordinate
/// is rounded to 3 decimals when the table is built, so layout never depends
/// on the platform's sin and cos beyond that rounding.
class BuiltInGlyphs implements GlyphAtlas {
  BuiltInGlyphs._();

  static final BuiltInGlyphs instance = BuiltInGlyphs._();

  /// Characters folded onto one glyph before lookup.
  static const Map<String, String> aliases = {
    '−': '-', // minus sign
    '–': '-', // en dash
    '’': "'", // right single quote
    ' ': ' ', // no break space
  };

  late final Map<String, GlyphPath> _table = _build();

  @override
  GlyphPath? glyph(String ch) => _table[aliases[ch] ?? ch];

  @override
  bool supports(String ch) => glyph(ch) != null;

  @override
  double advance(String ch) {
    final g = glyph(ch);
    if (g == null) throw ArgumentError.value(ch, 'ch', 'no glyph');
    return g.advance;
  }

  /// Every character with a glyph, in a stable order.
  Iterable<String> get characters => _table.keys;
}

double _r3(double v) => (v * 1000).roundToDouble() / 1000;

/// Points on an ellipse from [a0] to [a1] degrees (0 is right, 90 is down),
/// one sample per 15 degrees or less, ends included.
List<Pt> _arc(double cx, double cy, double rx, double ry, double a0, double a1) {
  final n = math.max(2, ((a1 - a0).abs() / 15).ceil());
  return [
    for (var i = 0; i <= n; i++)
      () {
        final a = (a0 + (a1 - a0) * i / n) * math.pi / 180;
        return Pt(_r3(cx + rx * math.cos(a)), _r3(cy + ry * math.sin(a)));
      }(),
  ];
}

List<Pt> _p(List<List<num>> xy) => [for (final v in xy) Pt(v[0].toDouble(), v[1].toDouble())];

List<Pt> _dot(num x, num y) => [Pt(x.toDouble(), y.toDouble())];

Map<String, GlyphPath> _build() {
  GlyphPath g(List<List<Pt>> s, {double? advance}) => GlyphPath(s, advance: advance);
  final o = <String, GlyphPath>{};

  o[' '] = GlyphPath(const [], advance: GlyphAtlas.spaceAdvance);

  // Digits, cap height.
  o['0'] = g([_arc(3, 5, 3, 5, -90, 270)]);
  o['1'] = g([_p([[1.2, 2], [3, 0], [3, 10]])]);
  o['2'] = g([[..._arc(3, 3, 3, 3, -160, 30), ..._p([[0, 10], [6, 10]])]]);
  o['3'] = g([[..._arc(3, 2.5, 2.8, 2.5, -150, 90), ..._arc(3, 7.5, 3, 2.5, -90, 150)]]);
  o['4'] = g([_p([[4.5, 10], [4.5, 0], [0, 7], [6, 7]])]);
  o['5'] = g([[..._p([[5.5, 0], [1, 0], [0.6, 4.2]]), ..._arc(3, 6.8, 3, 3.2, -130, 150)]]);
  o['6'] = g([[..._arc(3.2, 5, 3, 5, -60, -200), ..._arc(3, 7, 3, 3, 180, 540)]]);
  o['7'] = g([_p([[0, 0], [6, 0], [2, 10]])]);
  o['8'] = g([[..._arc(3, 2.5, 2.5, 2.5, 90, 450), ..._arc(3, 7.5, 3, 2.5, -90, 270)]]);
  o['9'] = g([[..._arc(3, 3, 3, 3, 0, 360), ..._p([[5.2, 10]])]]);

  // Lower case, x height from y 4.
  o['a'] = g([_arc(2.8, 7, 2.8, 3, 0, -360), _p([[5.6, 4], [5.6, 10]])]);
  o['b'] = g([_p([[0, 0], [0, 10]]), _arc(2.8, 7, 2.8, 3, -180, 180)]);
  o['c'] = g([_arc(3, 7, 3, 3, -40, -320)]);
  o['d'] = g([_arc(2.8, 7, 2.8, 3, 0, -360), _p([[5.6, 0], [5.6, 10]])]);
  o['e'] = g([[..._p([[0.1, 7]]), ..._arc(3, 7, 2.9, 3, 0, -320)]]);
  o['f'] = g([[..._arc(4.5, 2, 1.8, 2, -30, -180), ..._p([[2.7, 10]])], _p([[1, 4.5], [5, 4.5]])]);
  o['g'] = g([_arc(2.8, 7, 2.8, 3, 0, -360), [..._p([[5.6, 4]]), ..._arc(3, 11.5, 2.6, 1.5, 0, 150)]]);
  o['h'] = g([_p([[0, 0], [0, 10]]), [..._arc(2.7, 6.5, 2.7, 2.5, 180, 360), ..._p([[5.4, 10]])]]);
  o['i'] = g([_p([[1, 4], [1, 10]]), _dot(1, 2)]);
  o['j'] = g([[..._p([[3, 4]]), ..._arc(1.5, 11.5, 1.5, 1.5, 0, 150)], _dot(3, 2)]);
  o['k'] = g([_p([[0, 0], [0, 10]]), _p([[4.5, 4], [0, 7.5], [5, 10]])]);
  o['l'] = g([_p([[1, 0], [1, 10]])]);
  o['m'] = g([
    _p([[0, 4], [0, 10]]),
    [..._arc(1.9, 6.2, 1.9, 2, 180, 360), ..._p([[3.8, 10]])],
    [..._arc(5.7, 6.2, 1.9, 2, 180, 360), ..._p([[7.6, 10]])],
  ]);
  o['n'] = g([_p([[0, 4], [0, 10]]), [..._arc(2.6, 6.5, 2.6, 2.5, 180, 360), ..._p([[5.2, 10]])]]);
  o['o'] = g([_arc(3, 7, 3, 3, -90, 270)]);
  o['p'] = g([_p([[0, 4], [0, 13]]), _arc(2.8, 7, 2.8, 3, -180, 180)]);
  o['q'] = g([_arc(2.8, 7, 2.8, 3, 0, -360), _p([[5.6, 4], [5.6, 13]])]);
  o['r'] = g([_p([[0, 4], [0, 10]]), _arc(2.5, 6.8, 2.5, 2.6, 180, 300)]);
  o['s'] = g([[..._arc(2.8, 5.5, 2.4, 1.5, -30, -270), ..._arc(2.8, 8.5, 2.6, 1.5, -90, 150)]]);
  o['t'] = g([[..._p([[2, 1.5]]), ..._arc(3.5, 9, 1.5, 1, 180, 90)], _p([[0.4, 4.5], [4.6, 4.5]])]);
  o['u'] = g([[..._p([[0, 4]]), ..._arc(2.6, 7.5, 2.6, 2.5, 180, 0), ..._p([[5.2, 4]])], _p([[5.2, 4], [5.2, 10]])]);
  o['v'] = g([_p([[0, 4], [2.8, 10], [5.6, 4]])]);
  o['w'] = g([_p([[0, 4], [1.8, 10], [3.6, 5.5], [5.4, 10], [7.2, 4]])]);
  o['x'] = g([_p([[0, 4], [5, 10]]), _p([[5, 4], [0, 10]])]);
  o['y'] = g([_p([[0, 4], [2.8, 10]]), _p([[5.6, 4], [1.5, 13]])]);
  o['z'] = g([_p([[0, 4], [5, 4], [0, 10], [5, 10]])]);

  // Upper case, cap height.
  o['A'] = g([_p([[0, 10], [3.2, 0], [6.4, 10]]), _p([[1.2, 6.2], [5.2, 6.2]])]);
  o['B'] = g([
    _p([[0, 0], [0, 10]]),
    [..._p([[0, 0]]), ..._arc(3, 2.5, 2.5, 2.5, -90, 90), ..._p([[0, 5]])],
    [..._p([[0, 5]]), ..._arc(3.3, 7.5, 2.7, 2.5, -90, 90), ..._p([[0, 10]])],
  ]);
  o['C'] = g([_arc(4, 5, 4, 5, -40, -320)]);
  o['D'] = g([_p([[0, 0], [0, 10]]), [..._p([[0, 0]]), ..._arc(2, 5, 4, 5, -90, 90), ..._p([[0, 10]])]]);
  o['E'] = g([_p([[5, 0], [0, 0], [0, 10], [5, 10]]), _p([[0, 5], [4, 5]])]);
  o['F'] = g([_p([[5, 0], [0, 0], [0, 10]]), _p([[0, 5], [4, 5]])]);
  o['G'] = g([[..._arc(4, 5, 4, 5, -40, -360), ..._p([[4.5, 5]])]]);
  o['H'] = g([_p([[0, 0], [0, 10]]), _p([[6, 0], [6, 10]]), _p([[0, 5], [6, 5]])]);
  o['I'] = g([_p([[1, 0], [1, 10]])]);
  o['J'] = g([[..._p([[5, 0]]), ..._arc(2.5, 7.5, 2.5, 2.5, 0, 180)]]);
  o['K'] = g([_p([[0, 0], [0, 10]]), _p([[5.5, 0], [0, 6]]), _p([[1.8, 4], [6, 10]])]);
  o['L'] = g([_p([[0, 0], [0, 10], [5, 10]])]);
  o['M'] = g([_p([[0, 10], [0, 0], [3.5, 7], [7, 0], [7, 10]])]);
  o['N'] = g([_p([[0, 10], [0, 0], [6, 10], [6, 0]])]);
  o['O'] = g([_arc(4, 5, 4, 5, -90, 270)]);
  o['P'] = g([_p([[0, 10], [0, 0]]), [..._p([[0, 0]]), ..._arc(3, 2.75, 2.5, 2.75, -90, 90), ..._p([[0, 5.5]])]]);
  o['Q'] = g([_arc(4, 5, 4, 5, -90, 270), _p([[4.5, 7.5], [8, 10.5]])]);
  o['R'] = g([
    _p([[0, 10], [0, 0]]),
    [..._p([[0, 0]]), ..._arc(3, 2.75, 2.5, 2.75, -90, 90), ..._p([[0, 5.5]])],
    _p([[2.5, 5.5], [6, 10]]),
  ]);
  o['S'] = g([[..._arc(3, 2.5, 2.8, 2.5, -30, -270), ..._arc(3, 7.5, 3, 2.5, -90, 150)]]);
  o['T'] = g([_p([[0, 0], [6, 0]]), _p([[3, 0], [3, 10]])]);
  o['U'] = g([[..._p([[0, 0]]), ..._arc(3, 6.5, 3, 3.5, 180, 0), ..._p([[6, 0]])]]);
  o['V'] = g([_p([[0, 0], [3, 10], [6, 0]])]);
  o['W'] = g([_p([[0, 0], [2, 10], [4, 3], [6, 10], [8, 0]])]);
  o['X'] = g([_p([[0, 0], [6, 10]]), _p([[6, 0], [0, 10]])]);
  o['Y'] = g([_p([[0, 0], [3, 5], [6, 0]]), _p([[3, 5], [3, 10]])]);
  o['Z'] = g([_p([[0, 0], [6, 0], [0, 10], [6, 10]])]);

  // Signs and punctuation. The maths axis is y 6.
  o['+'] = g([_p([[0, 6], [5, 6]]), _p([[2.5, 3.5], [2.5, 8.5]])]);
  o['-'] = g([_p([[0, 6], [4.5, 6]])]);
  o['='] = g([_p([[0, 4.8], [5, 4.8]]), _p([[0, 7.2], [5, 7.2]])]);
  o['×'] = g([_p([[0.5, 4], [4.5, 8]]), _p([[4.5, 4], [0.5, 8]])]);
  o['÷'] = g([_p([[0, 6], [5, 6]]), _dot(2.5, 3.8), _dot(2.5, 8.2)]);
  o['/'] = g([_p([[0, 10.5], [4, 0]])]);
  o['('] = g([_arc(3.5, 5, 3, 6.5, -130, -230)]);
  o[')'] = g([_arc(-1.5, 5, 3, 6.5, -50, 50)]);
  o['.'] = g([_dot(0.5, 10)]);
  o[','] = g([_p([[0.8, 9.5], [0, 11.5]])]);
  o['?'] = g([[..._arc(3, 2.5, 2.5, 2.5, -160, 60), ..._p([[3, 6], [3, 7.5]])], _dot(3, 10)]);
  o['!'] = g([_p([[0.5, 0], [0.5, 7]]), _dot(0.5, 10)]);
  o["'"] = g([_p([[0.5, 0], [0.5, 2.5]])]);
  o[':'] = g([_dot(0.5, 5), _dot(0.5, 9.5)]);
  return o;
}
