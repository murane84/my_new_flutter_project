import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:shared_preferences/shared_preferences.dart';

import '../e2ee/seal_directory.dart';
import '../e2ee/seal_keystore.dart';
import '../e2ee/seal_messenger.dart';
import '../e2ee/seal_space.dart';
import '../screens/token_helper.dart';
import '../utils/app_config.dart';
import '../utils/net.dart' as http;
import 'account_vault.dart';
import 'media_backup.dart';
import 'media_backup_keys.dart';
import 'space_copy_store.dart';
import '../utils/quiet_save.dart';
import 'chat_cache_store.dart';
import 'package:pochi/pochi.dart' as pochi;
import 'wallet_vault.dart';
import '../e2ee/seal_ingress.dart';

/// An automatic backup that would replace a much bigger one: this phone
/// probably doesn't have everything (just signed in, chats cleared). Only
/// "Back up now", by hand, may do that.
class BackupShrunk implements Exception {
  const BackupShrunk();
}

/// More than the server keeps for one person.
class BackupTooLarge implements Exception {
  const BackupTooLarge();
  @override
  String toString() => 'Your backup is too big for the server (max 25 MB) — '
      'make a backup file below instead';
}

/// The backup on the server was made with another recovery key (another
/// phone's). Replacing it is the person's choice, never made by itself: that
/// phone's key would then open nothing.
class BackupTakenOver implements Exception {
  const BackupTakenOver();
}

/// Lock a backup and pack it for sending, off the drawing thread (it can be
/// several MB): its size, and the request's body.
Future<(int, String)> _lockForSending(
    (List<int>, List<int>, String, bool) job) async {
  final (plain, key, kid, replace) = job;
  final blob = await LocalBackupService.instance.lockForCloud(plain, key);
  return (
    blob.length,
    jsonEncode({'blob': base64Encode(blob), 'kid': kid, 'replace': replace})
  );
}

/// Encrypted, device-held backup of the app's LOCAL data.
///
/// The server stores almost nothing long-term (delivered chats are purged), so
/// this is how a user carries their history to a new device or recovers after a
/// reinstall — without the server holding it. The backup is a single text file:
/// a JSON envelope wrapping AES-256-GCM ciphertext, with the key derived from
/// the user's own passphrase (PBKDF2-HMAC-SHA256). Only someone with the
/// passphrase can read it — not the server, not us.
class LocalBackupService {
  LocalBackupService._();
  static final LocalBackupService instance = LocalBackupService._();

  static const String _magic = 'ALUTABAK1';

  /// The SharedPreferences keys that hold cached user content worth carrying.
  bool _isBackupKey(String k) =>
      k.startsWith('chat_cache_') ||
      k.startsWith('space_full_') ||
      // 🔒 Which groups were sealed (never written to in the clear again).
      k.startsWith('aluta_group_sealed_') ||
      k == 'cached_friends_v1' ||
      k == 'cached_groups_v1' ||
      k == 'cached_spaces_v1' ||
      // 💰 My Wallet Diary's money, one key per account ('aluta_pochi_<id>.v1').
      // Its drafts and screen positions are left out on purpose.
      (k.startsWith('aluta_pochi_') &&
          (k.endsWith('.v1') || k.endsWith('.v1.rescue')));

  /// Produce the encrypted backup as a UTF-8 string (write it to a .alutabak
  /// file and let the user save/share it). Throws if [passphrase] is empty.
  /// The shortest passphrase accepted: the file now carries the keys to
  /// your encrypted chats, so it must hold up to guessing.
  static const int minPassphrase = 8;

  /// What signing out keeps (locked, see AccountVault): the backup's
  /// contents without My Wallet Diary (WalletVault keeps that), plus the
  /// words not sent yet and the music you were in the middle of.
  bool _isVaultKey(String k) =>
      (_isBackupKey(k) && !k.startsWith('aluta_pochi_')) ||
      k.startsWith('draft_') ||
      k.startsWith('compose_draft_') ||
      k.startsWith('music_') ||
      k == 'track_resume_pos_v1' ||
      k == 'web_music_last_v1';

