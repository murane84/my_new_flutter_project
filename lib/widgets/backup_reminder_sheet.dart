import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/backup_reminder.dart';
import '../utils/adaptive_sheet.dart';
import '../utils/toast_helper.dart';

/// "When should I remind you?" — the person picks the moment that suits them
/// to turn backup on, or not to be reminded at all.
Future<void> showBackupReminderSheet(BuildContext context) async {
  final now = DateTime.now();
  // At nine in the morning of a day from now.
  DateTime day(int n) => DateTime(now.year, now.month, now.day + n, 9);
  final pick = await showAdaptiveSheet<String>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      Widget row(IconData icon, String label, String value, [String? note]) =>
          ListTile(
            leading: Icon(icon, color: scheme.onSurfaceVariant),
            title: Text(label),
            subtitle: note == null ? null : Text(note),
            onTap: () => Navigator.pop(ctx, value),
          );
      return SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Text('When should I remind you?',
                    style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: scheme.onSurface)),
              ),
              row(Icons.wb_sunny_outlined, 'Tomorrow', 'tomorrow'),
              row(Icons.date_range_rounded, 'In a week', 'week'),
              row(Icons.calendar_month_rounded, 'In a month', 'month'),
              row(Icons.edit_calendar_rounded, 'Pick a day', 'pick'),
              const Divider(height: 12),
              row(
                  Icons.notifications_off_outlined,
                  'Don’t remind me',
                  'never',
                  'Your chats stay only on this phone. You can turn backup on '
                      'any time in Backup & restore.'),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
    },
  );
  if (pick == null) return;
  if (pick == 'never') {
    await BackupReminder.stop();
    if (context.mounted) {
      showToast(context, 'Okay — no more backup reminders');
    }
    return;
  }
  DateTime? when = switch (pick) {
    'tomorrow' => day(1),
    'week' => day(7),
    'month' => day(30),
    _ => null,
  };
  if (when == null) {
    if (!context.mounted) return;
    final d = await showDatePicker(
      context: context,
      initialDate: day(7),
      firstDate: day(1),
      lastDate: day(365),
      helpText: 'Remind me on',
    );
    if (d == null) return;
    when = DateTime(d.year, d.month, d.day, 9);
  }
  await BackupReminder.at(when);
  if (context.mounted) {
    showToast(context,
        'Okay — I’ll remind you on ${DateFormat('EEE, d MMM').format(when)}');
  }
}
