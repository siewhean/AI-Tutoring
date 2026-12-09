import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'settle.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/page_painters.dart';
import 'package:learning_app/notebook/page_zoom.dart';

void main() {
  const view = Size(800, 1000);
  final page = PageTransform.fit(view).pageRect();

  group('PageZoom', () {
    test('the page point under the fingers stays under them while pinching', () {
      const focal = Offset(300, 400);
      final z = PageZoom.pinch(PageZoom.fit, focal, focal, 2);
      expect(z.zoom, 2);
      expect(z.toScreen(PageZoom.fit.toFitted(focal)), focal);
    });

    test('zoom is held between 50% and 400%', () {
      expect(PageZoom.pinch(PageZoom.fit, Offset.zero, Offset.zero, 10).zoom, PageZoom.maxZoom);
      expect(PageZoom.pinch(PageZoom.fit, Offset.zero, Offset.zero, 0.1).zoom, PageZoom.minZoom);
    });

    test('a zoomed-out page is centred, a zoomed-in page cannot be scrolled away', () {
      final out = const PageZoom(0.5, Offset(-300, 900)).clamped(view, page);
      final r = Rect.fromPoints(out.toScreen(page.topLeft), out.toScreen(page.bottomRight));
      expect(r.center.dx, closeTo(view.width / 2, 1e-6));
      expect(r.center.dy, closeTo(view.height / 2, 1e-6));

      final lost = const PageZoom(3, Offset(5000, 5000)).clamped(view, page);
      final r2 = Rect.fromPoints(lost.toScreen(page.topLeft), lost.toScreen(page.bottomRight));
      expect(r2.left, lessThanOrEqualTo(PageZoom.edge + 1e-6));
      expect(r2.top, lessThanOrEqualTo(PageZoom.edge + 1e-6));
    });

    test('a pinch that ends near 100% snaps back to the fitted page', () {
      final near = PageZoom.pinch(PageZoom.fit, const Offset(400, 500), const Offset(400, 500), 1.04);
      expect(near.snapped(view, page), PageZoom.fit);
      final far = PageZoom.pinch(PageZoom.fit, const Offset(400, 500), const Offset(400, 500), 1.5);
      expect(far.snapped(view, page).zoom, 1.5);
    });

    test('compose agrees with the painters: fitted transform, then zoom', () {
      final fitted = PageTransform.fit(view);
      const z = PageZoom(2, Offset(-100, -50));
      final t = z.compose(fitted);
      const pagePt = Offset(100, 200);
      expect(t.toScreen(pagePt.dx, pagePt.dy), z.toScreen(fitted.toScreen(pagePt.dx, pagePt.dy)));
      expect(t.toPage(t.toScreen(pagePt.dx, pagePt.dy)), pagePt);
    });
  });

  group('on the notebook page', () {
    late Directory tmp;
    late NotebookController c;
    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('zoom');
      c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    });
    tearDown(() async {
      await c.close();
      tmp.deleteSync(recursive: true);
    });

    Future<Rect> open(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1024, 1366));
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
      return tester.getRect(find.byType(ClipRect).last);
    }

    Future<void> pinch(WidgetTester tester, Offset centre, double from, double to) async {
      final a = await tester.createGesture(kind: PointerDeviceKind.touch, pointer: 11);
      final b = await tester.createGesture(kind: PointerDeviceKind.touch, pointer: 12);
      await a.down(centre - Offset(from, 0));
      await b.down(centre + Offset(from, 0));
      await tester.pump();
      for (var i = 1; i <= 5; i++) {
        final d = from + (to - from) * i / 5;
        await a.moveTo(centre - Offset(d, 0));
        await b.moveTo(centre + Offset(d, 0));
        await tester.pump();
      }
      await a.up();
      await b.up();
      await tester.pump();
    }

    Future<void> drawAt(WidgetTester tester, Offset start) async {
      final g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 20);
      await g.down(start);
      await g.moveTo(start + const Offset(20, 0));
      final before = c.revision;
      await liftAndSettle(tester, g.up, () => c.revision > before, c: c);
    }

    testWidgets('after a two-finger zoom, ink lands on the page point under the Pencil', (tester) async {
      final area = await open(tester);
      final centre = area.center;
      await pinch(tester, centre, 50, 100); // 2x about the centre
      await drawAt(tester, centre);

      final fitted = PageTransform.fit(area.size);
      final expected = fitted.toPage(centre - area.topLeft);
      final p = c.page.strokes.values.single.points.first;
      expect(p.x, closeTo(expected.dx, 0.5));
      expect(p.y, closeTo(expected.dy, 0.5));

      // At 2x the same Pencil move covers half as much page.
      final last = c.page.strokes.values.single.points.last;
      expect(last.x - p.x, closeTo(20 / (fitted.scale * 2), 0.5));
    });

    testWidgets('one finger scrolls a zoomed page and never draws', (tester) async {
      final area = await open(tester);
      await pinch(tester, area.center, 50, 150); // 3x
      final f = await tester.createGesture(kind: PointerDeviceKind.touch, pointer: 30);
      await f.down(area.center);
      await f.moveTo(area.center + const Offset(0, -200));
      await f.up();
      await tester.pump();
      expect(c.page.strokes, isEmpty);

      await drawAt(tester, area.center);
      final fitted = PageTransform.fit(area.size);
      final noScroll = fitted.toPage(area.center - area.topLeft);
      expect(c.page.strokes.values.single.points.first.y, greaterThan(noScroll.dy + 200 / (fitted.scale * 3) - 1));
    });

    testWidgets('a palm, or a touch while the Pencil writes, does not move the page', (tester) async {
      final area = await open(tester);
      final pen = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 40);
      await pen.down(area.center);
      final palm = await tester.createGesture(kind: PointerDeviceKind.touch, pointer: 41);
      await palm.down(area.center + const Offset(100, 100));
      await palm.moveTo(area.center + const Offset(100, 300));
      await pen.moveTo(area.center + const Offset(30, 0));
      await liftAndSettle(tester, pen.up, () => c.page.strokes.isNotEmpty, c: c);
      await palm.up();
      await tester.pump();

      final wide = await tester.createGesture(kind: PointerDeviceKind.touch, pointer: 42);
      await wide.downWithCustomEvent(
        area.center,
        PointerDownEvent(pointer: 42, kind: PointerDeviceKind.touch, position: area.center, radiusMajor: 60),
      );
      await wide.moveTo(area.center + const Offset(0, 300));
      await wide.up();
      await tester.pump();

      await drawAt(tester, area.center);
      final firsts = [for (final s in c.page.strokes.values) s.points.first];
      expect(firsts, hasLength(2));
      expect(firsts[0].x, closeTo(firsts[1].x, 0.01), reason: 'the page did not move between the strokes');
      expect(firsts[0].y, closeTo(firsts[1].y, 0.01));
    });

    testWidgets('a quick one-finger flick keeps the page gliding after the finger lifts', (tester) async {
      final area = await open(tester);
      await pinch(tester, area.center, 50, 150); // 3x
      final f = await tester.createGesture(kind: PointerDeviceKind.touch, pointer: 50);
      var at = area.center;
      await f.down(at, timeStamp: Duration.zero);
      for (var i = 1; i <= 5; i++) {
        at += const Offset(0, -20);
        await f.moveTo(at, timeStamp: Duration(milliseconds: i * 10));
      }
      await f.up(timeStamp: const Duration(milliseconds: 60));
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await drawAt(tester, area.center);

      // The finger moved 100 points; with momentum the page moved much further.
      final fitted = PageTransform.fit(area.size);
      final zoomedOnly = PageZoom.pinch(PageZoom.fit, area.center - area.topLeft, area.center - area.topLeft, 3);
      final noFling = fitted.toPage(zoomedOnly.toFitted(area.center - area.topLeft + const Offset(0, 100)));
      expect(c.page.strokes.values.single.points.first.y, greaterThan(noFling.dy + 20));
    });

    testWidgets('the zoom level stays visible while zoomed, and tapping it fits the page', (tester) async {
      final area = await open(tester);
      expect(find.text('100%'), findsNothing);
      await pinch(tester, area.center, 50, 100);
      expect(find.text('200%'), findsOneWidget);
      await tester.tap(find.text('200%'));
      await tester.pump();
      expect(find.text('200%'), findsNothing);
    });
  });
}