  /// For AccountVault: the same contents as a backup (see [_payload]).
  Future<List<int>> vaultPayload() => _payload(pick: _isVaultKey);

  /// For AccountVault: put a kept copy back after signing in again. What's
  /// already on this device wins (chats are joined, nothing overwritten).
  Future<int> applyVault(List<int> clear) => _apply(clear, keepHere: true);

  /// The backup's contents (before locking): the cached chats / Our Space
  /// and, 🔒, the encrypted chats' own memory and keys.
  Future<List<int>> _payload({bool Function(String)? pick}) async {
    await QuietSave.flush(); // the newest friend / group / space lists
    final prefs = await SharedPreferences.getInstance();
    final data = <String, Object>{};
    // Accounts with a Wallet Diary here (any of its settings keys).
    final walletPrefixes = <String>{};
    final me = await SealIngress.myUid();
    if (me != null) walletPrefixes.add(WalletVault.prefixOf(me));
    for (final k in prefs.getKeys()) {
      final m = RegExp(r'^(aluta_pochi_[^.]+)\.').firstMatch(k);
      if (m != null) walletPrefixes.add(m.group(1)!);
    }
    for (final k in prefs.getKeys()) {
      // (The chats live in their own files now: added just below.)
      if (k.startsWith(ChatCacheStore.prefix)) continue;
      // (The Wallet Diary's money comes through Coin Diary: below.)
      if (WalletVault.moneyPartOf(k) != null) continue;
      if ((pick ?? _isBackupKey)(k)) {
        final v = prefs.get(k); // text, or a flag (sealed groups), or a
        // setting (music: shuffle, repeat…)
        if (v is String || v is bool || v is int || v is double) {
          data[k] = v!;
        } else if (v is List<String>) {
          data[k] = v;
        }
      }
    }
    // The chats, from their files (every waiting save written first), as
    // the same text they always had in a backup.
    await ChatCacheStore.flush();
    for (final k in await ChatCacheStore.keys(ChatCacheStore.prefix)) {
      if (!(pick ?? _isBackupKey)(k)) continue;
      final list = await ChatCacheStore.read(k);
      if (list != null) data[k] = jsonEncode(list);
    }
    // 💰 Each account's Wallet Diary money, through Coin Diary (it may live
    // in its own file), under the same names as always — older builds
    // restore these backups as before.
    final dir = await WalletVault.diaryDir();
    for (final prefix in walletPrefixes) {
      if (!(pick ?? _isBackupKey)('$prefix.v1')) continue;
      try {
        final parts = await pochi.Pochi.readStored(prefix, diaryDir: dir);
        for (final e in parts.entries) {
          data['$prefix.${e.key}'] = e.value;
        }
      } catch (_) {}
    }
    // Our Spaces, from their own files (waiting saves written first).
    await SpaceCopyStore.flush();
    for (final k in await SpaceCopyStore.keys()) {
      if (!(pick ?? _isBackupKey)(k)) continue;
      final m = await SpaceCopyStore.read(k);
      if (m != null) data[k] = jsonEncode(m);
    }
    // 🔒 The encrypted chats' own memory: the opened 1:1 texts (with their
    // photos' / files' keys) and the Our Space / group keys — so a reinstall
    // reads everything again, not just the cached copy.
    Map<String, dynamic>? seal;
    try {
      seal = {
        'plain': await SealMessenger.instance.exportPlain(),
        'scopes': await SealSpace.instance.exportKeys(),
      };
    } catch (_) {/* keys not set up here: the chats still go */}
    return utf8.encode(jsonEncode({
      'magic': _magic,
      'created_at': DateTime.now().toIso8601String(),
      'count': data.length,
      'data': data,
      'seal': ?seal,
    }));
  }

