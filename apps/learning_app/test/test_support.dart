import 'dart:convert';
import 'dart:io';

/// The repo root, found by walking up from the package directory `flutter test` runs in.
final Directory repoRoot = () {
  var d = Directory.current.absolute;
  while (!File('${d.path}/contracts/validate.py').existsSync()) {
    final up = d.parent;
    if (up.path == d.path) throw StateError('repo root not found from ${Directory.current.path}');
    d = up;
  }
  return d;
}();

List<Map<String, dynamic>> loadFixtures(String kind) {
  final files = Directory('${repoRoot.path}/contracts/fixtures/$kind')
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.json'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  return [for (final f in files) (jsonDecode(f.readAsStringSync()) as Map).cast<String, dynamic>()];
}

/// Singapore wall time (UTC+8, no daylight saving) whatever the machine's zone is.
DateTime singaporeLocal(DateTime instant) => instant.toUtc().add(const Duration(hours: 8));

/// A simulated US-style zone: UTC-5 until [springForward] (an instant), UTC-4 after it.
DateTime Function(DateTime) dstZone(DateTime springForward) =>
    (instant) => instant.toUtc().add(Duration(hours: instant.isBefore(springForward) ? -5 : -4));
