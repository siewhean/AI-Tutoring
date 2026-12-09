import 'package:flutter_test/flutter_test.dart';

/// Lifts [up] for real (file writes need real async), then waits until [done] holds and the
/// write has finished, so tearDown never closes a file mid-write on a slow CI runner.
Future<void> liftAndSettle(WidgetTester tester, Future<void> Function() up, bool Function() done) async {
  await tester.runAsync(() async {
    await up();
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!done() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  });
  await tester.pump();
}