  /// What an earlier sign-out locked away on this phone goes in too: its
  /// chats and money are opened first. False: something is still locked.
  Future<bool> _openKept() async {
    final me = await SealIngress.myUid();
    if (me == null) return true;
    try {
      if (await AccountVault.locked(me)) await AccountVault.restore(me);
      // (An open diary holds its money in memory: never changed under it.)
      if (await WalletVault.locked(me) &&
          !pochi.Pochi.isOpenFor(WalletVault.prefixOf(me))) {
        await WalletVault.restore(me);
      }
    } catch (_) {}
    return !await AccountVault.locked(me) && !await WalletVault.locked(me);
  }

  Future<String> createBackup(String passphrase) async {
    if (passphrase.trim().length < minPassphrase) {
      throw Exception('Passphrase too short');
    }
    await _openKept();
    final plain = await _payload();
    final salt = _randomBytes(16);
    final nonce = _randomBytes(12);
    final key = await _deriveKey(passphrase, salt);
    final algo = AesGcm.with256bits();
    final box = await algo.encrypt(plain, secretKey: key, nonce: nonce);
    return jsonEncode({
      'v': 1,
      'app': 'aluta',
      'salt': base64Encode(salt),
      'nonce': base64Encode(nonce),
      'mac': base64Encode(box.mac.bytes),
      'ct': base64Encode(box.cipherText),
    });
  }

  /// Decrypt [content] with [passphrase] and merge it back into local storage.
  /// Returns how many entries were restored. Throws on a wrong passphrase or a
  /// corrupt / foreign file.
  Future<int> restoreBackup(String content, String passphrase) async {
    Map<String, dynamic> env;
    try {
      env = jsonDecode(content) as Map<String, dynamic>;
    } catch (_) {
      throw Exception('Not a valid backup file');
    }
    if (env['app'] != 'aluta' || env['ct'] == null) {
      throw Exception('Not an Ozily backup file');
    }
    final salt = base64Decode(env['salt'] as String);
    final nonce = base64Decode(env['nonce'] as String);
    final mac = Mac(base64Decode(env['mac'] as String));
    final ct = base64Decode(env['ct'] as String);
    final key = await _deriveKey(passphrase, salt);
    final algo = AesGcm.with256bits();
    List<int> clear;
    try {
      clear = await algo.decrypt(
        SecretBox(ct, nonce: nonce, mac: mac),
        secretKey: key,
      );
    } catch (_) {
      throw Exception('Wrong passphrase or corrupted file');
    }
    return _apply(clear);
  }

  /// Put a backup's contents back on this device. Returns how many items.
  Future<int> _apply(List<int> clear, {bool keepHere = false}) async {
    final obj = jsonDecode(utf8.decode(clear)) as Map<String, dynamic>;
    if (obj['magic'] != _magic) {
      throw Exception('Not an Ozily backup');
    }
    final data = (obj['data'] as Map).cast<String, dynamic>();
    final prefs = await SharedPreferences.getInstance();
    var n = 0;
    // 💰 Wallet Diary money (aluta_pochi_<id>.v1 / .v1.rescue, in old and
    // new backups alike): gathered per account and put back through Coin
    // Diary, wherever it keeps the money now.
    final money = <String, Map<String, String>>{};
    for (final e in data.entries) {
      final part = WalletVault.moneyPartOf(e.key);
      if (part == null) continue;
      (money[part.$1] ??= {})[part.$2] = e.value.toString();
    }
    if (money.isNotEmpty && !keepHere) {
      final dir = await WalletVault.diaryDir();
      for (final e in money.entries) {
        try {
          await pochi.Pochi.restoreStored(e.key, e.value, diaryDir: dir);
          n += e.value.length;
        } catch (_) {}
      }
    }
    for (final e in data.entries) {
      if (WalletVault.moneyPartOf(e.key) != null) continue; // done above
      if (keepHere &&
          !e.key.startsWith('chat_cache_') &&
          prefs.containsKey(e.key)) {
        continue; // newer here
      }
      final v = e.value;
      // A quiet save waiting for this key (or remembering its last text)
      // must not undo or skip what's put back here.
      QuietSave.forget(e.key);
      if (e.key.startsWith('aluta_group_sealed_')) {
        await prefs.setBool(e.key, v == true || v == 'true');
      } else if (v is bool) {
        await prefs.setBool(e.key, v);
      } else if (v is int) {
        await prefs.setInt(e.key, v);
      } else if (v is double) {
        await prefs.setDouble(e.key, v);
      } else if (v is List) {
        await prefs.setStringList(e.key, [for (final x in v) '$x']);
      } else if (e.key.startsWith(SpaceCopyStore.prefix)) {
        // Our Space: into its own file (one already here, newer, stays
        // when putting a kept copy back).
        await SpaceCopyStore.restore(e.key, e.value.toString(),
            keepHere: keepHere);
      } else if (e.key.startsWith('chat_cache_')) {
        // A chat already on this phone keeps what's newer here: the backup
        // only adds what's missing (restoring never loses messages).
        await ChatCacheStore.putRaw(e.key, e.value.toString());
      } else {
        await prefs.setString(e.key, e.value.toString());
      }
      n++;
    }
    // 🔒 Filed under THIS install's keys (a reinstall made new ones).
    final seal = obj['seal'];
    if (seal is Map) {
      try {
        final owner = SealDirectory.ownerOf(await getToken());
        if (owner != null) await SealKeyStore.instance.ensure(owner);
        final p = seal['plain'];
        if (p is Map) {
          n += await SealMessenger.instance
              .importPlain(p.cast<String, dynamic>());
        }
        final s = seal['scopes'];
        if (s is Map) {
          await SealSpace.instance.importKeys(s.cast<String, dynamic>());
        }
      } catch (_) {/* the chats' cached copy is back either way */}
    }
    return n;
  }

