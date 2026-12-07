/// A JSON Schema (draft 2020-12) checker for the subset of keywords that
/// contracts/schemas uses. It answers only "valid or not" with the first
/// problem found, because the protocol reports every schema failure under the
/// one code `schema` (as contracts/validate.py does).
///
/// A keyword it does not know makes construction throw, so a schema change
/// that needs a new keyword fails the Dart tests instead of passing silently.
library;

import 'dart:convert';

class SchemaError implements Exception {
  SchemaError(this.path, this.message);
  final String path;
  final String message;
  @override
  String toString() => '$path: $message';
}

/// Keywords that never change the result.
const _annotations = {
  r'$schema',
  r'$id',
  r'$comment',
  'title',
  'description',
  'examples',
  'default',
  r'$defs',
};

const _supported = {
  'type',
  r'$ref',
  'properties',
  'additionalProperties',
  'required',
  'const',
  'enum',
  'minimum',
  'maximum',
  'exclusiveMinimum',
  'exclusiveMaximum',
  'pattern',
  'if',
  'then',
  'else',
  'minLength',
  'maxLength',
  'minItems',
  'maxItems',
  'items',
  'oneOf',
  'anyOf',
  'allOf',
  'not',
  'minProperties',
  'maxProperties',
  'propertyNames',
  'uniqueItems',
  'format',
};

class JsonSchema {
  JsonSchema(Map<String, Object?> root) : _root = root {
    _checkKeywords(root, '#');
  }

  factory JsonSchema.parse(String source) => JsonSchema((jsonDecode(source) as Map).cast<String, Object?>());

  final Map<String, Object?> _root;
  final Map<String, RegExp> _patterns = {};

  /// Throws [SchemaError] for the first problem, or returns normally.
  void validate(Object? doc) {
    final err = _check(_root, doc, '');
    if (err != null) throw err;
  }

  bool isValid(Object? doc) => _check(_root, doc, '') == null;

  void _checkKeywords(Object? node, String where) {
    if (node is bool) return;
    if (node is! Map) {
      throw ArgumentError('schema at $where is not an object or boolean');
    }
    for (final entry in node.entries) {
      final k = entry.key as String;
      final v = entry.value;
      if (k == r'$defs') {
        (v as Map).forEach((name, s) => _checkKeywords(s, '$where/\$defs/$name'));
        continue;
      }
      if (_annotations.contains(k)) continue;
      if (!_supported.contains(k)) {
        throw ArgumentError('unsupported schema keyword "$k" at $where');
      }
      switch (k) {
        case 'properties':
          (v as Map).forEach((name, s) => _checkKeywords(s, '$where/properties/$name'));
        case 'additionalProperties' || 'items' || 'if' || 'then' || 'else' || 'not' || 'propertyNames':
          _checkKeywords(v, '$where/$k');
        case 'oneOf' || 'anyOf' || 'allOf':
          final list = v as List;
          for (var i = 0; i < list.length; i++) {
            _checkKeywords(list[i], '$where/$k/$i');
          }
        case r'$ref':
          final ref = v as String;
          if (!ref.startsWith('#/')) {
            throw ArgumentError('only local \$ref is supported, got $ref at $where');
          }
          _resolve(ref);
        case 'format':
          if (v != 'date-time') {
            throw ArgumentError('unsupported format "$v" at $where');
          }
      }
    }
  }

  Object? _resolve(String ref) {
    Object? node = _root;
    for (final raw in ref.substring(2).split('/')) {
      final part = raw.replaceAll('~1', '/').replaceAll('~0', '~');
      if (node is Map && node.containsKey(part)) {
        node = node[part];
      } else {
        throw ArgumentError('unresolvable \$ref $ref');
      }
    }
    return node;
  }

  RegExp _regex(String p) => _patterns.putIfAbsent(p, () => RegExp(p));

