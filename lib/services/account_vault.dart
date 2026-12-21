import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../e2ee/seal_ingress.dart';
import 'local_backup_service.dart';
import 'wallet_vault.dart';

/// Your chats kept through sign-out, locked — as My Wallet Diary is
/// ([WalletVault]).
///
/// Delivered messages leave the server, so the history on this device is
/// often the only copy. Signing out clears everything Aluta saved here; this
/// account's history is first sealed (AES-256-GCM, a key derived from the
/// account's vault key that the server keeps) and put back as one locked
/// item, `aluta_account_vault_<id>`. It holds what a backup holds — cached
/// chats, Our Space, the encrypted chats' own memory and keys — plus words
/// not sent yet and the music you were in the middle of. Nothing goes to the
/// server; only the same account signing in again on this device opens it
/// ([restore]). Deleting the account erases it.
class AccountVault {
  AccountVault._();

  static const _prefix = 'aluta_account_vault_';
  static String _vaultKey(int uid) => '$_prefix$uid';

  /// Its own key from the account's vault key (never the same key twice).
  static Future<SecretKey?> _key(int uid) async {
    final base = await WalletVault.keyFor(uid);
    if (base == null) return null;
    return Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
        secretKey: SecretKey(base),
        nonce: utf8.encode('aluta-account-vault'),
        info: utf8.encode('chats v1'));
  }

  /// Call while still signed in, BEFORE clearing the settings: returns what
  /// [putBack] writes after the clear — this account's history, locked, and
  /// any other account's locked history already here. With [lockMine] false
  /// (the account is being deleted) only the others'.
  static Future<Map<String, String>> beforeClear({bool lockMine = true}) async {
    final keep = <String, String>{};
    try {
      final prefs = await SharedPreferences.getInstance();
      final uid = await SealIngress.myUid();
      for (final k in prefs.getKeys()) {
        if (k.startsWith(_prefix) &&
            (lockMine || k != _vaultKey(uid ?? -1))) {
          final v = prefs.getString(k);
          if (v != null) keep[k] = v;
        }
        // Backup reminders: "Don't remind me" / the day they picked stays.
        if (k.startsWith('aluta_backup_') &&
            (lockMine || !k.endsWith('_${uid ?? -1}'))) {
          final v = prefs.get(k);
          if (v is String) keep[k] = v;
        }
      }
      if (!lockMine || uid == null) return keep;
      final key = await _key(uid);
      if (key == null) return keep; // no key: nothing safe to keep (as before)
      final plain = await LocalBackupService.instance.vaultPayload();
      final older = keep[_vaultKey(uid)];
      // The contents locked as they are (no extra encoding: on the web all
      // of this shares ~5 MB of storage).
      final box = await AesGcm.with256bits()
          .encrypt(plain, secretKey: key, nonce: _random(12));
      keep[_vaultKey(uid)] = jsonEncode({
        'v': 2,
        'n': base64Encode(box.nonce),
        'c': base64Encode(box.cipherText),
        'm': base64Encode(box.mac.bytes),
        // An older locked copy (not opened yet) rides along: nothing lost.
        'older': ?older,
      });
    } catch (_) {/* sign-out goes on regardless */}
    return keep;
  }

  /// After the settings were cleared: write back what [beforeClear] kept.
  static Future<void> putBack(Map<String, String> keep) async {
    if (keep.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final e in keep.entries) {
        await prefs.setString(e.key, e.value);
      }
    } catch (_) {}
  }

  /// Is this account's history from before still locked here?
  static Future<bool> locked(int uid) async =>
      (await SharedPreferences.getInstance()).containsKey(_vaultKey(uid));

  /// Signed in again: open this account's locked history and put it back —
  /// joined with anything already here (here wins). If it can't be opened
  /// yet (no connection), it stays locked for next time. True if restored.
  static Future<bool> restore(int uid) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final locked = prefs.getString(_vaultKey(uid));
      if (locked == null) return false;
      final key = await _key(uid);
      if (key == null) return false;
      if (!await _openInto(locked, key)) return false;
      await prefs.remove(_vaultKey(uid));
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _openInto(String locked, SecretKey key) async {
    try {
      final j = jsonDecode(locked) as Map<String, dynamic>;
      final clear = await AesGcm.with256bits().decrypt(
          SecretBox(base64Decode('${j['c']}'),
              nonce: base64Decode('${j['n']}'),
              mac: Mac(base64Decode('${j['m']}'))),
          secretKey: key);
      await LocalBackupService.instance.applyVault(clear);
      // The older copy last, so the newer one above wins where they differ.
      final older = j['older'];
      if (older is String) await _openInto(older, key);
      return true;
    } catch (_) {
      return false;
    }
  }

  static List<int> _random(int n) {
    final r = Random.secure();
    return List<int>.generate(n, (_) => r.nextInt(256));
  }
}
