import 'package:flutter_secure_storage/flutter_secure_storage.dart';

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
class SecureStore {
  SecureStore._();

  static const FlutterSecureStorage _s = FlutterSecureStorage();
  static final Map<String, String?> _mem = {};
  static final Map<String, Future<String?>> _reading = {};

  static Future<String?> read(String key) {
    if (_mem.containsKey(key)) return Future.value(_mem[key]);
    return _reading[key] ??= () async {
      try {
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
    _mem[key] = value;
    await _s.write(key: key, value: value);
  }

  static Future<void> delete(String key) async {
    _mem[key] = null;
    await _s.delete(key: key);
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
