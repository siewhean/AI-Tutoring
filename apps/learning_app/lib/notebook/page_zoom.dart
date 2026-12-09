import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import 'package:flutter/rendering.dart' show Matrix4;

import 'page_painters.dart';

/// The student's zoom and scroll over the page, as a uniform scale then a translation of the
/// fitted page. Zoom 1 is the page fitted to the view, as before zoom existed.
///
/// Painters keep drawing in the fitted space; the canvas wraps them in [matrix]. Input goes
/// the other way through [compose], so every page-unit conversion (pen, eraser, selection,
/// native Pencil samples) sees the same mapping the painters do.
class PageZoom {
  const PageZoom(this.zoom, this.pan);

  static const PageZoom fit = PageZoom(1, Offset.zero);
  static const double minZoom = 0.5;
  static const double maxZoom = 4.0;

  /// Pinches ending within this of 100% land exactly on 100%.
  static const double snap = 0.06;

  /// How much of the page must stay on screen when zoomed in (points).
  static const double edge = 48;

  final double zoom;
  final Offset pan;

  Offset toScreen(Offset fitted) => fitted * zoom + pan;
  Offset toFitted(Offset screen) => (screen - pan) / zoom;

  Matrix4 get matrix => Matrix4.identity()
    ..translateByDouble(pan.dx, pan.dy, 0, 1)
    ..scaleByDouble(zoom, zoom, 1, 1);

  /// The page transform as input sees it: the fitted transform, then this viewport.
  PageTransform compose(PageTransform fitted) => PageTransform(fitted.scale * zoom, fitted.offset * zoom + pan);

  /// The viewport during a pinch that started at [start] with fingers centred on [focalStart]
  /// and is now centred on [focalNow], spread by [scale]. The page point under the fingers
  /// stays under the fingers.
  static PageZoom pinch(PageZoom start, Offset focalStart, Offset focalNow, double scale) {
    final z = (start.zoom * scale).clamp(minZoom, maxZoom).toDouble();
    final anchor = start.toFitted(focalStart);
    return PageZoom(z, focalNow - anchor * z);
  }

  /// This viewport with [delta] added to the pan (a one or two finger drag).
  PageZoom panBy(Offset delta) => PageZoom(zoom, pan + delta);

  /// Kept usable: a page narrower than the view is centred on that axis; a wider page can
  /// never be scrolled more than [edge] past its border.
  PageZoom clamped(Size view, Rect fittedPage) {
    double axis(double pan, double start, double length, double viewLength) {
      final scaled = length * zoom;
      if (scaled <= viewLength) return (viewLength - scaled) / 2 - start * zoom;
      final lo = viewLength - edge - (start + length) * zoom; // right or bottom edge in view
      final hi = edge - start * zoom; // left or top edge in view
      return pan.clamp(math.min(lo, hi), math.max(lo, hi)).toDouble();
    }

    return PageZoom(
      zoom,
      Offset(
        axis(pan.dx, fittedPage.left, fittedPage.width, view.width),
        axis(pan.dy, fittedPage.top, fittedPage.height, view.height),
      ),
    );
  }

  /// Snaps a zoom close to 100% back to exactly the fitted page.
  PageZoom snapped(Size view, Rect fittedPage) {
    if ((zoom - 1).abs() > snap) return this;
    // Keep the point at the view centre where it is while the zoom becomes 1.
    final c = Offset(view.width / 2, view.height / 2);
    return pinch(this, c, c, 1 / zoom).clamped(view, fittedPage);
  }

  @override
  bool operator ==(Object other) => other is PageZoom && other.zoom == zoom && other.pan == pan;

  @override
  int get hashCode => Object.hash(zoom, pan);
}
