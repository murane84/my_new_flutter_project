import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path_provider/path_provider.dart';
import 'package:pochi/pochi.dart' as pochi;
import 'package:shared_preferences/shared_preferences.dart';

import '../e2ee/seal_ingress.dart';
import '../screens/token_helper.dart';
import '../utils/app_config.dart';
import '../utils/net.dart' as http;

/// My Wallet Diary kept through sign-out, locked.
///
/// Signing out clears everything Aluta saved on this device. An account's
/// My Wallet Diary (its money `aluta_pochi_<id>.v1`, anything kept aside
/// `….v1.rescue`, its drafts and place) is first sealed with AES-256-GCM
/// under a key the server keeps for that account (GET /pochi/vault-key), and
/// put back as one locked item, `aluta_wallet_vault_<id>`. The money never
/// goes to the server, and the key alone opens nothing — only that account
/// signing in again on this device brings it back ([restore], run before
/// the Wallet Diary loads). Deleting the account erases it.
class WalletVault {
  WalletVault._();

  static const _vaultPrefix = 'aluta_wallet_vault_';
  static String _mine(int uid) => 'aluta_pochi_$uid.';
  static String _vaultKey(int uid) => '$_vaultPrefix$uid';

  /// The diary's storage name for an account (Coin Diary's storagePrefix).
  static String prefixOf(int uid) => 'aluta_pochi_$uid';

  // ── Where the money is kept ──────────────────────────────────────────────
  // On phones and computers each account's diary is its own small file in
  // this folder (PochiHost.diaryDir); the web keeps the settings. The money
  // is only ever read / put back / removed through Coin Diary
  // (Pochi.readStored / restoreStored / clearStored), never by its keys.

  static String? _dir;
  static bool _dirKnown = false;

  /// The diary folder (null on the web). Known once [diaryDir] has run —
  /// Home asks for it at start, before any diary opens.
  static String? get diaryDirNow => _dir;
  static bool get diaryDirKnown => _dirKnown || kIsWeb;

  static Future<String?> diaryDir() async {
    if (kIsWeb) return null;
    if (_dirKnown) return _dir;
    try {
      _dir = (await getApplicationSupportDirectory()).path;
    } catch (_) {
      _dir = null; // no folder: the settings keep working
    }
    _dirKnown = true;
    return _dir;
  }

  /// The account signing out (or being deleted): its stored diary is
  /// removed by [dropLeaving] once the settings are cleared.
  static int? _leaving;

  /// After the settings were cleared at sign-out / account deletion: the
  /// leaving account's diary goes from this device too (its locked copy, if
  /// any, was taken by [beforeClear]). Closes that diary first.
  static Future<void> dropLeaving() async {
    final uid = _leaving;
    _leaving = null;
    if (uid == null) return;
    try {
      await pochi.Pochi.clearStored(prefixOf(uid), diaryDir: await diaryDir());
    } catch (_) {}
  }

  /// The account's key, held in memory once fetched so signing out works
  /// even without a connection.
  static final Map<int, List<int>> _keys = {};

  static Future<List<int>?> _key(int uid) async {
    final have = _keys[uid];
    if (have != null) return have;
    try {
      final token = await getToken();
      if (token == null) return null;
      final r = await http.get(
          Uri.parse('${await AppConfig.baseUrl}/pochi/vault-key'),
          headers: {'Authorization': 'Bearer $token'}).timeout(
          const Duration(seconds: 12));
      if (r.statusCode != 200) return null;
      final k = base64Decode('${(jsonDecode(r.body) as Map)['key']}');
      if (k.length != 32) return null;
      return _keys[uid] = k;
    } catch (_) {
      return null;
    }
  }

  /// The account's key (also locks the rest of the account's local data —
  /// see AccountVault, which derives its own key from it).
  static Future<List<int>?> keyFor(int uid) => _key(uid);

  /// Fetch the key ahead of time (app start, Wallet Diary opening).
  static Future<void> prime(int uid) async => _key(uid);

