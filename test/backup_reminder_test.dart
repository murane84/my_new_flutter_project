// "Your chats live only on this phone": when a reminder may show.
import 'package:aluta/services/backup_reminder.dart';
import 'package:aluta/services/local_backup_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 12, 21, 15);
  BackupNudge? ask({
    bool on = false,
    bool never = false,
    DateTime? at,
    DateTime? last,
    DateTime? file,
  }) =>
      BackupReminder.decide(
          now: now,
          on: on,
          never: never,
          remindAt: at ?? now.subtract(const Duration(hours: 1)),
          lastBackup: last,
          lastFile: file);

  test('no backup: reminded once the chosen moment comes, never before', () {
    expect(ask(), BackupNudge.off);
    expect(ask(at: now.add(const Duration(minutes: 1))), isNull);
  });

  test('"Don’t remind me" is kept', () => expect(ask(never: true), isNull));

  test('a backup file made lately counts', () {
    expect(ask(file: now.subtract(const Duration(days: 5))), isNull);
    expect(ask(file: now.subtract(const Duration(days: 31))), BackupNudge.off);
  });

  test('a half-empty phone never replaces a good backup by itself', () {
    const mb = 1024 * 1024;
    expect(LocalBackupService.shrinks(mb, 5 * mb), isTrue);
    expect(LocalBackupService.shrinks(4 * mb, 5 * mb), isFalse);
    expect(LocalBackupService.shrinks(100, 0), isFalse, reason: 'the first one');
  });

  test('backup on: only told when it hasn’t worked for two weeks', () {
    expect(ask(on: true, last: now.subtract(const Duration(days: 2))), isNull);
    expect(ask(on: true), isNull, reason: 'unknown isn’t a reason to nag');
    expect(ask(on: true, never: true, last: now.subtract(const Duration(days: 20))),
        BackupNudge.stale);
  });
}
