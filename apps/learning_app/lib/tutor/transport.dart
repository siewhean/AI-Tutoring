import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// One HTTP answer from the tutor server: the status and the JSON body, or
/// null when the body was empty or not a JSON object.
class TransportResponse {
  const TransportResponse(this.status, this.body);
  final int status;
  final Map<String, Object?>? body;
}

/// The request did not finish within its timeout. The server may still have
/// run it, so a turn is retried with the same idempotency key.
class TransportTimeout implements Exception {
  const TransportTimeout();
  @override
  String toString() => 'TransportTimeout';
}

/// The connection failed before an answer arrived (no network, refused,
/// reset, TLS failure).
class TransportFailure implements Exception {
  const TransportFailure();
  @override
  String toString() => 'TransportFailure';
}

/// The seam between [TutorClient] and the network, so tests can put a fake
/// server behind it.
abstract interface class TutorTransport {
  /// Posts [body] as JSON to [path]. Throws [TransportTimeout] or
  /// [TransportFailure]; never throws for an HTTP error status.
  Future<TransportResponse> post(String path, Map<String, Object?> body,
      {String? bearer, required Duration timeout});
}

/// [TutorTransport] over `dart:io`, so the app needs no HTTP package.
class HttpTutorTransport implements TutorTransport {
  HttpTutorTransport(this.baseUri, {HttpClient? client}) : _client = client ?? HttpClient();

  final Uri baseUri;
  final HttpClient _client;

  @override
  Future<TransportResponse> post(String path, Map<String, Object?> body,
      {String? bearer, required Duration timeout}) async {
    final uri = baseUri.resolve(path.startsWith('/') ? path.substring(1) : path);
    HttpClientRequest? request;
    try {
      return await () async {
        request = await _client.postUrl(uri);
        final r = request!;
        final bytes = utf8.encode(jsonEncode(body));
        r.headers.contentType = ContentType.json;
        r.headers.contentLength = bytes.length;
        if (bearer != null) r.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
        r.add(bytes);
        final response = await r.close();
        final text = await response.transform(utf8.decoder).join();
        return TransportResponse(response.statusCode, _jsonObject(text));
      }()
          .timeout(timeout);
    } on TimeoutException {
      request?.abort();
      throw const TransportTimeout();
    } on IOException {
      // SocketException, HttpException and TlsException are all IOExceptions.
      throw const TransportFailure();
    }
  }

  /// Closes the connection pool; in flight requests fail.
  void close() => _client.close(force: true);
}

Map<String, Object?>? _jsonObject(String text) {
  if (text.isEmpty) return null;
  try {
    final v = jsonDecode(text);
    return v is Map<String, Object?> ? v : null;
  } on FormatException {
    return null;
  }
}
