import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:pochi/pochi.dart' as pochi;
import 'package:shared_preferences/shared_preferences.dart';

import '../e2ee/seal_keystore.dart';
import '../screens/token_helper.dart';
import '../utils/app_config.dart';
import '../utils/net.dart' as http;
import 'local_backup_service.dart';

/// My Wallet Diary kept the same on the account's devices, through
/// Aluta's server (routers/wallet_sync.py).
///
/// Each change is sealed here with AES-GCM under the sync key: on the phone
/// it's derived from the backup recovery key; a computer linked by QR gets
/// that derived key — never the recovery key itself, so it can't open the
/// backup. The server keeps sealed bytes only; without the key nobody,
/// Aluta included, can read them. Each sealed change names its key (a
/// short id, not the key), so a device can tell when the others moved to a
/// new one.
///
/// Sealed: "AWS1" ‖ key id (8) ‖ nonce (12) ‖ ciphertext ‖ tag (16), with
/// "AWS1" ‖ key id as associated data.
class AlutaWalletSync implements pochi.WalletSyncHost {
  AlutaWalletSync();

  static final _magic = ascii.encode('AWS1');
  static final _aes = AesGcm.with256bits();

  List<int>? _keyBytes;
  SecretKey? _key;
  List<int>? _kid;
  int? _pending; // the cursor past the last pull, until commit()

  // ── The key ─────────────────────────────────────────────────────────────

  static Future<String> _uid() async =>
      (await SharedPreferences.getInstance()).getString('my_user_id') ?? 'x';

  static Future<String> _slot() async => 'aluta_wallet_sync_key_${await _uid()}';

  /// This device's sync key: from its recovery key, else the one handed over
  /// when it was linked by QR. Null: not set up here.
  static Future<List<int>?> keyBytes() async {
    final recovery = await LocalBackupService.instance.savedRecoveryKey();
    if (recovery != null) {
      final k = await Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
          secretKey: SecretKey(recovery),
          nonce: utf8.encode('aluta-sync'),
          info: utf8.encode('aluta-wallet-sync-v1'));
      return k.extractBytes();
    }
    try {
      final v = await SealKeyStore.platformStorage().read(await _slot());
      final b = v == null ? null : base64Decode(v);
      return b != null && b.length == 32 ? b : null;
    } catch (_) {
      return null;
    }
  }

  /// The sync key handed over by the account's phone (QR link). From now on
  /// this device reads the account's changes from the start of what the
  /// server keeps, under it.
  static Future<void> adoptKey(List<int> key) async {
    if (key.length != 32) return;
    await SealKeyStore.platformStorage().write(await _slot(), base64Encode(key));
    final p = await SharedPreferences.getInstance();
    await p.remove(await _afterKey());
  }

  Future<SecretKey?> _secret() async {
    final bytes = await keyBytes();
    if (bytes == null) return null;
    if (_key == null || !_same(_keyBytes, bytes)) {
      _keyBytes = bytes;
      _key = SecretKey(bytes);
      final h = await Sha256().hash([...bytes, ...utf8.encode('aluta-sync-kid')]);
      _kid = h.bytes.sublist(0, 8);
    }
    return _key;
  }

  static bool _same(List<int>? a, List<int> b) {
    if (a == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // ── The way there ───────────────────────────────────────────────────────

  Future<Map<String, String>?> _auth() async {
    final t = await getToken();
    return t == null
        ? null
        : {'Authorization': 'Bearer $t', 'Content-Type': 'application/json'};
  }

  /// This device to the server, for one account: a random id, a different
  /// one for each account signed in here, so accounts sharing a computer
  /// can't be told apart as one device.
  /// This device's id as the server knows it (its wallet_sync notes name
  /// the device that sent a change, so this one can skip its own).
  static Future<String> deviceId() => _device();

  static Future<String> _device() async {
    final p = await SharedPreferences.getInstance();
    final k = 'aluta_wallet_sync_device_${await _uid()}';
    var d = p.getString(k);
    if (d == null) {
      final r = Random.secure();
      d = List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      await p.setString(k, d);
    }
    return d;
  }

  static Future<String> _afterKey() async => 'aluta_wallet_sync_after_${await _uid()}';

  @override
  Future<bool> ready() async =>
      await getToken() != null && await _secret() != null;

  @override
  Future<String> keyId() async {
    await _secret();
    return _kid == null ? '' : base64Encode(_kid!);
  }

  @override
  Future<void> push(Map<String, dynamic> change, {required bool full}) async {
    final key = await _secret();
    final h = await _auth();
    if (key == null || h == null) throw Exception('Not ready');
    final head = [..._magic, ..._kid!];
    final box = await _aes.encrypt(utf8.encode(jsonEncode(change)),
        secretKey: key, aad: head);
    final blob = [...head, ...box.nonce, ...box.cipherText, ...box.mac.bytes];
    final r = await http.post(
        Uri.parse('${await AppConfig.baseUrl}/pochi/sync'),
        headers: h,
        body: jsonEncode(
            {'device': await _device(), 'full': full, 'blob': base64Encode(blob)}));
    if (r.statusCode != 200) throw Exception('Sync refused (${r.statusCode})');
  }

  @override
  Future<List<Map<String, dynamic>>> pull() async {
    _pending = null;
    final key = await _secret();
    final h = await _auth();
    if (key == null || h == null) return const [];
    final p = await SharedPreferences.getInstance();
    var after = p.getInt(await _afterKey()) ?? 0;
    final device = await _device();
    final out = <Map<String, dynamic>>[];
    for (var page = 0; page < 40; page++) {
      final r = await http.get(
          Uri.parse('${await AppConfig.baseUrl}/pochi/sync').replace(
              queryParameters: {'after': '$after', 'device': device}),
          headers: h);
      if (r.statusCode != 200) throw Exception('Sync refused (${r.statusCode})');
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      for (final e in (j['events'] as List? ?? const [])) {
        List<int> b;
        try {
          b = base64Decode('${e['blob']}');
        } catch (_) {
          continue;
        }
        out.add(await _open(b, key) ?? const {'otherKey': true});
      }
      after = (j['last'] as num?)?.toInt() ?? after;
      if (j['more'] != true) break;
    }
    _pending = after;
    return out;
  }

  @override
  Future<void> commit() async {
    final after = _pending;
    if (after == null) return;
    _pending = null;
    final p = await SharedPreferences.getInstance();
    await p.setInt(await _afterKey(), after);
  }

  Future<Map<String, dynamic>?> _open(List<int> b, SecretKey key) async {
    const head = 4 + 8;
    if (b.length < head + 12 + 16) return null;
    for (var i = 0; i < 4; i++) {
      if (b[i] != _magic[i]) return null;
    }
    // Another key: not for this device (yet).
    if (!_same(_kid, b.sublist(4, head))) return null;
    try {
      final clear = await _aes.decrypt(
          SecretBox(b.sublist(head + 12, b.length - 16),
              nonce: b.sublist(head, head + 12), mac: Mac(b.sublist(b.length - 16))),
          secretKey: key,
          aad: b.sublist(0, head));
      return jsonDecode(utf8.decode(clear)) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }
}
