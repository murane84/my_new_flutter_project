import 'dart:async';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import 'keys_guard.dart';

/// Encrypted storage (sign-in tokens, the 🔒 keys, the quick-unlock and
/// password-check records) with each value kept in memory once read.
///
/// On Windows, flutter_secure_storage keeps every value in ONE encrypted
/// file and decrypts all of it on EVERY read, right on the thread that also
/// runs the window (Flutter runs the app's code and the window together
/// there). Every server request reads the sign-in token, and the 🔒 key
/// store reads it too — so opening a chat meant dozens of full decrypts in
/// a row, and the window stopped answering clicks, the X and the taskbar.
/// Only this app writes these values, so the copy in memory stays right.
///
/// Windows only. On phones a push or a notification's quick reply runs in a
/// separate background copy of the app that can renew the sign-in tokens or
/// move a 🔒 session on — a copy kept in this one's memory would go stale
/// (and be written back). Phones read the store itself, as before.
class SecureStore {
  SecureStore._();

  static const FlutterSecureStorage _s = FlutterSecureStorage();
  static final Map<String, String?> _mem = {};
  static final Map<String, Future<String?>> _reading = {};
  static final bool _keep =
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  /// Windows: the keys' file whole again before its first use, and a copy of
  /// it kept in step from then on (see [KeysGuard]).
  static KeysGuard? _guard;
  static Future<void>? _opened;
  static int _saving = 0;

  static Future<void> _open() => _opened ??= () async {
        try {
          final g = KeysGuard(await getApplicationSupportDirectory()
              .timeout(const Duration(seconds: 3)))
            ..busy = () => _saving > 0;
          _guard = g;
          await g.open(() => _s.read(key: 'ozily.probe'));
        } catch (_) {/* as without a copy */}
      }();

  static Future<void> _save(Future<void> Function() step) async {
    if (!_keep) return step();
    await _open();
    _saving++;
    var ok = false;
    try {
      await step();
      ok = true;
    } finally {
      _saving--;
      if (ok && _saving == 0) unawaited(_guard?.keep());
    }
  }

  static Future<String?> read(String key) {
    if (!_keep) return _s.read(key: key);
    if (_mem.containsKey(key)) return Future.value(_mem[key]);
    return _reading[key] ??= () async {
      try {
        await _open();
        final v = await _s.read(key: key);
        // A write that landed while we read wins.
        if (!_mem.containsKey(key)) _mem[key] = v;
        return _mem[key];
      } finally {
        _reading.remove(key);
      }
    }();
  }

  static Future<void> write(String key, String value) async {
    if (_keep) _mem[key] = value;
    await _save(() => _s.write(key: key, value: value));
  }

  static Future<void> delete(String key) async {
    if (_keep) _mem[key] = null;
    await _save(() => _s.delete(key: key));
  }
}

/// The same calls as FlutterSecureStorage (read / write / delete by key),
/// through [SecureStore]'s memory.
class CachedSecureStorage {
  const CachedSecureStorage();

  Future<String?> read({required String key}) => SecureStore.read(key);

  Future<void> write({required String key, required String? value}) =>
      value == null ? SecureStore.delete(key) : SecureStore.write(key, value);

  Future<void> delete({required String key}) => SecureStore.delete(key);
}
