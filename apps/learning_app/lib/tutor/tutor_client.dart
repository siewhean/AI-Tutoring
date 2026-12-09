import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:education_protocol/education_protocol.dart';

import 'transport.dart';
import 'turn_outcome.dart';

export 'transport.dart';
export 'turn_outcome.dart';

/// The device's side of the tutor API (ARCHITECTURE 4.3).
abstract interface class TutorClient {
  /// The highest cancel epoch this device has used. It only rises.
  int get cancelEpoch;

  /// Exchanges a single use invite for a device token.
  Future<void> redeem(String inviteCode, String deviceKeyId);

  /// Starts a session on [pageId] and returns its ID. Throws
  /// [TutorException] with [TutorErrorCode.pack] when the server's pack differs.
  Future<String> startSession({required String pageId, required String packSha256});

  /// Runs one logical turn. Retries after a timeout reuse the idempotency key.
  Future<TurnOutcome> turn(Map<String, Object?> request, {Uint8List? cropPng, Set<String>? liveObjectIds});

  /// Raises the local epoch to [epoch] at once, then tells the server.
  Future<void> cancel(int epoch);
}

/// How hard a turn tries before reporting [TutorErrorCode.offline] or
/// [TutorErrorCode.busy].
class RetryPolicy {
  const RetryPolicy({
    this.attempts = 3,
    this.timeout = const Duration(seconds: 25),
    this.backoff = const [Duration(seconds: 1), Duration(seconds: 3)],
  });

  /// Attempts in all, the first one included.
  final int attempts;

  /// The time one attempt may take.
  final Duration timeout;

  /// The pause before attempt 2, 3, ...; the last entry repeats.
  final List<Duration> backoff;

  Duration pauseBefore(int attempt) =>
      backoff.isEmpty ? Duration.zero : backoff[min(attempt - 2, backoff.length - 1)];
}

/// [TutorClient] over a [TutorTransport].
///
/// Rules it keeps:
/// * one idempotency key per logical turn, reused on every retry of that turn;
/// * one turn at a time; a second call while one runs gets [TutorErrorCode.busy];
/// * [cancel] raises [cancelEpoch] before any network call, and a turn whose
///   epoch is below it is never sent and never returns its envelope;
/// * errors become [ErrorOutcome] or [TutorException] codes, never server text.
class RemoteTutorClient implements TutorClient {
  RemoteTutorClient(
    this._transport, {
    String? token,
    this.retry = const RetryPolicy(),
    Future<void> Function(Duration)? sleep,
    String Function()? newKey,
  })  : _token = token,
        _sleep = sleep ?? Future<void>.delayed,
        _newKey = newKey ?? uuidV4;

  static const int maxImageBytes = 2000000;

  final TutorTransport _transport;
  final RetryPolicy retry;
  final Future<void> Function(Duration) _sleep;
  final String Function() _newKey;

  String? _token;
  String? _sessionId;
  int _epoch = 0;
  bool _turnRunning = false;

  /// The device token, to keep in secure storage after [redeem].
  String? get token => _token;

  /// The live session, or null before [startSession] or after it expired.
  String? get sessionId => _sessionId;

  @override
  int get cancelEpoch => _epoch;

  @override
  Future<void> redeem(String inviteCode, String deviceKeyId) async {
    if (deviceKeyId.length < 8 || deviceKeyId.length > 128) {
      throw const TutorException(TutorErrorCode.badRequest);
    }
    final r = await _postOnce('/v1/access/redeem', {'invite_code': inviteCode, 'device_key_id': deviceKeyId},
        auth: false);
    final token = r.body?['token'];
    if (r.status != 200 || token is! String || token.isEmpty) throw _exception(r);
    _token = token;
  }

  @override
  Future<String> startSession({required String pageId, required String packSha256}) async {
    final r = await _postOnce('/v1/sessions', {'page_id': pageId, 'pack_sha256': packSha256});
    final id = r.body?['session_id'];
    if (r.status != 200 || id is! String || id.isEmpty) throw _exception(r);
    if (r.body?['pack_sha256'] != packSha256) {
      throw TutorException(TutorErrorCode.pack, serverPackSha256: _string(r.body?['pack_sha256']));
    }
    _sessionId = id;
    // A new session on the server starts at epoch 0 and accepts any higher one,
    // so the local epoch carries on rising and is never reset.
    return id;
  }

  @override
  Future<TurnOutcome> turn(Map<String, Object?> request, {Uint8List? cropPng, Set<String>? liveObjectIds}) async {
    final sid = _sessionId;
    if (sid == null) return const ErrorOutcome(TutorErrorCode.expired);
    if (_turnRunning) return const ErrorOutcome(TutorErrorCode.busy);

    final epoch = request['cancel_epoch'];
    if (epoch is! int) return const ErrorOutcome(TutorErrorCode.badRequest);
    if (epoch < _epoch) return const ErrorOutcome(TutorErrorCode.epoch);
    if (epoch > _epoch) return const ErrorOutcome(TutorErrorCode.badRequest); // only cancel() raises it
    if (cropPng != null && cropPng.length > maxImageBytes) return const ErrorOutcome(TutorErrorCode.badRequest);

    // The logical turn's key is fixed here, once, and every retry sends these exact bytes.
    final req = <String, Object?>{...request, 'session_id': sid};
    final given = request['idempotency_key'];
    req['idempotency_key'] = given is String ? given : _newKey();
    try {
      if (liveObjectIds != null) {
        validateTurnRequest(req, liveObjectIds);
      } else {
        checkSchema('turn-request-2.1.schema.json', req);
      }
    } on ContractError {
      return const ErrorOutcome(TutorErrorCode.badRequest);
    }
    final body = <String, Object?>{'request': req, if (cropPng != null) 'image_base64': base64Encode(cropPng)};

    _turnRunning = true;
    try {
      return await _runTurn(sid, epoch, body);
    } finally {
      _turnRunning = false;
    }
  }

