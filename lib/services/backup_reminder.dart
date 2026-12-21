import 'package:shared_preferences/shared_preferences.dart';

import 'auto_backup.dart';
import 'local_backup_service.dart';

/// Why a backup reminder shows.
enum BackupNudge {
  /// Nothing backs this phone's chats up.
  off,

  /// Backup is on, but none has reached the server for a while.
  stale,
}

/// "Your chats live only on this phone": reminds a person with no backup to
/// turn it on — when THEY said it suits them. Ozily's data goes nowhere the
/// person didn't choose (Android's own Google backup is off for it), so this
/// is how nobody loses their chats without having been told.
class BackupReminder {
  BackupReminder._();

  /// A new person has nothing to lose yet.
  static const firstAfter = Duration(days: 2);

  /// Closed without choosing: not again before this.
  static const ifIgnored = Duration(days: 3);
  static const staleAfter = Duration(days: 14);

  /// A backup file they made counts for this long.
  static const fileCounts = Duration(days: 30);

  // (Text values under `aluta_backup_…_<id>`: AccountVault keeps these through
  // a sign-out, so a choice made here stays made.)
  static String _me(SharedPreferences p) => p.getString('my_user_id') ?? 'x';
  static String _atKey(String uid) => 'aluta_backup_remind_at_$uid';
  static String _offKey(String uid) => 'aluta_backup_remind_off_$uid';
  static String _fileKey(String uid) => 'aluta_backup_file_at_$uid';

  static DateTime? _time(SharedPreferences p, String key) =>
      DateTime.tryParse(p.getString(key) ?? '');

  /// The rule itself. [remindAt]: not before this moment.
  static BackupNudge? decide({
    required DateTime now,
    required bool on,
    required bool never,
    DateTime? remindAt,
    DateTime? lastBackup,
    DateTime? lastFile,
  }) {
    if (remindAt == null || now.isBefore(remindAt)) return null;
    if (on) {
      return lastBackup != null && now.difference(lastBackup) >= staleAfter
          ? BackupNudge.stale
          : null;
    }
    if (never) return null;
    if (lastFile != null && now.difference(lastFile) < fileCounts) return null;
    return BackupNudge.off;
  }

  /// What to remind of now, if anything.
  static Future<BackupNudge?> due() async {
    if (!AutoBackup.here) return null;
    try {
      final p = await SharedPreferences.getInstance();
      final uid = _me(p);
      final at = _time(p, _atKey(uid));
      if (at == null) {
        await later(firstAfter);
        return null;
      }
      final now = DateTime.now();
      if (now.isBefore(at)) return null;
      final backup = LocalBackupService.instance;
      final on = await backup.savedRecoveryKey() != null;
      return decide(
        now: now,
        on: on,
        never: p.getString(_offKey(uid)) != null,
        remindAt: at,
        lastBackup: on
            ? await backup.lastBackup() ??
                LocalBackupService.timeOf(await backup.cloudInfo())
            : null,
        lastFile: _time(p, _fileKey(uid)),
      );
    } catch (_) {
      return null; // can't tell: no nagging
    }
  }

  /// Not before [d] from now. (A "Don't remind me" stays as it is.)
  static Future<void> later(Duration d) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(
        _atKey(_me(p)), DateTime.now().add(d).toIso8601String());
  }

  /// The person chose [when]: remind me then (reminders are on again).
  static Future<void> at(DateTime when) async {
    final p = await SharedPreferences.getInstance();
    final uid = _me(p);
    await p.setString(_atKey(uid), when.toIso8601String());
    await p.remove(_offKey(uid));
  }

  /// "Don't remind me" — their choice; Backup & restore stays where it is.
  static Future<void> stop() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_offKey(_me(p)), '1');
  }

  static Future<void> fileMade() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_fileKey(_me(p)), DateTime.now().toIso8601String());
  }
}
