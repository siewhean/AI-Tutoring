import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/notebook_controller.dart';

/// Lifts with [up] for real (file writes need real async), then alternates real waits and
/// frame pumps until [done] holds and [c] has finished writing. Some continuations run in the
/// test's fake zone and only move on a pump, so both are needed on a slow CI runner.
Future<void> liftAndSettle(
  WidgetTester tester,
  Future<void> Function() up,
  bool Function() done, {
  required NotebookController c,
}) async {
  await tester.runAsync(up);
  for (var i = 0; i < 300 && !(done() && c.isIdle); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 10));
  }
  await tester.pump();
}
