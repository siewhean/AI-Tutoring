/// Content packs on the client: every word a student sees or hears comes from
/// here. The server only sends card references (id, version, slot, params);
/// the client renders the text from its own signed copy of the pack. The Dart
/// half of backend/app/content.py.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'validate.dart';

class PackError implements Exception {
  PackError(this.message);
  final String message;
  @override
  String toString() => 'PackError: $message';
}

final placeholder = RegExp(r'\{([a-z][a-z0-9_]*)\}');
final _digit = RegExp(r'\p{Nd}', unicode: true);
const paramTypes = {'int', 'var', 'position'};

/// A position param names a place on the page ("line 2"), never a quantity,
/// so only these slots may have one (D17).
const positionSlots = ['probe.', 'hint.', 'clarify.'];

/// The bytes Python's `json.dumps(doc, sort_keys=True, separators=(",", ":"),
/// ensure_ascii=False)` writes, encoded as UTF-8.
Uint8List canonicalBytes(Object? doc) {
  final out = StringBuffer();
  _writeCanonical(doc, out);
  return Uint8List.fromList(utf8.encode(out.toString()));
}

int _compareCodePoints(String a, String b) {
  final x = a.runes.toList(), y = b.runes.toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    if (x[i] != y[i]) return x[i] - y[i];
  }
  return x.length - y.length;
}

void _writeCanonical(Object? v, StringBuffer out) {
  if (v == null || v is bool || v is int || v is String) {
    out.write(_pyScalar(v));
  } else if (v is double) {
    // Python and Dart spell some floats differently (1e-07 against 1e-7), so a
    // pack with floats is refused rather than compared on a guess.
    throw PackError('pack contains a float ($v); packs hold only integers');
  } else if (v is List) {
    out.write('[');
    for (var i = 0; i < v.length; i++) {
      if (i > 0) out.write(',');
      _writeCanonical(v[i], out);
    }
    out.write(']');
  } else if (v is Map) {
    final keys = v.keys.cast<String>().toList()..sort(_compareCodePoints);
    out.write('{');
    for (var i = 0; i < keys.length; i++) {
      if (i > 0) out.write(',');
      out.write(_pyScalar(keys[i]));
      out.write(':');
      _writeCanonical(v[keys[i]], out);
    }
    out.write('}');
  } else {
    throw PackError('not JSON: ${v.runtimeType}');
  }
}

String _pyScalar(Object? v) {
  if (v == null) return 'null';
  if (v is bool || v is int) return '$v';
  final s = v as String;
  final b = StringBuffer('"');
  for (final c in s.runes) {
    switch (c) {
      case 0x22:
        b.write(r'\"');
      case 0x5c:
        b.write(r'\\');
      case 0x0a:
        b.write(r'\n');
      case 0x0d:
        b.write(r'\r');
      case 0x09:
        b.write(r'\t');
      case 0x08:
        b.write(r'\b');
      case 0x0c:
        b.write(r'\f');
      default:
        if (c < 0x20) {
          b.write('\\u${c.toRadixString(16).padLeft(4, '0')}');
        } else {
          b.writeCharCode(c);
        }
    }
  }
  b.write('"');
  return b.toString();
}

/// Problems that would let a pack leak numbers or break rendering. The review
/// bank check that needs the algebra parser stays on the build side
/// (tools/build_pack.py), which refuses to sign a pack that fails it.
List<String> lintPack(Map<String, Object?> doc) {
  final problems = <String>[];
  final cards = doc['cards'] as Map;
  for (final c in cards.entries) {
    final slots = (c.value as Map)['slots'] as Map;
    for (final s in slots.entries) {
      final slot = s.key as String;
      final text = (s.value as Map)['text'] as String;
      final params = ((s.value as Map)['params'] as Map).cast<String, Object?>();
      if (_digit.hasMatch(text)) {
        problems.add('${c.key}:$slot has a digit in its text; numbers must come from params');
      }
      final used = placeholder.allMatches(text).map((m) => m[1]!).toSet();
      for (final p in used.difference(params.keys.toSet())) {
        problems.add('${c.key}:$slot uses {$p} but does not declare it');
      }
      for (final p in params.entries) {
        if (!paramTypes.contains(p.value)) {
          problems.add('${c.key}:$slot param ${p.key} has unknown type ${p.value}');
        }
        if (p.value == 'position' && !positionSlots.any(slot.startsWith)) {
          problems.add('${c.key}:$slot param ${p.key} is a position outside a probe, hint or clarify slot');
        }
      }
    }
  }
  final classes = (doc['error_classes'] as Map?) ?? const {};
  bool named(Object? slot) => cards.values.any((c) => ((c as Map)['slots'] as Map).containsKey(slot));
  for (final e in classes.entries) {
    final spec = e.value as Map;
    final names = <String, Object?>{
      for (final f in ['probe', 'simpler_probe', 'hint']) f: spec[f],
      for (final p in ((spec['probes_by_code'] as Map?) ?? const {}).entries) 'probes_by_code.${p.key}': p.value,
    };
    for (final n in names.entries) {
      if (n.value != null && !named(n.value)) {
        problems.add('error class ${e.key} names missing ${n.key} ${n.value}');
      }
    }
  }
  return problems;
}

