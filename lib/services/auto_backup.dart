import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:pochi/pochi.dart' as pochi;
import 'package:shared_preferences/shared_preferences.dart';

import 'local_backup_service.dart';

/// The server backup, kept up to date by itself: after My Wallet Diary
/// changes, Aluta backs up again — quietly, at most once a day — on a
/// device where server backup was set up (its recovery key is kept here).
/// The backup is the same end-to-end encrypted one as "Back up now"
/// (LocalBackupService.cloudBackupNow): only the recovery key opens it.
class AutoBackup {
  AutoBackup._();

  static const _atKey = 'aluta_auto_backup_at';
  static const _dirtyKey = 'aluta_auto_backup_dirty';
  static const _every = Duration(hours: 24);

  static bool _watching = false;
  static bool _busy = false;
  static int? _revision;
  static Timer? _timer;

  /// Watches My Wallet Diary from now on (once per app run).
  static void start() {
    if (_watching) {
      _later(const Duration(seconds: 20));
      return;
    }
    _watching = true;
    _revision = pochi.store.revision;
    pochi.store.addListener(_changed);
    _later(const Duration(seconds: 20)); // a change from before, not yet backed up
  }

  // Money changed (not just the look: the revision moves only then).
  static Future<void> _changed() async {
    final r = pochi.store.revision;
    if (r == _revision) return;
    _revision = r;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(_dirtyKey, true);
    } catch (_) {}
    _later(const Duration(seconds: 45)); // after the typing has settled
  }

  static void _later(Duration d) {
    _timer?.cancel();
    _timer = Timer(d, _run);
  }

  static Future<void> _run() async {
    if (_busy) return;
    _busy = true;
    try {
      final p = await SharedPreferences.getInstance();
      if (p.getBool(_dirtyKey) != true) return;
      final last = DateTime.tryParse(p.getString(_atKey) ?? '');
      if (last != null) {
        final next = last.add(_every);
        if (DateTime.now().isBefore(next)) {
          // Once a day: come back when the day is up.
          _later(next.difference(DateTime.now()) + const Duration(minutes: 1));
          return;
        }
      }
      // Phones only: the server keeps one backup, and a computer (whose
      // chats may be fewer) mustn't replace the phone's. The diary itself
      // reaches the computer by sync.
      if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
      final backup = LocalBackupService.instance;
      if (await backup.savedRecoveryKey() == null) return; // not set up here
      await backup.cloudBackupNow();
      await p.setString(_atKey, DateTime.now().toIso8601String());
      await p.setBool(_dirtyKey, false);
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
    DateTime? last;
    try {
      final p = await SharedPreferences.getInstance();
      last = DateTime.tryParse(p.getString(_atKey) ?? '');
    } catch (_) {}
    final info = on ? await backup.cloudInfo() : null;
    final server = DateTime.tryParse('${info?['updated_at'] ?? ''}')?.toLocal();
    if (server != null && (last == null || server.isAfter(last))) last = server;
    return (on: on, last: last);
  }
}
