import 'dart:convert';
import 'dart:io';

import 'package:education_protocol/education_protocol.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  test('the embedded schemas are exactly contracts/schemas', () {
    final files = Directory('${repoRoot.path}/contracts/schemas')
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.schema.json'))
        .toList();
    expect(protocolSchemaSources.keys.toSet(), files.map((f) => f.uri.pathSegments.last).toSet());
    for (final f in files) {
      final name = f.uri.pathSegments.last;
      expect(jsonDecode(protocolSchemaSources[name]!), jsonDecode(f.readAsStringSync()), reason: name);
    }
  });

  test('every schema uses only keywords the Dart checker implements', () {
    for (final name in protocolSchemaSources.keys) {
      expect(() => schemaNamed(name), returnsNormally, reason: name);
    }
  });

  test('an unknown keyword is refused, not ignored', () {
    expect(() => JsonSchema({'type': 'object', 'dependentRequired': {}}), throwsArgumentError);
    expect(() => JsonSchema({'format': 'email'}), throwsArgumentError);
  });

  group('keyword semantics match Python jsonschema', () {
    test('integer accepts 3.0, booleans are not numbers', () {
      final s = JsonSchema({'type': 'integer'});
      expect(s.isValid(3), isTrue);
      expect(s.isValid(3.0), isTrue);
      expect(s.isValid(3.5), isFalse);
      expect(s.isValid(true), isFalse);
    });
    test('const and enum keep true and 1 apart', () {
      expect(JsonSchema({'const': 0}).isValid(false), isFalse);
      expect(JsonSchema({'const': true}).isValid(1), isFalse);
      expect(
          JsonSchema({
            'enum': [1]
          }).isValid(1.0),
          isTrue);
    });
    test('maxLength counts code points', () {
      expect(JsonSchema({'maxLength': 1}).isValid('😀'), isTrue);
    });
    test('pattern searches, as re.search does', () {
      expect(JsonSchema({'pattern': 'b'}).isValid('abc'), isTrue);
    });
    test(r'pattern $ does not accept a trailing newline (stricter than Python re)', () {
      expect(JsonSchema({'pattern': r'^[a-z]$'}).isValid('y\n'), isFalse);
    });
    test('uniqueItems compares JSON values', () {
      expect(JsonSchema({'uniqueItems': true}).isValid([1, 1.0]), isFalse);
      expect(JsonSchema({'uniqueItems': true}).isValid([1, true]), isTrue);
    });
    test('oneOf needs exactly one match', () {
      final s = JsonSchema({
        'oneOf': [
          {'type': 'integer'},
          {'type': 'number'}
        ]
      });
      expect(s.isValid(2), isFalse);
      expect(s.isValid(2.5), isTrue);
    });
  });

  test('date-time is RFC 3339', () {
    expect(isRfc3339DateTime('2026-12-07T12:53:12Z'), isTrue);
    expect(isRfc3339DateTime('2026-12-07T12:53:12.5+08:00'), isTrue);
    expect(isRfc3339DateTime('2026-02-30T00:00:00Z'), isFalse);
    expect(isRfc3339DateTime('2026-12-07 12:53'), isFalse);
  });
}
