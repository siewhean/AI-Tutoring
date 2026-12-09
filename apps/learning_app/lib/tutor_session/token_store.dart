import 'dart:io';

import 'package:flutter/services.dart';

/// Persistent storage for the device's tutor bearer token.
abstract interface class TokenStore {
  Future<String?> read();
  Future<void> write(String token);
  Future<void> delete();
}

/// Plain-file token store used in tests and non-iOS platforms.
class FileTokenStore implements TokenStore {
  FileTokenStore(this.file);
  final File file;

  @override
  Future<String?> read() async {
    if (!await file.exists()) return null;
    final t = (await file.readAsString()).trim();
    return t.isEmpty ? null : t;
  }

  @override
  Future<void> write(String token) async {
    await file.parent.create(recursive: true);
    await file.writeAsString(token, flush: true);
  }

  @override
  Future<void> delete() async {
    if (await file.exists()) await file.delete();
  }
}

/// iOS Keychain-backed token store (`KeychainPlugin.swift`), with one-time
/// automatic migration from a legacy plaintext [legacyFile] if present.
class KeychainTokenStore implements TokenStore {
  KeychainTokenStore({
    MethodChannel? channel,
    this.legacyFile,
    this.key = 'tutor_bearer_token',
  }) : _channel = channel ?? const MethodChannel('com.siewhean.ainotebook/keychain');

  final MethodChannel _channel;
  final File? legacyFile;
  final String key;

  @override
  Future<String?> read() async {
    try {
      final stored = await _channel.invokeMethod<String>('read', {'key': key});
      if (stored != null && stored.trim().isNotEmpty) {
        return stored.trim();
      }
      final legacy = legacyFile;
      if (legacy != null && await legacy.exists()) {
        final token = (await legacy.readAsString()).trim();
        if (token.isNotEmpty) {
          await write(token);
          try {
            await legacy.delete();
          } on Object {
            // Best-effort cleanup of legacy file after migration.
          }
          return token;
        }
      }
      return null;
    } on MissingPluginException {
      return legacyFile == null ? null : await FileTokenStore(legacyFile!).read();
    } on PlatformException {
      return legacyFile == null ? null : await FileTokenStore(legacyFile!).read();
    }
  }

  @override
  Future<void> write(String token) async {
    try {
      await _channel.invokeMethod<void>('write', {'key': key, 'value': token});
    } on MissingPluginException {
      if (legacyFile != null) await FileTokenStore(legacyFile!).write(token);
    } on PlatformException {
      if (legacyFile != null) await FileTokenStore(legacyFile!).write(token);
    }
  }

  @override
  Future<void> delete() async {
    try {
      await _channel.invokeMethod<void>('delete', {'key': key});
    } on MissingPluginException {
      // Ignore if native plugin absent.
    } on PlatformException {
      // Ignore Keychain delete errors.
    }
    if (legacyFile != null && await legacyFile!.exists()) {
      await legacyFile!.delete();
    }
  }
}
