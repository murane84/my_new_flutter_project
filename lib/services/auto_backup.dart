import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:pochi/pochi.dart' as pochi;
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/prefs_now.dart';
import 'chat_cache_store.dart';
import 'local_backup_service.dart';
import 'media_backup.dart';

/// The server backup, kept up to date by itself: after the chats or My Wallet
/// Diary change, Ozily backs up again — quietly, at most once a day — on a
/// phone where server backup was set up (its recovery key is kept here).
/// The backup is the same end-to-end encrypted one as "Back up now"
/// (LocalBackupService.cloudBackupNow): only the recovery key opens it.
///
/// New chats wait for Wi-Fi (they can be several MB) for up to three days;
/// money doesn't wait. A backup much smaller than the one on the server never
/// replaces it by itself (see [BackupShrunk]).
class AutoBackup {
  AutoBackup._();

  static const _oldDirtyKey = 'aluta_auto_backup_dirty'; // before 1.0.46
  static const _every = Duration(hours: 24);
  static const _wifiWait = Duration(days: 3);

  static bool _watching = false;
  static bool _watchingMoney = false;
  static bool _busy = false;
  static int? _revision;
  static Timer? _timer;

  /// Whose chats are already marked as changed (saves a write per message).
  static String? _chatsMarkedFor;

  /// Phones only: the server keeps one backup, and a computer (whose chats
  /// may be fewer) mustn't replace the phone's. The diary itself reaches the
  /// computer by sync.
  static bool get here =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static String _me(SharedPreferences? p) => p?.getString('my_user_id') ?? 'x';
  static String _moneyKey(String uid) => 'aluta_auto_backup_money_$uid';
  static String _chatsKey(String uid) => 'aluta_auto_backup_chats_$uid';

  /// Watches the chats from now on — from Home, whether My Wallet Diary is
  /// ever opened or not.
  static void start() {
    if (!_watching) {
      _watching = true;
      if (here) ChatCacheStore.onSaved = _chatSaved;
    }
    _later(const Duration(seconds: 20)); // a change from before, not yet backed up
  }

  /// My Wallet Diary is opening: its money is watched too.
  static void watchMoney() {
    if (!_watchingMoney) {
      _watchingMoney = true;
      _revision = pochi.store.revision;
      pochi.store.addListener(_changed);
    }
    start();
  }

  // Money changed (not just the look: the revision moves only then).
  static Future<void> _changed() async {
    final r = pochi.store.revision;
    if (r == _revision) return;
    _revision = r;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(_moneyKey(_me(p)), true);
    } catch (_) {}
    _later(const Duration(seconds: 45)); // after the typing has settled
  }

  // A chat's changes are on disk.
  static void _chatSaved() {
    MediaBackup.instance.soon(); // its voice notes, photos…
    final uid = _me(prefsNow);
    if (_chatsMarkedFor == uid) return;
    _chatsMarkedFor = uid;
    unawaited(() async {
      try {
        final p = await SharedPreferences.getInstance();
        await p.setBool(_chatsKey(uid), true);
      } catch (_) {}
    }());
    if (_timer?.isActive != true) _later(const Duration(minutes: 2));
  }

  static void _later(Duration d) {
    _timer?.cancel();
    _timer = Timer(d, _run);
  }

  /// On Wi-Fi / a cable (not someone's data bundle).
  static Future<bool> _freeNetwork() async {
    final now = await Connectivity().checkConnectivity();
    return now.contains(ConnectivityResult.wifi) ||
        now.contains(ConnectivityResult.ethernet);
  }

  static Future<void> _run() async {
    if (_busy || !here) return;
    _busy = true;
    try {
      final p = await SharedPreferences.getInstance();
      final uid = _me(p);
      final money =
          p.getBool(_moneyKey(uid)) == true || p.getBool(_oldDirtyKey) == true;
      final chats = p.getBool(_chatsKey(uid)) == true;
      if (!money && !chats) return;
      final backup = LocalBackupService.instance;
      if (await backup.savedRecoveryKey() == null) return; // not set up here
      final last = await backup.lastBackup() ??
          LocalBackupService.timeOf(await backup.cloudInfo());
      final now = DateTime.now();
      if (last != null && now.isBefore(last.add(_every))) {
        // Once a day: come back when the day is up.
        _later(last.add(_every).difference(now) + const Duration(minutes: 1));
        return;
      }
      if (!money &&
          last != null &&
          now.isBefore(last.add(_wifiWait)) &&
          !await _freeNetwork()) {
        _later(const Duration(hours: 1));
        return;
      }
      // Cleared first: what changes while it's being made counts next time.
      _chatsMarkedFor = null;
      await p.setBool(_moneyKey(uid), false);
      await p.setBool(_chatsKey(uid), false);
      await p.remove(_oldDirtyKey);
      try {
        await backup.cloudBackupNow(auto: true);
      } catch (_) {
        if (money) await p.setBool(_moneyKey(uid), true);
        if (chats) await p.setBool(_chatsKey(uid), true);
        rethrow;
      }
    } on BackupShrunk {
      // The chats may still be coming back here (just signed in): look again
      // later. If it stays so, the backup reminder tells them.
      _later(const Duration(hours: 6));
    } on BackupTakenOver {
      // Another phone makes this account's backup now: this one keeps out of
      // its way (Backup & restore says so).
      _later(_every);
    } on BackupTooLarge {
      _later(_every); // trying every hour wouldn't make it smaller
    } catch (_) {
      // Offline or the server busy: try again in an hour.
      _later(const Duration(hours: 1));
    } finally {
      _busy = false;
    }
  }

  /// For My Wallet Diary's settings: server backup set up on this device,
  /// and when the server copy was last made (by hand or by itself).
  static Future<({bool on, DateTime? last})> state() async {
    final backup = LocalBackupService.instance;
    final on = await backup.savedRecoveryKey() != null;
    if (!on) return (on: false, last: null);
    final here = await backup.lastBackup();
    final server = LocalBackupService.timeOf(await backup.cloudInfo());
    if (here == null || (server != null && server.isAfter(here))) {
      return (on: true, last: server);
    }
    return (on: true, last: here);
  }
}