  /// Call while still signed in, BEFORE clearing the settings: returns what
  /// [putBack] writes after the clear — this account's Wallet Diary, locked,
  /// and any other account's locked Wallet Diary already on this device.
  /// With [lockMine] false (the account is being deleted) only the others'.
  static Future<Map<String, String>> beforeClear({bool lockMine = true}) async {
    final keep = <String, String>{};
    try {
      final prefs = await SharedPreferences.getInstance();
      final uid = await SealIngress.myUid();
      _leaving = uid;
      for (final k in prefs.getKeys()) {
        if (k.startsWith(_vaultPrefix) && (lockMine || k != _vaultKey(uid ?? -1))) {
          final v = prefs.getString(k);
          if (v != null) keep[k] = v;
        }
      }
      if (!lockMine || uid == null) return keep;
      final data = <String, String>{};
      // Drafts, place, sync state: from the settings, as before. The money
      // itself comes through Coin Diary (it may live in its own file), and
      // is locked under the same names as always, so older copies still
      // open and newer ones open on older builds.
      for (final k in prefs.getKeys()) {
        if (k.startsWith(_mine(uid)) &&
            !k.endsWith('.v1') &&
            !k.endsWith('.v1.rescue')) {
          final v = prefs.get(k);
          if (v is String) data[k] = v;
        }
      }
      final prefix = prefixOf(uid);
      final stored =
          await pochi.Pochi.readStored(prefix, diaryDir: await diaryDir());
      for (final e in stored.entries) {
        data['$prefix.${e.key}'] = e.value;
      }
      if (data.isEmpty) return keep;
      // An older locked copy (it couldn't be opened yet) is carried inside
      // the new one, so nothing is ever lost.
      final older = keep[_vaultKey(uid)];
      if (older != null) data['__older_vault'] = older;
      final key = await _key(uid);
      if (key == null) return keep; // no key: nothing safe to keep (as before)
      final nonce = _random(12);
      final box = await AesGcm.with256bits().encrypt(
          utf8.encode(jsonEncode(data)),
          secretKey: SecretKey(key),
          nonce: nonce);
      keep[_vaultKey(uid)] = jsonEncode({
        'v': 1,
        'n': base64Encode(box.nonce),
        'c': base64Encode(box.cipherText),
        'm': base64Encode(box.mac.bytes),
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

  /// Is this account's Wallet Diary from before still locked here?
  static Future<bool> locked(int uid) async =>
      (await SharedPreferences.getInstance()).containsKey(_vaultKey(uid));

  /// Before this account's Wallet Diary loads: open its locked copy, if
  /// any, and put it back. Money already here is merged with it (records
  /// are joined by id; what's here wins), so nothing is overwritten. If it
  /// can't be opened yet (no connection), it stays locked for next time.
  static Future<void> restore(int uid) async {
    final prefs = await SharedPreferences.getInstance();
    final locked = prefs.getString(_vaultKey(uid));
    if (locked == null) {
      prime(uid); // ready for a later sign-out
      return;
    }
    final key = await _key(uid);
    if (key == null) return;
    final data = await _open(locked, key);
    if (data == null) return; // not openable with this key: left as it is
    await _write(prefs, data, key);
    await prefs.remove(_vaultKey(uid));
  }

  static Future<Map<String, dynamic>?> _open(String locked, List<int> key) async {
    try {
      final j = jsonDecode(locked) as Map<String, dynamic>;
      final plain = await AesGcm.with256bits().decrypt(
          SecretBox(base64Decode('${j['c']}'),
              nonce: base64Decode('${j['n']}'),
              mac: Mac(base64Decode('${j['m']}'))),
          secretKey: SecretKey(key));
      return (jsonDecode(utf8.decode(plain)) as Map).cast<String, dynamic>();
    } catch (_) {
      return null;
    }
  }

  static Future<void> _write(
      SharedPreferences prefs, Map<String, dynamic> data, List<int> key) async {
    final older = data.remove('__older_vault');
    final dir = await diaryDir();
    for (final e in data.entries) {
      final v = '${e.value}';
      final money = _moneyPart(e.key);
      if (money != null) {
        // The money, through Coin Diary (its file or the settings): joined
        // with what's here (what's here wins), or put back if none.
        final (prefix, part) = money;
        final here = (await pochi.Pochi.readStored(prefix, diaryDir: dir))[part];
        if (part == 'v1') {
          await pochi.Pochi.restoreStored(
              prefix, {'v1': here == null ? v : mergeMoney(here, v)},
              diaryDir: dir);
        } else if (here == null) {
          await pochi.Pochi.restoreStored(prefix, {part: v}, diaryDir: dir);
        }
        continue;
      }
      final here = prefs.getString(e.key);
      if (here == null) await prefs.setString(e.key, v);
      // Drafts and place: what's here is newer.
    }
    // An older locked copy carried inside: joined in last, so the newer
    // copy above wins wherever they differ.
    if (older is String) {
      final inner = await _open(older, key);
      if (inner != null) await _write(prefs, inner, key);
    }
  }

  /// `aluta_pochi_<id>.v1` → (`aluta_pochi_<id>`, 'v1'); `….v1.rescue` →
  /// (…, 'v1.rescue'); anything else → null.
  static (String, String)? _moneyPart(String key) {
    final m = RegExp(r'^(aluta_pochi_[^.]+)\.(v1|v1\.rescue)$').firstMatch(key);
    return m == null ? null : (m.group(1)!, m.group(2)!);
  }

  /// [_moneyPart], for the backups.
  static (String, String)? moneyPartOf(String key) => _moneyPart(key);

  /// Join two saved Wallet Diaries: every list of records is joined by id
  /// ([here]'s copy wins), every other field is [here]'s.
  static String mergeMoney(String here, String kept) {
    Map<String, dynamic>? read(String s) {
      try {
        return (jsonDecode(s) as Map).cast<String, dynamic>();
      } catch (_) {
        return null;
      }
    }

    final a = read(here), b = read(kept);
    if (a == null) return b == null ? here : kept;
    if (b == null) return here;
    final out = <String, dynamic>{...b, ...a};
    for (final k in {...a.keys, ...b.keys}) {
      final la = a[k], lb = b[k];
      if (la is List && lb is List) {
        final ids = <String>{};
        final joined = <dynamic>[];
        for (final x in [...la, ...lb]) {
          final id = x is Map ? x['id'] : null;
          if (id == null) {
            // Plain values (e.g. category ids): each once.
            final key = jsonEncode(x);
            if (ids.add('v:$key')) joined.add(x);
          } else if (ids.add('$id')) {
            joined.add(x);
          }
        }
        out[k] = joined;
      }
    }
    return jsonEncode(out);
  }

  static List<int> _random(int n) {
    final r = Random.secure();
    return List<int>.generate(n, (_) => r.nextInt(256));
  }
}