  // ── 🔒 Backup on the server, locked with a recovery key ───────────────
  //
  // The same contents as the file, locked on this device with a key derived
  // from a random 256-bit RECOVERY KEY (shown once; the person keeps it).
  // The server stores only the locked bytes and can't open them — there is
  // no short PIN to guess. This device keeps the recovery key (secure
  // storage) so later backups go up without asking again.

  static final List<int> _cloudMagic = ascii.encode('ACB1');
  static final List<int> _cloudInfo = utf8.encode('AlutaCloudBackup v1');

  SealStorage get _secure => SealKeyStore.platformStorage();
  /// Per signed-in person (another account on this phone never sees it).
  Future<String> _slot() async => slotFor(
      (await SharedPreferences.getInstance()).getString('my_user_id') ?? 'x');

  static String slotFor(String uid) => 'aluta_cloud_backup_key_$uid';

  /// A new recovery key: 32 random bytes.
  List<int> newRecoveryKey() => _randomBytes(32);

  /// "a1b2-c3d4-…" — 64 hex characters in groups of four.
  static String formatRecoveryKey(List<int> key) {
    final hex = key.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return [
      for (var i = 0; i < hex.length; i += 4) hex.substring(i, i + 4)
    ].join('-');
  }

  /// Read a typed / pasted recovery key (spaces, dashes, case ignored).
  static List<int>? parseRecoveryKey(String text) {
    final hex = text.toLowerCase().replaceAll(RegExp(r'[^0-9a-f]'), '');
    if (hex.length != 64) return null;
    return [
      for (var i = 0; i < 64; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)
    ];
  }

  Future<SecretKey> _cloudKey(List<int> recovery) => Hkdf(
          hmac: Hmac.sha256(), outputLength: 32)
      .deriveKey(secretKey: SecretKey(recovery), info: _cloudInfo, nonce: const []);

  /// Lock [plain] for the server: "ACB1" ‖ nonce(12) ‖ ciphertext ‖ tag(16).
  Future<List<int>> lockForCloud(List<int> plain, List<int> recovery) async {
    final nonce = _randomBytes(12);
    final box = await AesGcm.with256bits().encrypt(plain,
        secretKey: await _cloudKey(recovery), nonce: nonce, aad: _cloudMagic);
    return [..._cloudMagic, ...nonce, ...box.cipherText, ...box.mac.bytes];
  }

