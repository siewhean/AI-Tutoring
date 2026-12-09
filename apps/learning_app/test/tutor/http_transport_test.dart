import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/tutor/tutor_client.dart';

void main() {
  late HttpServer server;
  late HttpTutorTransport transport;
  final seen = <(String, String?, Object?)>[];
  var hang = false;

  setUp(() async {
    seen.clear();
    hang = false;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      seen.add((req.uri.path, req.headers.value(HttpHeaders.authorizationHeader), jsonDecode(body)));
      if (hang) return; // never answer
      req.response.statusCode = req.uri.path.endsWith('/missing') ? 410 : 200;
      req.response.headers.contentType = ContentType.json;
      req.response.write(req.uri.path.endsWith('/text') ? 'not json' : jsonEncode({'ok': true, 'error': 'expired'}));
      await req.response.close();
    });
    transport = HttpTutorTransport(Uri.parse('http://127.0.0.1:${server.port}/'));
  });

  tearDown(() async {
    transport.close();
    await server.close(force: true);
  });

  test('posts JSON with the bearer token and reads the JSON answer', () async {
    final r = await transport.post('/v1/sessions', {'page_id': 'p'}, bearer: 'tok', timeout: const Duration(seconds: 5));
    expect(r.status, 200);
    expect(r.body?['ok'], true);
    expect(seen.single.$1, '/v1/sessions');
    expect(seen.single.$2, 'Bearer tok');
    expect(seen.single.$3, {'page_id': 'p'});
  });

  test('an error status is an answer, not an exception', () async {
    final r = await transport.post('/missing', {}, timeout: const Duration(seconds: 5));
    expect(r.status, 410);
    expect(r.body?['error'], 'expired');
    expect(seen.single.$2, isNull);
  });

  test('a body that is not JSON reads as null', () async {
    final r = await transport.post('/text', {}, timeout: const Duration(seconds: 5));
    expect(r.body, isNull);
  });

  test('a server that never answers is a timeout', () async {
    hang = true;
    await expectLater(transport.post('/turn', {}, timeout: const Duration(milliseconds: 200)),
        throwsA(isA<TransportTimeout>()));
  });

  test('a refused connection is a failure', () async {
    final port = server.port;
    await server.close(force: true);
    final dead = HttpTutorTransport(Uri.parse('http://127.0.0.1:$port/'));
    await expectLater(dead.post('/x', {}, timeout: const Duration(seconds: 5)), throwsA(isA<TransportFailure>()));
    dead.close();
  });
}
