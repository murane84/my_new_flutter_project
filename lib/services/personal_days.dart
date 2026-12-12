import 'package:flutter/foundation.dart' show ValueNotifier;

import '../utils/prefs_now.dart';
import '../utils/time_utils.dart' show parseServerTime;
import 'account_prefs.dart';

/// The days that are only yours: your birthday (only you see it), the day
/// your bond began (inside Our Space and on its card on Home), and a
/// group's anniversary (in that group's chat).
class PersonalDays {
  PersonalDays._();

  /// Saved as "MM-DD" (no year — Ozily never needs your age). Follows the
  /// account like the other settings.
  static const kBirthday = 'my_birthday_v1';

  static final ValueNotifier<String?> birthday =
      ValueNotifier<String?>(prefsNow?.getString(kBirthday));

  static bool _hooked = false;
  static void _hook() {
    if (_hooked) return;
    _hooked = true;
    AccountPrefs.onRestore(() => birthday.value = prefsNow?.getString(kBirthday));
  }

  static Future<void> setBirthday(int? month, int? day) async {
    _hook();
    final p = await warmPrefsNow();
    if (month == null || day == null) {
      birthday.value = null;
      await p?.remove(kBirthday);
    } else {
      final v = '${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';
      birthday.value = v;
      await p?.setString(kBirthday, v);
    }
    AccountPrefs.touch();
  }

  /// (month, day) of the saved birthday, or null.
  static (int, int)? get birthdayMonthDay {
    _hook();
    // The saved setting is the truth (signing out clears it; a sign-in
    // restores it); the notifier only tells the Profile row to redraw.
    final prefs = prefsNow;
    final v = prefs != null ? prefs.getString(kBirthday) : birthday.value;
    if (v == null || v.length != 5) return null;
    final m = int.tryParse(v.substring(0, 2));
    final d = int.tryParse(v.substring(3));
    if (m == null || d == null) return null;
    return (m, d);
  }

  static bool isMyBirthday([DateTime? now]) {
    final md = birthdayMonthDay;
    return md != null && _sameDay(md.$1, md.$2, now ?? DateTime.now());
  }

  /// Whole years since [since] when today is its anniversary (1 or more),
  /// else null. A 29 February start is kept on 28 February in other years.
  static int? yearsToday(DateTime? since, [DateTime? now]) {
    if (since == null) return null;
    final n = now ?? DateTime.now();
    final s = since.toLocal();
    if (!_sameDay(s.month, s.day, n)) return null;
    final years = n.year - s.year;
    return years >= 1 ? years : null;
  }

  /// [yearsToday] for a server timestamp (an Our Space's close_since, a
  /// group's created_at).
  static int? yearsTodayOf(Object? iso, [DateTime? now]) {
    final s = (iso ?? '').toString();
    if (s.isEmpty) return null;
    try {
      return yearsToday(parseServerTime(s), now);
    } catch (_) {
      return null;
    }
  }

  static bool _sameDay(int month, int day, DateTime n) {
    if (n.month == month && n.day == day) return true;
    // Born / begun on 29 February: celebrated on the 28th in other years.
    final leap = (n.year % 4 == 0 && n.year % 100 != 0) || n.year % 400 == 0;
    return month == 2 && day == 29 && !leap && n.month == 2 && n.day == 28;
  }

  /// Our Space's bond day, by the same rule everywhere (inside Our Space and
  /// on its card on Home): each yearly anniversary of [iso] (close_since),
  /// and its 100th, 500th and 1000th day. Null on any other day.
  static ({int years, int days})? bondDay(Object? iso, [DateTime? now]) {
    final since = DateTime.tryParse((iso ?? '').toString())?.toLocal();
    if (since == null) return null;
    final n = now ?? DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    final start = DateTime(since.year, since.month, since.day);
    final days = today.difference(start).inDays;
    if (days <= 0) return null;
    final yearly = today.year > start.year && _sameDay(start.month, start.day, n);
    final round = days == 100 || days == 500 || days == 1000;
    if (!yearly && !round) return null;
    return (years: yearly ? today.year - start.year : 0, days: days);
  }

  /// The bond day's line on Home — counted from the bond on Ozily (a couple
  /// together ten years who bonded here last year is not "one year together").
  static String? bondLine(Object? iso) {
    final b = bondDay(iso);
    if (b == null) return null;
    return b.years > 0
        ? '💞 ${yearsWord(b.years)} of your bond on Ozily'
        : '💞 ${b.days} days of your bond on Ozily';
  }

  /// Each group's start (conversation created_at), noted as the group list
  /// loads so a group's chat can mark its anniversary.
  static final Map<int, String> groupSince = {};

  static void noteGroups(List<Map<String, dynamic>> groups) {
    for (final g in groups) {
      final id = (g['id'] as num?)?.toInt();
      final c = g['created_at'];
      if (id != null && c != null) groupSince[id] = c.toString();
    }
  }

  /// "🎉 Turns 2 today" on a group's anniversary, else null.
  static String? groupLine(int? id) {
    if (id == null) return null;
    final y = yearsTodayOf(groupSince[id]);
    return y == null ? null : '🎉 Turns ${yearsWord(y)} today';
  }

  static String yearsWord(int y) => y == 1 ? '1 year' : '$y years';
}