  /// Open a locked server backup; throws on a wrong key / damaged backup.
  Future<List<int>> openFromCloud(List<int> blob, List<int> recovery) async {
    if (blob.length < 4 + 12 + 16 ||
        String.fromCharCodes(blob.sublist(0, 4)) != 'ACB1') {
      throw Exception('Not an Ozily backup');
    }
    final nonce = blob.sublist(4, 16);
    final ct = blob.sublist(16, blob.length - 16);
    final mac = Mac(blob.sublist(blob.length - 16));
    try {
      return await AesGcm.with256bits().decrypt(
          SecretBox(ct, nonce: nonce, mac: mac),
          secretKey: await _cloudKey(recovery),
          aad: _cloudMagic);
    } catch (_) {
      throw Exception('That recovery key doesn’t open this backup');
    }
  }

  /// The recovery key this device keeps (null: server backup not set up
  /// here).
  Future<List<int>?> savedRecoveryKey() async {
    final v = await _secure.read(await _slot());
    return v == null ? null : parseRecoveryKey(v);
  }

  Future<void> _saveRecoveryKey(List<int> key) async =>
      _secure.write(await _slot(), formatRecoveryKey(key));

  Future<void> forgetRecoveryKey() async => _secure.delete(await _slot());

  Future<Map<String, String>?> _auth() async {
    final t = await getToken();
    return t == null
        ? null
        : {'Authorization': 'Bearer $t', 'Content-Type': 'application/json'};
  }

