import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../screens/api_service.dart';

/// "Is this still you?" with the Aluta account password: the Wallet Diary
/// and Our Space lock when there's no fingerprint / phone lock in use (and
/// on the web).
///
/// Online the server checks it (and limits wrong tries). Offline it's checked
/// against a salted PBKDF2 of the password kept in this device's encrypted
/// store — written when the person signs in, changes the password, or
/// passes the online check; never the password itself — so the lock still
/// opens without internet. Offline wrong tries are limited here too.
class PasswordCheck {
  PasswordCheck._();

  static const _key = 'lock_pw_v1';
  static const _failsKey = 'lock_pw_fails_v1';
  static const int _iterations = 120000;
  static final FlutterSecureStorage _store = FlutterSecureStorage();

  static Pbkdf2 get _kdf =>
      Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: _iterations, bits: 256);

  /// Keep the offline check for [password] (sign-in, a new password, or a
  /// passed online check).
  static Future<void> remember(String password) async {
    if (password.isEmpty) return;
    try {
      final r = Random.secure();
      final salt = List<int>.generate(16, (_) => r.nextInt(256));
      final k = await _kdf.deriveKeyFromPassword(password: password, nonce: salt);
      final h = await k.extractBytes();
      await _store.write(
          key: _key,
          value: jsonEncode({
            'v': 1,
            'it': _iterations,
            's': base64Encode(salt),
            'h': base64Encode(h),
          }));
      await _store.delete(key: _failsKey);
    } catch (_) {/* best-effort */}
  }

  /// Signing out / deleting the account: no offline check left behind.
  static Future<void> forget() async {
    try {
      await _store.delete(key: _key);
      await _store.delete(key: _failsKey);
    } catch (_) {}
  }

  static Future<bool> _matchesLocal(String password) async {
    final raw = await _store.read(key: _key);
    if (raw == null) return false;
    final m = jsonDecode(raw) as Map<String, dynamic>;
    final salt = base64Decode('${m['s']}');
    final want = base64Decode('${m['h']}');
    final kdf = Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: (m['it'] as num?)?.toInt() ?? _iterations,
        bits: want.length * 8);
    final got = await (await kdf.deriveKeyFromPassword(
            password: password, nonce: salt))
        .extractBytes();
    if (got.length != want.length) return false;
    var diff = 0;
    for (var i = 0; i < got.length; i++) {
      diff |= got[i] ^ want[i];
    }
    return diff == 0;
  }

  /// Wrong offline tries within the last 10 minutes.
  static Future<List<int>> _recentFails() async {
    try {
      final raw = await _store.read(key: _failsKey);
      if (raw == null) return [];
      final now = DateTime.now().millisecondsSinceEpoch;
      return (jsonDecode(raw) as List)
          .map((e) => (e as num).toInt())
          .where((t) => now - t < 600000)
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// Set by the lock: the server says an old password was used here —
  /// lock everything again.
  static void Function()? onRevoked;

  static Future<void> _recheckOnline(String password) async {
    try {
      final r = await ApiService().confirmPassword(password);
      if (r['success'] == true || r['offline'] == true) return;
      // Only a clear "wrong password" (not a busy server, an expired
      // sign-in or too many tries) takes the device's check away.
      if ('${r['message'] ?? ''}' != "That password isn't right.") return;
      await _store.delete(key: _key); // only the current password, online
      onRevoked?.call();
    } catch (_) {}
  }

  /// null = right; otherwise what to tell the person.
  ///
  /// This device's own check comes first, so it works the same with or
  /// without internet. Only when it has none yet, or the password doesn't
  /// match it (changed on another device), the server is asked — and a
  /// right answer there renews the device's check.
  static Future<String?> verify(String password) async {
    try {
      if (await _store.read(key: _key) != null) {
        final fails = await _recentFails();
        if (fails.length >= 5) {
          return 'Too many tries. Wait a few minutes and try again.';
        }
        if (await _matchesLocal(password)) {
          await _store.delete(key: _failsKey);
          // Online, the server has the last word: a password changed (or
          // reset) since this device learned it stops working here too.
          _recheckOnline(password);
          return null;
        }
        final online = await ApiService().confirmPassword(password);
        if (online['success'] == true) {
          await remember(password); // a new password: the device learns it
          return null;
        }
        fails.add(DateTime.now().millisecondsSinceEpoch);
        await _store.write(key: _failsKey, value: jsonEncode(fails));
        if (online['offline'] != true && online['message'] != null) {
          return '${online['message']}';
        }
        return "That password isn't right.";
      }
    } catch (_) {/* the server below */}
    // No check on this device yet (signed in before this version): the
    // server, once — then the device keeps its own.
    final r = await ApiService().confirmPassword(password);
    if (r['success'] == true) {
      await remember(password);
      return null;
    }
    if (r['offline'] == true) {
      return 'This device needs internet once to learn your password '
          'check — after that it works offline too.';
    }
    return '${r['message'] ?? "That password isn't right."}';
  }
}
