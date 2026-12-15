import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:universal_ink/universal_ink.dart';

import '../design/tokens.dart';
import 'notebook_controller.dart';
import 'page_painters.dart';

/// Zoom writing: a box on the page, shown magnified in a pane at the bottom of the screen.
/// Writing in the pane lands in the box at page size, so small, neat work is easy; when the
/// writing nears the box's right side, the box moves along, and at the page's edge it drops to
/// the next line.
abstract final class ZoomStrip {
  /// How much bigger the pane shows the page.
  static const double magnification = 2.5;

  /// The left margin a new line starts at (page units).
  static const double margin = 32;

  /// Once ink passes this share of the box's width, the box moves along.
  static const double advanceAt = 0.7;

  /// Keeps the box on the page.
  static Offset clampAt(Offset at, Size size) => Offset(
        at.dx.clamp(0.0, math.max(0.0, Tokens.pageWidth - size.width)).toDouble(),
        at.dy.clamp(0.0, math.max(0.0, Tokens.pageHeight - size.height)).toDouble(),
      );

  /// How far a new line drops: about three quarters of the box, in whole ruled lines.
  static double lineStep(Size size) =>
      math.max(Tokens.ruleSpacing, (size.height * 0.75 / Tokens.ruleSpacing).round() * Tokens.ruleSpacing);

  /// Where the box goes after a stroke whose bounds are [ink]: along, so the end of the
  /// writing sits at the left third, or to the next line when it is already at the edge.
  static Offset afterStroke(Offset at, Size size, Rect ink) {
    if (ink.right <= at.dx + size.width * advanceAt) return at;
    final along = clampAt(Offset(ink.right - size.width * (1 - advanceAt), at.dy), size);
    if (along.dx > at.dx + 1) return along;
    return newLine(at, size);
  }

  static Offset newLine(Offset at, Size size) => clampAt(Offset(margin, at.dy + lineStep(size)), size);

  /// The arrows move the box half its width.
  static Offset step(Offset at, Size size, int direction) =>
      clampAt(Offset(at.dx + direction * size.width / 2, at.dy), size);
}

/// The pane at the bottom of the notebook: the box, magnified, with arrows, New Line and Done.
class ZoomStripPane extends StatefulWidget {
  const ZoomStripPane({super.key, required this.controller});

  final NotebookController controller;

  static const double height = 236;

  @override
  State<ZoomStripPane> createState() => _ZoomStripPaneState();
}

class _ZoomStripPaneState extends State<ZoomStripPane> {
  final LiveStroke _live = LiveStroke();
  int? _pointer;
  Duration? _start;
  String _kind = 'stylus';
  bool _highlight = false;

  NotebookController get c => widget.controller;

  @override
  void dispose() {
    _live.dispose();
    super.dispose();
  }

  bool _accepts(PointerEvent e) =>
      e.kind == PointerDeviceKind.stylus ||
      e.kind == PointerDeviceKind.invertedStylus ||
      e.kind == PointerDeviceKind.mouse ||
      (c.fingerDraws && e.kind == PointerDeviceKind.touch);

  bool get _canWrite => c.tool == Tool.pen || c.tool == Tool.highlighter;

  InkPoint _point(PointerEvent e) {
    final p = c.stripAt + e.localPosition / ZoomStrip.magnification;
    final hasPressure = e.pressureMax > e.pressureMin;
    final double? pressure = hasPressure
        ? ((e.pressure - e.pressureMin) / (e.pressureMax - e.pressureMin)).clamp(0.0, 1.0).toDouble()
        : null;
    final double? tilt = e.kind == PointerDeviceKind.stylus ? e.tilt.clamp(0.0, 1.571).toDouble() : null;
    return InkPoint(p.dx, p.dy, (e.timeStamp - _start!).inMilliseconds, pressure: pressure, tiltRad: tilt);
  }

  void _down(PointerDownEvent e) {
    if (_pointer != null || !_accepts(e) || !_canWrite) return;
    if (e.kind == PointerDeviceKind.touch && e.radiusMajor > 35) return; // a resting palm
    c.closeOptions();
    _pointer = e.pointer;
    _start = e.timeStamp;
    _highlight = c.tool == Tool.highlighter;
    _kind = switch (e.kind) {
      PointerDeviceKind.stylus || PointerDeviceKind.invertedStylus => 'stylus',
      PointerDeviceKind.touch => 'finger',
      _ => 'mouse',
    };
    _live.add(_point(e));
  }

  void _move(PointerMoveEvent e) {
    if (e.pointer != _pointer) return;
    _live.add(_point(e));
  }

  Future<void> _up(PointerUpEvent e) async {
    if (e.pointer != _pointer) return;
    _pointer = null;
    final points = _live.take();
    if (points.isEmpty) return;
    var ink = Rect.fromLTRB(points.first.x, points.first.y, points.first.x, points.first.y);
    for (final p in points) {
      ink = ink.expandToInclude(Rect.fromLTWH(p.x, p.y, 0, 0));
    }
    final at = c.stripAt;
    await c.commitStroke(points, tool: _kind, highlight: _highlight);
    // Moves along only if the box was not moved meanwhile.
    if (c.stripAt == at) c.moveStripTo(ZoomStrip.afterStroke(at, c.stripSize, ink));
  }

  void _cancel(PointerCancelEvent e) {
    if (e.pointer != _pointer) return;
    _pointer = null;
    _live.take();
  }

