import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'lines.dart';
import 'semantic.dart';
import 'stroke.dart';

/// Turns a [CropPlan] into a greyscale PNG for the reading model.
///
/// Only the strokes of the labelled lines are drawn, so the image holds student
/// ink only: no AI layer, no ink outside the question region. Pure Dart, so the
/// output is the same on every device and in CI for the same plan and page.
/// With `marginLabels`, a left margin carries "L1", "L2", ... beside each line,
/// matching the labels the turn request sends.
class CropRenderer {
  CropRenderer(this.notebook, {this.paddingPx = 8, this.labelMarginPx = 36});

  final SemanticNotebook notebook;
  final int paddingPx;
  final int labelMarginPx;

  Future<Uint8List> renderPng(CropPlan plan, {required bool marginLabels}) async {
    final r = rasterize(plan, marginLabels: marginLabels);
    return encodeGreyPng(r.width, r.height, r.pixels);
  }

  /// The raw image, 0 = black ink, 255 = paper. Exposed for tests.
  GreyImage rasterize(CropPlan plan, {required bool marginLabels}) {
    final b = plan.bounds;
    if (b == null) throw StateError('an empty crop plan has nothing to render');
    final s = plan.scale;
    final left = paddingPx + (marginLabels ? labelMarginPx : 0);
    final w = left + (b.width * s).ceil() + paddingPx;
    final h = paddingPx * 2 + (b.height * s).ceil();
    final img = GreyImage(w, h);

    final lines = <LineObject>[];
    for (final id in plan.labels.values) {
      final o = notebook.byId(id);
      if (o is TextLineObject) continue; // typed or confirmed text: sent as text, not drawn
      if (o is! LineObject || !o.isLive) throw StateError('line $id is no longer live; plan the crop again');
      lines.add(o);
    }
    double px(double x) => left + (x - b.x0) * s;
    double py(double y) => paddingPx + (y - b.y0) * s;
    for (final ln in lines) {
      for (final id in ln.strokeIds) {
        final stroke = notebook.page.strokes[id];
        if (stroke == null || stroke.layer != InkLayer.studentInk || stroke.isHighlight) continue;
        final radius = math.max(0.75, stroke.width * s / 2);
        final pts = stroke.points;
        if (pts.length == 1) {
          img.segment(px(pts.first.x), py(pts.first.y), px(pts.first.x), py(pts.first.y), radius);
        }
        for (var i = 1; i < pts.length; i++) {
          img.segment(px(pts[i - 1].x), py(pts[i - 1].y), px(pts[i].x), py(pts[i].y), radius);
        }
      }
    }
    if (marginLabels) {
      plan.labels.forEach((label, id) {
        final o = notebook.byId(id)!;
        final cy = py(o.bounds.y0 + o.bounds.height / 2);
        img.text(label, paddingPx.toDouble(), cy - 7, 2);
      });
    }
    return img;
  }
}

class GreyImage {
  GreyImage(this.width, this.height) : pixels = Uint8List(width * height)..fillRange(0, width * height, 255);
  final int width;
  final int height;
  final Uint8List pixels;

  int at(int x, int y) => pixels[y * width + x];

  /// A round capped thick segment.
  void segment(double ax, double ay, double bx, double by, double radius) {
    final x0 = math.max(0, (math.min(ax, bx) - radius).floor());
    final x1 = math.min(width - 1, (math.max(ax, bx) + radius).ceil());
    final y0 = math.max(0, (math.min(ay, by) - radius).floor());
    final y1 = math.min(height - 1, (math.max(ay, by) + radius).ceil());
    final dx = bx - ax, dy = by - ay;
    final len2 = dx * dx + dy * dy;
    final r2 = radius * radius;
    for (var y = y0; y <= y1; y++) {
      for (var x = x0; x <= x1; x++) {
        final cx = x + 0.5, cy = y + 0.5;
        var t = len2 == 0 ? 0.0 : ((cx - ax) * dx + (cy - ay) * dy) / len2;
        t = t.clamp(0.0, 1.0);
        final ex = ax + t * dx - cx, ey = ay + t * dy - cy;
        if (ex * ex + ey * ey <= r2) pixels[y * width + x] = 0;
      }
    }
  }

  /// Draws [s] with a 5 by 7 bitmap font, each font pixel [k] by [k] image pixels.
  void text(String s, double x, double y, int k) {
    var cx = x.round();
    final top = y.round();
    for (final ch in s.split('')) {
      final rows = _font[ch];
      if (rows == null) {
        cx += 6 * k;
        continue;
      }
      for (var r = 0; r < 7; r++) {
        for (var c = 0; c < 5; c++) {
          if ((rows[r] >> (4 - c)) & 1 == 0) continue;
          for (var yy = 0; yy < k; yy++) {
            for (var xx = 0; xx < k; xx++) {
              final px = cx + c * k + xx, py = top + r * k + yy;
              if (px >= 0 && px < width && py >= 0 && py < height) pixels[py * width + px] = 0;
            }
          }
        }
      }
      cx += 6 * k;
    }
  }
}

const Map<String, List<int>> _font = {
  'L': [0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F],
  '0': [0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E],
  '1': [0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E],
  '2': [0x0E, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1F],
  '3': [0x1F, 0x02, 0x04, 0x02, 0x01, 0x11, 0x0E],
  '4': [0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02],
  '5': [0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E],
  '6': [0x06, 0x08, 0x10, 0x1E, 0x11, 0x11, 0x0E],
  '7': [0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08],
  '8': [0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E],
  '9': [0x0E, 0x11, 0x11, 0x0F, 0x01, 0x02, 0x0C],
};

/// An 8 bit greyscale PNG (colour type 0), filter 0 on every row.
Uint8List encodeGreyPng(int width, int height, Uint8List pixels) {
  final raw = BytesBuilder(copy: false);
  for (var y = 0; y < height; y++) {
    raw.addByte(0);
    raw.add(Uint8List.sublistView(pixels, y * width, (y + 1) * width));
  }
  final out = BytesBuilder(copy: false)..add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  final ihdr = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 0) // greyscale
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);
  _chunk(out, 'IHDR', ihdr.buffer.asUint8List());
  _chunk(out, 'IDAT', Uint8List.fromList(ZLibCodec(level: 6).encode(raw.takeBytes())));
  _chunk(out, 'IEND', Uint8List(0));
  return out.takeBytes();
}

void _chunk(BytesBuilder out, String type, Uint8List data) {
  final head = ByteData(8)..setUint32(0, data.length);
  final t = type.codeUnits;
  for (var i = 0; i < 4; i++) {
    head.setUint8(4 + i, t[i]);
  }
  out.add(head.buffer.asUint8List());
  out.add(data);
  final crcIn = Uint8List(4 + data.length)
    ..setRange(0, 4, t)
    ..setRange(4, 4 + data.length, data);
  out.add((ByteData(4)..setUint32(0, _crc32(crcIn))).buffer.asUint8List());
}

final List<int> _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int _crc32(Uint8List bytes) {
  var c = 0xFFFFFFFF;
  for (final b in bytes) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}