  Future<TurnOutcome> _runTurn(String sid, int epoch, Map<String, Object?> body) async {
    var last = TutorErrorCode.offline;
    for (var attempt = 1; attempt <= retry.attempts; attempt++) {
      if (attempt > 1) await _sleep(retry.pauseBefore(attempt));
      if (_epoch > epoch) return const ErrorOutcome(TutorErrorCode.epoch); // cancelled while waiting
      final TransportResponse r;
      try {
        r = await _transport.post('/v1/sessions/$sid/turn', body, bearer: _token, timeout: retry.timeout);
      } on TransportTimeout {
        last = TutorErrorCode.offline;
        continue;
      } on TransportFailure {
        last = TutorErrorCode.offline;
        continue;
      }
      if (_epoch > epoch) return const ErrorOutcome(TutorErrorCode.epoch); // cancelled in flight: drop it
      if (r.status == 409 && r.body?['error'] == 'busy') {
        // Usually our own timed out attempt still running; the retry gets its cached answer.
        last = TutorErrorCode.busy;
        continue;
      }
      if (r.body == null && (r.status >= 500 || r.status == 408)) {
        last = TutorErrorCode.offline; // a proxy or gateway page, not the tutor
        continue;
      }
      return _outcome(r);
    }
    return ErrorOutcome(last);
  }

  TurnOutcome _outcome(TransportResponse r) {
    final body = r.body;
    if (r.status == 200 && body != null) {
      try {
        validateTurnResponse(body);
      } on ContractError {
        return const ErrorOutcome(TutorErrorCode.protocol);
      }
      return EnvelopeOutcome(
        (body['envelope']! as Map).cast<String, Object?>(),
        (body['verdict'] as Map?)?.cast<String, Object?>(),
      );
    }
    if (r.status == 422 && body?['error'] == 'clarify') {
      final lines = _clarifyLines(body!['lines']);
      return lines == null ? const ErrorOutcome(TutorErrorCode.protocol) : ClarifyOutcome(lines);
    }
    final code = _code(r);
    if (code == TutorErrorCode.expired) _sessionId = null;
    return ErrorOutcome(
      code,
      acceptedInputs: code == TutorErrorCode.wrongInput ? _strings(body?['accepted_inputs'])?.toSet() : null,
      serverPackSha256: code == TutorErrorCode.pack ? _string(body?['server_pack_sha256']) : null,
    );
  }

  @override
  Future<void> cancel(int epoch) async {
    if (epoch <= _epoch) throw ArgumentError.value(epoch, 'epoch', 'must be above $_epoch');
    // Raised first, synchronously: from here no older turn is sent or played,
    // whatever happens to the network call below.
    _epoch = epoch;
    final sid = _sessionId;
    if (sid == null) return;
    for (var attempt = 1; attempt <= retry.attempts; attempt++) {
      if (attempt > 1) await _sleep(retry.pauseBefore(attempt));
      if (_epoch != epoch) return; // a later cancel took over
      try {
        final r = await _transport.post('/v1/sessions/$sid/cancel', {'cancel_epoch': epoch},
            bearer: _token, timeout: retry.timeout);
        if (r.status == 410) _sessionId = null;
        return; // the next turn carries the epoch anyway, so other errors need no retry
      } on TransportTimeout {
        continue;
      } on TransportFailure {
        continue;
      }
    }
  }

  Future<TransportResponse> _postOnce(String path, Map<String, Object?> body, {bool auth = true}) async {
    try {
      return await _transport.post(path, body, bearer: auth ? _token : null, timeout: retry.timeout);
    } on TransportTimeout {
      throw const TutorException(TutorErrorCode.offline);
    } on TransportFailure {
      throw const TutorException(TutorErrorCode.offline);
    }
  }

  TutorException _exception(TransportResponse r) {
    final code = r.status == 200 ? TutorErrorCode.protocol : _code(r);
    return TutorException(code,
        serverPackSha256: code == TutorErrorCode.pack ? _string(r.body?['server_pack_sha256']) : null);
  }

  static TutorErrorCode _code(TransportResponse r) =>
      TutorErrorCode.fromWire(r.body?['error']) ??
      switch (r.status) {
        401 || 403 => TutorErrorCode.forbidden,
        410 => TutorErrorCode.expired,
        429 => TutorErrorCode.quota,
        >= 500 => TutorErrorCode.offline,
        _ => TutorErrorCode.protocol,
      };
}

List<ClarifyLine>? _clarifyLines(Object? raw) {
  if (raw is! List || raw.isEmpty) return null;
  final out = <ClarifyLine>[];
  for (final l in raw) {
    if (l is! Map) return null;
    final label = l['label'], problem = l['problem'], candidates = _strings(l['candidates']);
    if (label is! String || problem is! String || candidates == null) return null;
    out.add((label: label, candidates: candidates, problem: problem));
  }
  return out;
}

List<String>? _strings(Object? raw) {
  if (raw is! List) return null;
  final out = <String>[];
  for (final v in raw) {
    if (v is! String) return null;
    out.add(v);
  }
  return out;
}

String? _string(Object? v) => v is String ? v : null;

final Random _random = Random.secure();

/// A random UUID version 4 in lower case, the form the turn request schema
/// requires for `idempotency_key`.
String uuidV4() {
  final b = List<int>.generate(16, (_) => _random.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
}
