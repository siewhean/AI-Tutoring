import 'package:education_protocol/education_protocol.dart';
import 'package:test/test.dart';

import 'support.dart';

/// Same runner as tests/contracts/test_fixtures.py, so both languages give
/// every shared fixture the same result code.
void run(String kind, Map<String, Object?> fx) {
  final doc = (fx['doc'] as Map).cast<String, Object?>();
  final ctx = (fx['context'] as Map?)?.cast<String, Object?>();
  switch (kind) {
    case 'envelope':
      validateEnvelope(doc, ctx!);
    case 'stroke':
      validateStroke(doc);
    case 'verdict':
      checkSchema('turn-response-2.1.schema.json', doc);
    default:
      validateEvidence(doc, (ctx!['earlier_event_ids'] as List).cast<String>().toSet());
  }
}

void main() {
  for (final kind in ['envelope', 'stroke', 'evidence', 'verdict']) {
    group(kind, () {
      final cases = loadFixtures(kind);
      test('has fixtures', () => expect(cases, isNotEmpty));
      for (final fx in cases) {
        test('${fx['name']} gives ${fx['expect']}', () {
          if (fx['expect'] == 'ok') {
            run(kind, fx);
          } else {
            expect(() => run(kind, fx), throwsA(isA<ContractError>().having((e) => e.code, 'code', fx['expect'])));
          }
        });
      }
    });
  }
}