  /// {exists, size, updated_at} of the server copy, or null when unknown.
  Future<Map<String, dynamic>?> cloudInfo() async {
    final h = await _auth();
    if (h == null) return null;
    try {
      final r = await http.get(
          Uri.parse('${await AppConfig.baseUrl}/e2ee/backup/info'),
          headers: h);
      if (r.statusCode != 200) return null;
      return jsonDecode(r.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// When the server copy was made, from [cloudInfo].
  static DateTime? timeOf(Map<String, dynamic>? info) =>
      DateTime.tryParse('${info?['updated_at'] ?? ''}')?.toLocal();

  static String _okAtKey(SharedPreferences p) =>
      'aluta_backup_ok_at_${p.getString('my_user_id') ?? 'x'}';

  /// When this phone last put a backup on the server (null: not known here).
  Future<DateTime?> lastBackup() async {
    final p = await SharedPreferences.getInstance();
    return DateTime.tryParse(p.getString(_okAtKey(p)) ?? '');
  }

  /// The most the server keeps (MAX_BYTES in e2ee_backup.py).
  static const int maxCloudBytes = 25 * 1024 * 1024;

  /// Would a backup of [size] throw away most of one of [had] bytes?
  static bool shrinks(int size, int had) =>
      had > 64 * 1024 && size < had ~/ 2;

  /// The mark of a recovery key the server keeps with a backup (it can't be
  /// turned back into the key).
  static Future<String> keyMark(List<int> recovery) async =>
      (await MediaBackupKeys.from(recovery)).tag;

  /// Was the server's backup ([info]) locked with [key]? One from an app
  /// before marks: the last one was this phone's own, or its key is tried on
  /// it (once: the next backup carries the mark).
  Future<bool> madeWith(Map<String, dynamic> info, List<int> key) async {
    if (info['exists'] != true) return true;
    final kid = info['kid'];
    if (kid is String) return kid == await keyMark(key);
    final at = timeOf(info), mine = await lastBackup();
    if (at != null &&
        mine != null &&
        !at.isAfter(mine.add(const Duration(minutes: 10)))) {
      return true;
    }
    final h = await _auth();
    if (h == null) throw Exception('Not signed in');
    final r = await http.get(
        Uri.parse('${await AppConfig.baseUrl}/e2ee/backup'), headers: h);
    if (r.statusCode == 404) return true;
    if (r.statusCode != 200) throw Exception('Couldn’t reach the server');
    try {
      await openFromCloud(
          base64Decode(
              (jsonDecode(r.body) as Map<String, dynamic>)['blob'] as String),
          key);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Back up to the server now with [recovery] (or the key this device
  /// keeps), and keep that key here for next time. Throws on failure.
  /// [auto]: made by itself — never in place of a much bigger one.
  /// [replace]: the person said to put it in place of another phone's
  /// (else [BackupTakenOver]); a new [recovery] key always does.
  Future<void> cloudBackupNow(
      {List<int>? recovery, bool auto = false, bool replace = false}) async {
    final key = recovery ?? await savedRecoveryKey();
    if (key == null) throw Exception('Set up server backup first');
    final h = await _auth();
    if (h == null) throw Exception('Not signed in');
    final prefs = await SharedPreferences.getInstance();
    final okAt = _okAtKey(prefs); // whose backup this is
    final over = replace || recovery != null;
    var had = 0;
    if (!over) {
      // Asked first: offline, nothing is gathered and locked for nothing.
      final info = await cloudInfo();
      if (info == null) throw Exception('Couldn’t reach the server');
      if (!await madeWith(info, key)) throw const BackupTakenOver();
      had = (info['size'] as num?)?.toInt() ?? 0;
    }
    // By itself, never in place of a backup that may hold more.
    if (!await _openKept() && auto) throw const BackupShrunk();
    final (size, body) = await compute(
        _lockForSending, (await _payload(), key, await keyMark(key), over));
    if (auto && shrinks(size, had)) throw const BackupShrunk();
    if (size > maxCloudBytes) throw const BackupTooLarge(); // not sent in vain
    final r = await http.put(
        Uri.parse('${await AppConfig.baseUrl}/e2ee/backup'),
        headers: h,
        body: body);
    if (r.statusCode == 413) throw const BackupTooLarge();
    if (r.statusCode == 409) throw const BackupTakenOver();
    if (r.statusCode != 200) throw Exception('Couldn’t reach the server');
    await _saveRecoveryKey(key);
    await prefs.setString(okAt, DateTime.now().toIso8601String());
    // What another key locked can't be opened with this one.
    if (over) await _tellMedia(MediaBackup.instance.newKey);
  }

  /// Restore from the server copy with [recovery]. Returns items restored.
  Future<int> cloudRestore(List<int> recovery) async {
    final h = await _auth();
    if (h == null) throw Exception('Not signed in');
    final r = await http.get(
        Uri.parse('${await AppConfig.baseUrl}/e2ee/backup'), headers: h);
    if (r.statusCode == 404) throw Exception('No backup on the server');
    if (r.statusCode != 200) throw Exception('Couldn’t reach the server');
    final blob = base64Decode(
        (jsonDecode(r.body) as Map<String, dynamic>)['blob'] as String);
    final n = await _apply(await openFromCloud(blob, recovery));
    await _saveRecoveryKey(recovery); // later backups from this device
    await _tellMedia(MediaBackup.instance.restored); // voice notes, photos…
    return n;
  }

  /// Remove the server copy (its voice notes, photos… too) and this device's recovery key. Throws when the
  /// server didn't delete it: nothing is said to be gone that isn't.
  Future<void> cloudDelete() async {
    final h = await _auth();
    if (h == null) throw Exception('Not signed in');
    final r = await http.delete(
        Uri.parse('${await AppConfig.baseUrl}/e2ee/backup'),
        headers: h);
    if (r.statusCode != 200) throw Exception('Couldn’t reach the server');
    await forgetRecoveryKey();
    final p = await SharedPreferences.getInstance();
    await p.remove(_okAtKey(p));
    await _tellMedia(MediaBackup.instance.turnedOff);
  }

  /// The chats' part is done by now: trouble with the media's (it tries again
  /// by itself) must not be shown as if the backup or restore had failed.
  static Future<void> _tellMedia(Future<void> Function() what) async {
    try {
      await what();
    } catch (_) {}
  }

  Future<SecretKey> _deriveKey(String pass, List<int> salt) async {
    final kdf = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: 120000,
      bits: 256,
    );
    return kdf.deriveKeyFromPassword(
        password: utf8.decode(utf8.encode(pass)), nonce: salt);
  }

  List<int> _randomBytes(int n) {
    final r = Random.secure();
    return List<int>.generate(n, (_) => r.nextInt(256));
  }
}