class ContentPack {
  ContentPack._(this.doc, this.sha256);

  /// The parsed pack. Treat as read only.
  final Map<String, Object?> doc;

  /// Lower case hex SHA-256 of the pack bytes; envelopes carry the same value.
  final String sha256;

  /// Checks, in order: the Ed25519 [signatureBase64] (the text of pack.sig)
  /// over [raw] with [publicKey] (32 raw bytes, embedded in the app), the
  /// SHA-256 against [expectedSha256] when given, that the bytes are the
  /// canonical form tools/build_pack.py writes, and the pack lint. Any failure
  /// throws [PackError]; there is no way to load a pack without a signature.
  static Future<ContentPack> load(
    List<int> raw, {
    required String signatureBase64,
    required List<int> publicKey,
    String? expectedSha256,
  }) async {
    final bytes = Uint8List.fromList(raw);
    if (publicKey.length != 32) throw PackError('public key must be 32 bytes');
    List<int> sig;
    try {
      sig = base64.decode(signatureBase64.trim());
    } on FormatException {
      throw PackError('signature is not base64');
    }
    final ok = await Ed25519().verify(
      bytes,
      signature: Signature(sig, publicKey: SimplePublicKey(publicKey, type: KeyPairType.ed25519)),
    );
    if (!ok) throw PackError('pack signature check failed');

    final sha = _hex((await Sha256().hash(bytes)).bytes);
    if (expectedSha256 != null && expectedSha256.trim() != sha) {
      throw PackError('pack sha256 is $sha, expected ${expectedSha256.trim()}');
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } on FormatException catch (e) {
      throw PackError('pack.json is not JSON: ${e.message}');
    }
    if (decoded is! Map) throw PackError('pack.json is not an object');
    final doc = decoded.cast<String, Object?>();
    final canon = canonicalBytes(doc);
    if (!_sameBytes(canon, bytes)) {
      throw PackError('pack.json is not in canonical form; rebuild it with tools/build_pack.py');
    }
    final problems = lintPack(doc);
    if (problems.isNotEmpty) throw PackError(problems.join('; '));
    return ContentPack._(doc, sha);
  }

  String get cardId => (doc['concept'] as Map)['concept_id'] as String;

  Map<String, Object?> _card(Object? id) {
    final card = (doc['cards'] as Map)[id];
    if (card == null) throw ContractError('unknown_card', '$id');
    return (card as Map).cast<String, Object?>();
  }

  /// The `cards` entry of the context [validateEnvelope] expects.
  Map<String, Object?> cardsContext() => {
        for (final c in (doc['cards'] as Map).entries)
          c.key as String: {
            'version': (c.value as Map)['version'],
            'slots': ((c.value as Map)['slots'] as Map).keys.cast<String>().toList()..sort(),
            'params': {
              for (final s in ((c.value as Map)['slots'] as Map).entries)
                s.key as String: Map<String, Object?>.from((s.value as Map)['params'] as Map),
            },
          },
      };

  /// A card reference for this pack's concept card, with params checked
  /// against the slot.
  Map<String, Object?> ref(String slot, Map<String, Object> params) {
    final card = _card(cardId);
    final ref = <String, Object?>{
      'id': cardId,
      'version': card['version'],
      'slot': slot,
      'params': {...params}
    };
    _checkRef(ref);
    return ref;
  }

  void _checkRef(Map<Object?, Object?> ref) {
    final card = _card(ref['id']);
    final slots = card['slots'] as Map;
    if (card['version'] != ref['version'] || !slots.containsKey(ref['slot'])) {
      throw ContractError('unknown_card', '${ref['id']} v${ref['version']} ${ref['slot']}');
    }
    if (ref['params'] is! Map) throw ContractError('card_params', '${ref['slot']}: params missing');
    checkCardParams(ref, (slots[ref['slot']] as Map)['params'] as Map);
  }

  /// The text the student sees for a card reference. The reference is checked
  /// first (card, version, slot, and exactly the declared params with their
  /// types), so a placeholder is never shown raw and no unapproved value
  /// reaches the screen.
  String render(Map<Object?, Object?> ref) {
    _checkRef(ref);
    final slots = _card(ref['id'])['slots'] as Map;
    final text = (slots[ref['slot']] as Map)['text'] as String;
    final params = ref['params'] as Map;
    return text.replaceAllMapped(placeholder, (m) => '${params[m[1]]}');
  }
}

String _hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
