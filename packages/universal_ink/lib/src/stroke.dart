/// Strokes in logical page units with a top left origin (schema 2.1).

enum InkLayer { studentInk, aiMark, aiTeaching }

enum InkAuthor { student, ai }

const Map<InkLayer, String> _layerNames = {
  InkLayer.studentInk: 'student_ink',
  InkLayer.aiMark: 'ai_mark',
  InkLayer.aiTeaching: 'ai_teaching',
};

InkLayer layerFromJson(String v) =>
    _layerNames.entries.firstWhere((e) => e.value == v, orElse: () => throw FormatException('layer $v')).key;

String layerToJson(InkLayer l) => _layerNames[l]!;

InkAuthor authorFromJson(String v) => switch (v) {
      'student' => InkAuthor.student,
      'ai' => InkAuthor.ai,
      _ => throw FormatException('author $v'),
    };

String authorToJson(InkAuthor a) => a == InkAuthor.student ? 'student' : 'ai';

/// Which layers each author may write.
bool authorMayWrite(InkAuthor a, InkLayer l) =>
    a == InkAuthor.student ? l == InkLayer.studentInk : l != InkLayer.studentInk;

class InkPoint {
  const InkPoint(this.x, this.y, this.tMs, {this.pressure, this.tiltRad, this.azimuthRad});

  final double x;
  final double y;
  final int tMs;
  final double? pressure;
  final double? tiltRad;
  final double? azimuthRad;

  factory InkPoint.fromJson(Map<String, dynamic> j) => InkPoint(
        (j['x'] as num).toDouble(),
        (j['y'] as num).toDouble(),
        j['t_ms'] as int,
        pressure: (j['pressure'] as num?)?.toDouble(),
        tiltRad: (j['tilt_rad'] as num?)?.toDouble(),
        azimuthRad: (j['azimuth_rad'] as num?)?.toDouble(),
      );

  Map<String, dynamic> toJson() => {
        'x': x,
        'y': y,
        't_ms': tMs,
        if (pressure != null) 'pressure': pressure,
        if (tiltRad != null) 'tilt_rad': tiltRad,
        if (azimuthRad != null) 'azimuth_rad': azimuthRad,
      };

  InkPoint moved(double nx, double ny) =>
      InkPoint(nx, ny, tMs, pressure: pressure, tiltRad: tiltRad, azimuthRad: azimuthRad);

  @override
  bool operator ==(Object other) =>
      other is InkPoint &&
      other.x == x &&
      other.y == y &&
      other.tMs == tMs &&
      other.pressure == pressure &&
      other.tiltRad == tiltRad &&
      other.azimuthRad == azimuthRad;

  @override
  int get hashCode => Object.hash(x, y, tMs, pressure, tiltRad, azimuthRad);
}

class Bounds {
  const Bounds(this.x0, this.y0, this.x1, this.y1);
  final double x0, y0, x1, y1;
  double get width => x1 - x0;
  double get height => y1 - y0;
}

class Stroke {
  Stroke({
    required this.strokeId,
    required this.layer,
    required this.tool,
    required this.brushVersion,
    required this.width,
    required this.color,
    required List<InkPoint> points,
    List<String> parentStrokeIds = const [],
  })  : points = List.unmodifiable(points),
        parentStrokeIds = List.unmodifiable(parentStrokeIds) {
    if (this.points.isEmpty) throw ArgumentError('a stroke needs at least one point');
  }

  final String strokeId;
  final InkLayer layer;
  final String tool;
  final String brushVersion;

  /// Whether this is a highlighter mark: translucent colour behind the ink, never handwriting,
  /// so it never joins a line object, a crop or a mark request.
  bool get isHighlight => brushVersion.startsWith('highlighter');
  final double width;
  final String color;
  final List<InkPoint> points;
  final List<String> parentStrokeIds;

  factory Stroke.fromJson(Map<String, dynamic> j) => Stroke(
        strokeId: j['stroke_id'] as String,
        layer: layerFromJson(j['layer'] as String),
        tool: j['tool'] as String,
        brushVersion: j['brush_version'] as String,
        width: (j['width'] as num).toDouble(),
        color: j['color'] as String,
        points: [for (final p in j['points'] as List) InkPoint.fromJson(p as Map<String, dynamic>)],
        parentStrokeIds: [for (final p in j['parent_stroke_ids'] as List) p as String],
      );

  Map<String, dynamic> toJson() => {
        'stroke_id': strokeId,
        'layer': layerToJson(layer),
        'tool': tool,
        'brush_version': brushVersion,
        'width': width,
        'color': color,
        'points': [for (final p in points) p.toJson()],
        'parent_stroke_ids': parentStrokeIds,
      };

  Bounds get bounds {
    var x0 = points.first.x, y0 = points.first.y, x1 = x0, y1 = y0;
    for (final p in points) {
      if (p.x < x0) x0 = p.x;
      if (p.y < y0) y0 = p.y;
      if (p.x > x1) x1 = p.x;
      if (p.y > y1) y1 = p.y;
    }
    return Bounds(x0, y0, x1, y1);
  }

  /// Affine map with matrix [a, b, c, d, tx, ty]: x' = a x + c y + tx, y' = b x + d y + ty.
  /// The order of operations matches tools/reference_ink.py exactly.
  Stroke transformed(List<double> m) {
    final a = m[0], b = m[1], c = m[2], d = m[3], tx = m[4], ty = m[5];
    return Stroke(
      strokeId: strokeId,
      layer: layer,
      tool: tool,
      brushVersion: brushVersion,
      width: width,
      color: color,
      points: [for (final p in points) p.moved(a * p.x + c * p.y + tx, b * p.x + d * p.y + ty)],
      parentStrokeIds: parentStrokeIds,
    );
  }

  @override
  bool operator ==(Object other) {
    if (other is! Stroke) return false;
    if (other.strokeId != strokeId ||
        other.layer != layer ||
        other.tool != tool ||
        other.brushVersion != brushVersion ||
        other.width != width ||
        other.color != color ||
        other.points.length != points.length ||
        other.parentStrokeIds.length != parentStrokeIds.length) {
      return false;
    }
    for (var i = 0; i < points.length; i++) {
      if (other.points[i] != points[i]) return false;
    }
    for (var i = 0; i < parentStrokeIds.length; i++) {
      if (other.parentStrokeIds[i] != parentStrokeIds[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(strokeId, layer, points.length, width);
}