  @override
  Widget build(BuildContext context) {
    final label = CupertinoColors.label.resolveFrom(context);
    final secondary = CupertinoColors.secondaryLabel.resolveFrom(context);
    Widget button(String name, IconData icon, VoidCallback onTap) => Semantics(
          button: true,
          label: name,
          child: CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
            onPressed: onTap,
            child: ExcludeSemantics(child: Icon(icon, color: label, size: 22)),
          ),
        );
    return Container(
      height: ZoomStripPane.height,
      decoration: BoxDecoration(
        color: CupertinoColors.secondarySystemBackground.resolveFrom(context),
        border: Border(top: BorderSide(color: CupertinoColors.separator.resolveFrom(context))),
      ),
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      child: Column(children: [
        SizedBox(
          height: Tokens.minTarget,
          child: Row(children: [
            button('Move box left', CupertinoIcons.chevron_left, () => c.stepStrip(-1)),
            button('Move box right', CupertinoIcons.chevron_right, () => c.stepStrip(1)),
            button('New line', CupertinoIcons.arrow_turn_down_left, c.stripNewLine),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _canWrite ? 'Write here. The box moves along as you go.' : 'Pick the pen or highlighter to write here.',
                style: TextStyle(fontSize: 13, color: secondary),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
              onPressed: () => c.setStripOpen(false),
              child: const Text('Done', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
          ]),
        ),
        Expanded(
          child: LayoutBuilder(builder: (context, box) {
            final size = Size(box.maxWidth / ZoomStrip.magnification, box.maxHeight / ZoomStrip.magnification);
            if (size != c.stripSize) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) c.setStripSize(size);
              });
            }
            final at = c.stripAt;
            const m = ZoomStrip.magnification;
            final edge = CupertinoColors.systemBlue.resolveFrom(context);
            return Semantics(
              container: true,
              label: 'Zoom writing pane',
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: _down,
                onPointerMove: _move,
                onPointerUp: _up,
                onPointerCancel: _cancel,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: DecoratedBox(
                    decoration: BoxDecoration(border: Border.all(color: edge, width: 2)),
                    child: Stack(fit: StackFit.expand, children: [
                      RepaintBoundary(
                        child: CustomPaint(
                          painter: _Shifted(
                            CommittedInkPainter(
                              page: c.page,
                              revision: c.revision,
                              paper: Tokens.paper(context),
                              rule: Tokens.rule(context),
                              paperStyle: c.paper,
                              eraseVersion: 0,
                              lines: null,
                              region: null,
                              showTutorInk: c.showTutorInk,
                              backgroundImage: c.backgroundImage,
                              backgroundVersion: c.backgroundVersion,
                              photos: c.photos.photos,
                              photoImage: c.photos.image,
                              photoVersion: Object.hash(c.photos.version, c.photos.loaded),
                            ),
                            at,
                            m,
                          ),
                        ),
                      ),
                      // Where the box moves along.
                      IgnorePointer(
                        child: CustomPaint(painter: _AdvanceMark(edge.withAlpha(90))),
                      ),
                      RepaintBoundary(
                        child: CustomPaint(
                          painter: _Shifted(
                            c.tool == Tool.highlighter
                                ? LiveStrokePainter(_live, strokeColor(c.highlightHex),
                                    width: c.highlightWidth, highlight: true)
                                : LiveStrokePainter(_live, strokeColor(c.penHex), width: c.penWidth),
                            at,
                            m,
                            repaint: _live,
                          ),
                        ),
                      ),
                    ]),
                  ),
                ),
              ),
            );
          }),
        ),
      ]),
    );
  }
}

/// Paints [inner] (which draws a whole page fitted to its size) as the page at [scale],
/// shifted so page point [origin] is the top-left corner.
class _Shifted extends CustomPainter {
  _Shifted(this.inner, this.origin, this.scale, {super.repaint});
  final CustomPainter inner;
  final Offset origin;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(-origin.dx * scale, -origin.dy * scale);
    inner.paint(canvas, Size(Tokens.pageWidth * scale, Tokens.pageHeight * scale));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Shifted old) =>
      old.origin != origin ||
      old.scale != scale ||
      old.inner.runtimeType != inner.runtimeType ||
      inner.shouldRepaint(old.inner);
}

class _AdvanceMark extends CustomPainter {
  _AdvanceMark(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final x = size.width * ZoomStrip.advanceAt;
    final p = Paint()
      ..color = color
      ..strokeWidth = 1.5;
    for (var y = 6.0; y < size.height; y += 12) {
      canvas.drawLine(Offset(x, y), Offset(x, math.min(y + 6, size.height)), p);
    }
  }

  @override
  bool shouldRepaint(_AdvanceMark old) => old.color != color;
}

/// The box's outline on the page, in page units.
class ZoomBoxPainter extends CustomPainter {
  ZoomBoxPainter(this.box, this.color);
  final Rect box;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final t = PageTransform.fit(size);
    final r = Rect.fromPoints(t.toScreen(box.left, box.top), t.toScreen(box.right, box.bottom));
    canvas.drawRRect(
      RRect.fromRectAndRadius(r, const Radius.circular(4)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = color,
    );
    canvas.drawRect(r, Paint()..color = color.withAlpha(18));
  }

  @override
  bool shouldRepaint(ZoomBoxPainter old) => old.box != box || old.color != color;
}
