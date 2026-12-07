import 'dart:convert';
import 'dart:io';

/// The repo root, found from the package directory `dart test` runs in.
final Directory repoRoot = () {
  var d = Directory.current.absolute;
  while (!File('${d.path}/contracts/validate.py').existsSync()) {
    final up = d.parent;
    if (up.path == d.path) throw StateError('repo root not found from ${Directory.current.path}');
    d = up;
  }
  return d;
}();

Directory fixtureDir(String kind) => Directory('${repoRoot.path}/contracts/fixtures/$kind');

List<Map<String, Object?>> loadFixtures(String kind) {
  final files = fixtureDir(kind).listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  return [for (final f in files) (jsonDecode(f.readAsStringSync()) as Map).cast<String, Object?>()];
}