  SchemaError? _check(Object? schema, Object? doc, String path) {
    if (schema == true) return null;
    if (schema == false) return SchemaError(path, 'no value is allowed here');
    final s = schema as Map;
    SchemaError fail(String m) => SchemaError(path, m);

    if (s.containsKey(r'$ref')) {
      final e = _check(_resolve(s[r'$ref'] as String), doc, path);
      if (e != null) return e;
    }

    if (s.containsKey('type')) {
      final t = s['type'];
      final types = t is List ? t.cast<String>() : [t as String];
      if (!types.any((ty) => _isType(doc, ty))) {
        return fail('${_show(doc)} is not of type ${types.join(" or ")}');
      }
    }
    if (s.containsKey('const') && !jsonEquals(s['const'], doc)) {
      return fail('${_show(doc)} is not ${_show(s['const'])}');
    }
    if (s.containsKey('enum') && !(s['enum'] as List).any((e) => jsonEquals(e, doc))) {
      return fail('${_show(doc)} is not one of ${_show(s['enum'])}');
    }

    if (_isNumber(doc)) {
      final n = doc as num;
      if (s['minimum'] is num && n < (s['minimum'] as num)) return fail('$n is less than ${s['minimum']}');
      if (s['maximum'] is num && n > (s['maximum'] as num)) return fail('$n is more than ${s['maximum']}');
      if (s['exclusiveMinimum'] is num && n <= (s['exclusiveMinimum'] as num)) {
        return fail('$n is not more than ${s['exclusiveMinimum']}');
      }
      if (s['exclusiveMaximum'] is num && n >= (s['exclusiveMaximum'] as num)) {
        return fail('$n is not less than ${s['exclusiveMaximum']}');
      }
    }

    if (doc is String) {
      // Python counts code points; so do runes.
      final len = doc.runes.length;
      if (s['minLength'] is int && len < (s['minLength'] as int)) return fail('${_show(doc)} is too short');
      if (s['maxLength'] is int && len > (s['maxLength'] as int)) return fail('${_show(doc)} is too long');
      if (s['pattern'] is String && !_regex(s['pattern'] as String).hasMatch(doc)) {
        return fail('${_show(doc)} does not match ${s['pattern']}');
      }
      if (s['format'] == 'date-time' && !isRfc3339DateTime(doc)) {
        return fail('${_show(doc)} is not a date-time');
      }
    }

    if (doc is List) {
      if (s['minItems'] is int && doc.length < (s['minItems'] as int)) return fail('too few items');
      if (s['maxItems'] is int && doc.length > (s['maxItems'] as int)) return fail('too many items');
      if (s['uniqueItems'] == true) {
        for (var i = 0; i < doc.length; i++) {
          for (var j = i + 1; j < doc.length; j++) {
            if (jsonEquals(doc[i], doc[j])) return fail('items are not unique');
          }
        }
      }
      if (s.containsKey('items')) {
        for (var i = 0; i < doc.length; i++) {
          final e = _check(s['items'], doc[i], '$path/$i');
          if (e != null) return e;
        }
      }
    }

    if (doc is Map) {
      if (s['minProperties'] is int && doc.length < (s['minProperties'] as int)) {
        return fail('too few properties');
      }
      if (s['maxProperties'] is int && doc.length > (s['maxProperties'] as int)) {
        return fail('too many properties');
      }
      if (s['required'] is List) {
        for (final r in s['required'] as List) {
          if (!doc.containsKey(r)) return fail('"$r" is a required property');
        }
      }
      if (s.containsKey('propertyNames')) {
        for (final k in doc.keys) {
          final e = _check(s['propertyNames'], k, path);
          if (e != null) return e;
        }
      }
      final props = (s['properties'] as Map?) ?? const {};
      for (final entry in doc.entries) {
        final key = entry.key as String;
        final sub = '$path/$key';
        if (props.containsKey(key)) {
          final e = _check(props[key], entry.value, sub);
          if (e != null) return e;
        } else if (s.containsKey('additionalProperties')) {
          final e = _check(s['additionalProperties'], entry.value, sub);
          if (e != null) {
            return s['additionalProperties'] == false ? fail('additional property "$key" is not allowed') : e;
          }
        }
      }
    }

    if (s['allOf'] is List) {
      for (final sub in s['allOf'] as List) {
        final e = _check(sub, doc, path);
        if (e != null) return e;
      }
    }
    if (s['anyOf'] is List) {
      if (!(s['anyOf'] as List).any((sub) => _check(sub, doc, path) == null)) {
        return fail('${_show(doc)} matches none of anyOf');
      }
    }
    if (s['oneOf'] is List) {
      final n = (s['oneOf'] as List).where((sub) => _check(sub, doc, path) == null).length;
      if (n != 1) return fail('${_show(doc)} matches $n of oneOf, not exactly 1');
    }
    if (s.containsKey('not') && _check(s['not'], doc, path) == null) {
      return fail('${_show(doc)} must not match "not"');
    }
    if (s.containsKey('if')) {
      final branch = _check(s['if'], doc, path) == null ? s['then'] : s['else'];
      if (branch != null) {
        final e = _check(branch, doc, path);
        if (e != null) return e;
      }
    }
    return null;
  }
}

bool _isNumber(Object? v) => v is num;

bool _isType(Object? v, String type) => switch (type) {
      'object' => v is Map,
      'array' => v is List,
      'string' => v is String,
      'boolean' => v is bool,
      'null' => v == null,
      'number' => v is num,
      // As in Python's jsonschema, 3.0 is an integer.
      'integer' => v is int || (v is double && v.isFinite && v == v.truncateToDouble()),
      _ => throw ArgumentError('unknown type $type'),
    };

/// JSON equality: numbers compare by value, booleans never equal numbers.
bool jsonEquals(Object? a, Object? b) {
  if (a is bool || b is bool) return a == b;
  if (a is num && b is num) return a == b;
  if (a is String || b is String || a == null || b == null) return a == b;
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!jsonEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final k in a.keys) {
      if (!b.containsKey(k) || !jsonEquals(a[k], b[k])) return false;
    }
    return true;
  }
  return false;
}

final _dateTime = RegExp(r'^(\d{4})-(\d{2})-(\d{2})[Tt](\d{2}):(\d{2}):(\d{2})(\.\d+)?([Zz]|[+-](\d{2}):(\d{2}))$');

/// RFC 3339 date-time, including the day-of-month and leap second limits.
bool isRfc3339DateTime(String s) {
  final m = _dateTime.firstMatch(s);
  if (m == null) return false;
  final y = int.parse(m[1]!), mo = int.parse(m[2]!), d = int.parse(m[3]!);
  final h = int.parse(m[4]!), mi = int.parse(m[5]!), sec = int.parse(m[6]!);
  if (mo < 1 || mo > 12 || d < 1) return false;
  final leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0;
  const days = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  if (d > (mo == 2 && leap ? 29 : days[mo - 1])) return false;
  if (h > 23 || mi > 59 || sec > 60) return false;
  if (m[9] != null && (int.parse(m[9]!) > 23 || int.parse(m[10]!) > 59)) return false;
  return true;
}

String _show(Object? v) {
  final s = jsonEncode(v);
  return s.length > 60 ? '${s.substring(0, 57)}...' : s;
}
