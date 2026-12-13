import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/page_painters.dart';
import 'package:learning_app/notebook/photo_picker.dart';
import 'package:learning_app/notebook/photos.dart';
import 'package:learning_app/notebook/text_layer.dart';

import 'settle.dart';

/// A plain [w] by [h] picture, as PNG bytes.
Future<Uint8List> picture(int w, int h) async {
  final rec = ui.PictureRecorder();
  Canvas(rec).drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..color = const Color(0xFF3366CC));
  final img = await rec.endRecording().toImage(w, h);
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  return data!.buffer.asUint8List();
}

class _FakePicker implements PhotoPicker {
  _FakePicker(this.bytes);
  final Uint8List bytes;
  final List<bool> asked = [];
  @override
  Future<Uint8List?> pick({required bool camera}) async {
    asked.add(camera);
    return bytes;
  }
}

void main() {
  const page = Rect.fromLTWH(0, 0, 768, 1024);

  group('geometry', () {
    test('a new photo is as large as fits, at most 480 wide, in the middle of what is in view', () {
      final f = PhotoGeometry.place(2000, 1000, page);
      expect(f.width, closeTo(480, 0.01));
      expect(f.height, closeTo(240, 0.01));
      expect(f.center, page.center);
      final inView = PhotoGeometry.place(1000, 2000, const Rect.fromLTWH(0, 600, 768, 300));
      expect(inView.height, closeTo(252, 0.01), reason: 'fits the 300-tall view, less a margin');
      expect(inView.center.dy, closeTo(750, 0.01));
    });

    test('a corner drag keeps the proportions and the opposite corner', () {
      const f = Rect.fromLTWH(100, 100, 200, 100);
      final r = PhotoGeometry.resize(f, PhotoHandle.bottomRight, const Offset(500, 160), page);
      expect(r.topLeft, f.topLeft);
      expect(r.width / r.height, closeTo(2, 1e-9));
      expect(r.width, closeTo(400, 0.01));
      final l = PhotoGeometry.resize(f, PhotoHandle.topLeft, const Offset(250, 150), page);
      expect(l.bottomRight, f.bottomRight);
      expect(l.width / l.height, closeTo(2, 1e-9));
    });

    test('a resize stops at the page edge and never gets tiny', () {
      const f = Rect.fromLTWH(600, 100, 100, 100);
      final big = PhotoGeometry.resize(f, PhotoHandle.bottomRight, const Offset(2000, 2000), page);
      expect(big.right, lessThanOrEqualTo(768));
      final small = PhotoGeometry.resize(f, PhotoHandle.bottomRight, const Offset(601, 101), page);
      expect(small.width, greaterThanOrEqualTo(PhotoGeometry.minSide));
    });

    test('a crop moves one edge; the picture underneath stays where it is', () {
      const ph = PagePhoto(id: 'a', frame: Rect.fromLTWH(100, 100, 400, 200));
      final c = PhotoGeometry.crop(ph, PhotoHandle.left, const Offset(200, 150), page);
      expect(c.frame, const Rect.fromLTRB(200, 100, 500, 300));
      expect(c.crop.left, closeTo(0.25, 1e-9));
      expect(c.uncropped.left, closeTo(100, 1e-9));
      expect(c.uncropped.width, closeTo(400, 1e-9));
      // Dragging back past the picture's own edge stops at it.
      final back = PhotoGeometry.crop(c, PhotoHandle.left, const Offset(0, 150), page);
      expect(back.frame.left, closeTo(100, 1e-9));
      expect(back.crop.left, closeTo(0, 1e-9));
    });

    test('handles: corners resize, edges crop, inside moves', () {
      const f = Rect.fromLTWH(100, 100, 200, 100);
      expect(PhotoGeometry.handleAt(f, const Offset(298, 198), 10), PhotoHandle.bottomRight);
      expect(PhotoGeometry.handleAt(f, const Offset(200, 150), 10), PhotoHandle.inside);
      expect(PhotoGeometry.handleAt(f, const Offset(400, 150), 10), PhotoHandle.none);
      expect(PhotoGeometry.handleAt(f, const Offset(160, 101), 10, cropping: true), PhotoHandle.top);
      expect(PhotoGeometry.handleAt(f, const Offset(298, 130), 10, cropping: true), PhotoHandle.right);
    });
  });

  group('on a page', () {
    late Directory tmp;
    late NotebookController c;
    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('photos');
      c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    });
    tearDown(() async {
      await c.close();
      tmp.deleteSync(recursive: true);
    });

    test('a photo is saved beside the page, comes back on reopen, and Undo takes it back', () async {
      final ph = await c.insertPhoto(await picture(400, 200));
      expect(c.tool, Tool.lasso);
      expect(c.selectedPhoto, ph.id);
      expect(File('${tmp.path}/p1.${ph.fileSuffix}').existsSync(), isTrue);
      await c.putPhoto(ph.copyWith(frame: ph.frame.shift(const Offset(10, 0))));
      await c.close();
      c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
      expect(c.photos.photos.single.frame.left, closeTo(ph.frame.left + 10, 1e-9));
      expect(c.photos.image(ph.id)?.width, 400);

      await c.putText(const TextBox(id: 't', at: Offset(10, 10), text: 'x'));
      await c.putPhoto(c.photos.photos.single.copyWith(frame: ph.frame));
      expect(c.undoNote, 'Undo Photo');
      await c.undo();
      expect(c.photos.photos.single.frame.left, closeTo(ph.frame.left + 10, 1e-9));
      expect(c.undoNote, 'Undo Typing');
      expect(c.redoNote, 'Redo Photo');
      await c.redo();
      expect(c.photos.photos.single.frame, ph.frame);
      await c.removePhoto(ph.id);
      expect(c.photos.photos, isEmpty);
      await c.undo();
      expect(c.photos.photos, hasLength(1), reason: 'the picture file was kept for Undo');
    });

    testWidgets('Insert Photo places it; the lasso drags it, a corner resizes it, Delete removes it', (tester) async {
      final bytes = (await tester.runAsync(() => picture(300, 300)))!;
      final picker = _FakePicker(bytes);
      await tester.binding.setSurfaceSize(const Size(1024, 1366));
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1', photoPicker: picker)));
      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Insert Photo'));
      await tester.pump();
      for (var i = 0; i < 100 && c.selectedPhoto == null; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 10));
      }
      await tester.pumpAndSettle();
      expect(picker.asked, [false]);
      final ph = c.photos.photos.single;
      expect(ph.frame.width, closeTo(480, 0.01));
      expect(c.tool, Tool.lasso);
      expect(c.selectedPhoto, ph.id);
      expect(find.text('Crop'), findsOneWidget);

      final area = tester.getRect(find.byType(ClipRect).last);
      final t = PageTransform.fit(area.size);
      Offset at(Offset p) => area.topLeft + t.toScreen(p.dx, p.dy);

      var g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 70);
      await g.down(at(ph.frame.center));
      await g.moveTo(at(ph.frame.center + const Offset(-20, 0)));
      await g.moveTo(at(ph.frame.center + const Offset(-40, -30)));
      await tester.pump();
      await liftAndSettle(
          tester, g.up, () => c.photos.photos.single.frame != ph.frame && find.text('Crop').evaluate().isNotEmpty,
          c: c);
      final moved = c.photos.photos.single.frame;
      expect(c.selectedPhoto, ph.id, reason: 'still picked after the move');
      expect(find.text('Crop'), findsOneWidget);
      expect(moved.size, ph.frame.size);
      expect(moved.top, closeTo(ph.frame.top - 30, 0.5));

      g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 71);
      await g.down(at(moved.bottomRight));
      await g.moveTo(at(moved.bottomRight - const Offset(50, 50)));
      await g.moveTo(at(moved.bottomRight - const Offset(100, 100)));
      await tester.pump();
      await liftAndSettle(
          tester, g.up, () => c.photos.photos.single.frame != moved && find.text('Crop').evaluate().isNotEmpty,
          c: c);
      final small = c.photos.photos.single.frame;
      expect(c.selectedPhoto, ph.id, reason: 'still picked after the resize');
      expect(small.topLeft, moved.topLeft);
      expect(small.width, closeTo(380, 1));
      expect(small.height, closeTo(380, 1));

      expect(find.text('Crop'), findsOneWidget);
      // Crop: the edges take over from the corners; the left edge moves in, the picture stays.
      await tester.tap(find.text('Crop'));
      await tester.pump();
      expect(c.croppingPhoto, isTrue);
      g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 72);
      await g.down(at(small.centerLeft));
      await g.moveTo(at(small.centerLeft + const Offset(40, 0)));
      await g.moveTo(at(small.centerLeft + const Offset(80, 0)));
      await tester.pump();
      await liftAndSettle(
          tester, g.up, () => c.photos.photos.single.frame != small && find.text('Done').evaluate().isNotEmpty,
          c: c);
      final cropped = c.photos.photos.single;
      expect(cropped.frame.left, closeTo(small.left + 80, 1));
      expect(cropped.frame.right, small.right);
      expect(cropped.uncropped.left, closeTo(small.left, 0.01));
      await tester.tap(find.text('Done'));
      await tester.pump();
      expect(c.croppingPhoto, isFalse);

      await tester.tap(find.bySemanticsLabel('Delete Photo'));
      for (var i = 0; i < 100 && c.photos.photos.isNotEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 10));
      }
      await tester.pump();
      expect(c.photos.photos, isEmpty);
      expect(find.text('Crop'), findsNothing);
    });
  });
}
