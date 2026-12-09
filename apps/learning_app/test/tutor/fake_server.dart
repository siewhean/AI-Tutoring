import 'dart:collection';

import 'package:learning_app/tutor/tutor_client.dart';

/// One scripted answer: a response, or a transport exception to throw.
typedef Scripted = Object; // TransportResponse | TransportTimeout | TransportFailure

class Call {
  Call(this.path, this.body, this.bearer, this.clientEpoch);
  final String path;
  final Map<String, Object?> body;
  final String? bearer;
  final int? clientEpoch;

  Map<String, Object?> get request => (body['request']! as Map).cast<String, Object?>();
}

/// A fake tutor server: records every call and answers from a script per
/// route suffix, falling back to [fallback].
class FakeServer implements TutorTransport {
  FakeServer({this.fallback = const TransportResponse(200, {})});

  final TransportResponse fallback;
  final Map<String, Queue<Scripted>> _script = {};
  final List<Call> calls = [];

  /// Set after the client is built, to record its epoch at each call.
  RemoteTutorClient? client;

  /// Runs during a call, before it answers (to cancel mid flight).
  void Function(Call)? onCall;

  void script(String suffix, List<Scripted> answers) =>
      _script.putIfAbsent(suffix, Queue.new).addAll(answers);

  List<Call> to(String suffix) => calls.where((c) => c.path.endsWith(suffix)).toList();

  @override
  Future<TransportResponse> post(String path, Map<String, Object?> body,
      {String? bearer, required Duration timeout}) async {
    final call = Call(path, body, bearer, client?.cancelEpoch);
    calls.add(call);
    onCall?.call(call);
    final key = _script.keys.where(path.endsWith).firstOrNull;
    final next = key == null || _script[key]!.isEmpty ? fallback : _script[key]!.removeFirst();
    if (next is TransportResponse) return next;
    throw next;
  }
}

TransportResponse err(int status, String code, [Map<String, Object?> extra = const {}]) =>
    TransportResponse(status, {'error': code, 'detail': 'raw server text 2x = 8', ...extra});
