import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:pochi/pochi.dart' as pochi;
import 'package:shared_preferences/shared_preferences.dart';

import '../screens/token_helper.dart';
import '../utils/app_config.dart';
import '../utils/net.dart' as http;
import 'local_backup_service.dart';

/// My Wallet Diary kept the same on the account's devices, through
/// Aluta's server (routers/wallet_sync.py).
///
/// Each change is sealed here with AES-GCM, under a key derived from the
/// account's backup recovery key — so it runs on a device where server
/// backup is set up (or that got the key when linked by QR). The server
/// keeps sealed bytes only; without the recovery key nobody, Aluta
/// included, can read them.
class AlutaWalletSync implements pochi.WalletSyncHost {
  AlutaWalletSync();

  static final _magic = ascii.encode('AWS1');
  static final _info = utf8.encode('aluta-wallet-sync-v1');
  static final _aes = AesGcm.with256bits();

  List<int>? _keyFor;
  SecretKey? _key;

  Future<SecretKey?> _secret() async {
    final recovery = await LocalBackupService.instance.savedRecoveryKey();
    if (recovery == null) return null;
    if (_key != null && _same(_keyFor, recovery)) return _key;
    _key = await Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
        secretKey: SecretKey(recovery),
        nonce: utf8.encode('aluta-sync'),
        info: _info);
    _keyFor = recovery;
    return _key;
  }

  static bool _same(List<int>? a, List<int> b) {
    if (a == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<Map<String, String>?> _auth() async {
    final t = await getToken();
    return t == null
        ? null
        : {'Authorization': 'Bearer $t', 'Content-Type': 'application/json'};
  }

  static Future<String> _uid() async =>
      (await SharedPreferences.getInstance()).getString('my_user_id') ?? 'x';

  /// This device, as the server tells the account's devices apart.
  static Future<String> _device() async {
    final p = await SharedPreferences.getInstance();
    var d = p.getString('aluta_wallet_sync_device');
    if (d == null) {
      final r = Random.secure();
      d = List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      await p.setString('aluta_wallet_sync_device', d);
    }
    return d;
  }

  static Future<String> _afterKey() async => 'aluta_wallet_sync_after_${await _uid()}';

  @override
  Future<bool> ready() async =>
      await getToken() != null && await _secret() != null;

  @override
  Future<void> push(Map<String, dynamic> change, {required bool full}) async {
    final key = await _secret();
    final h = await _auth();
    if (key == null || h == null) throw Exception('Not ready');
    final box = await _aes.encrypt(utf8.encode(jsonEncode(change)),
        secretKey: key, aad: _magic);
    final blob = [..._magic, ...box.nonce, ...box.cipherText, ...box.mac.bytes];
    final r = await http.post(
        Uri.parse('${await AppConfig.baseUrl}/pochi/sync'),
        headers: h,
        body: jsonEncode(
            {'device': await _device(), 'full': full, 'blob': base64Encode(blob)}));
    if (r.statusCode != 200) throw Exception('Sync refused (${r.statusCode})');
  }

  @override
  Future<List<Map<String, dynamic>>> pull() async {
    final key = await _secret();
    final h = await _auth();
    if (key == null || h == null) return const [];
    final p = await SharedPreferences.getInstance();
    final afterKey = await _afterKey();
    var after = p.getInt(afterKey) ?? 0;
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
        final opened = await _open(base64Decode('${e['blob']}'), key);
        // Sealed with another key (a recovery key set up again elsewhere):
        // not for this device.
        if (opened != null) out.add(opened);
      }
      after = (j['last'] as num?)?.toInt() ?? after;
      if (j['more'] != true) break;
    }
    await p.setInt(afterKey, after);
    return out;
  }

  static Future<Map<String, dynamic>?> _open(List<int> b, SecretKey key) async {
    if (b.length < 4 + 12 + 16) return null;
    for (var i = 0; i < 4; i++) {
      if (b[i] != _magic[i]) return null;
    }
    try {
      final clear = await _aes.decrypt(
          SecretBox(b.sublist(16, b.length - 16),
              nonce: b.sublist(4, 16), mac: Mac(b.sublist(b.length - 16))),
          secretKey: key,
          aad: _magic);
      return jsonDecode(utf8.decode(clear)) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }
}
