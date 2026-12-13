import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../utils/prefs_now.dart';
import 'account_prefs.dart';
import 'perf_mode.dart';

/// How Ozily opens. The full, animated opening plays on the first open of
/// the day; every other open that day is a quick half-second fade, so the
/// app never feels slow. Which full opening plays is drawn at random (never
/// the same twice in a row) unless the person picked a favourite.
enum SplashStyle { heartbeat, unfurl, drop, bloom, equaliser }

extension SplashStyleInfo on SplashStyle {
  String get label => switch (this) {
        SplashStyle.heartbeat => 'Heartbeat',
        SplashStyle.unfurl => 'Ribbon unfurl',
        SplashStyle.drop => 'The drop writes the name',
        SplashStyle.bloom => 'The red dot blooms',
        SplashStyle.equaliser => 'The dots dance',
      };

  String get blurb => switch (this) {
        SplashStyle.heartbeat =>
          'The logo beats twice and bursts, then turns into place',
        SplashStyle.unfurl => 'The logo rises like a flame, the letters hop up',
        SplashStyle.drop =>
          'A red drop writes the letters and lands on the i',
        SplashStyle.bloom => 'A red dot opens into a glow around the logo',
        SplashStyle.equaliser =>
          'The logo\u2019s three dots dance like an equaliser, then settle',
      };
}

/// What this open shows: the full opening in [style], or the quick fade.
class SplashPlan {
  const SplashPlan.full(this.style) : quick = false;
  const SplashPlan.quick()
      : quick = true,
        style = SplashStyle.heartbeat;
  final bool quick;
  final SplashStyle style;
}

class SplashPrefs {
  SplashPrefs._();

  static const _kChoice = 'splash_choice_v1'; // surprise | quick | <style>
  static const _kDay = 'splash_full_day'; // the day the full one last played
  static const _kLast = 'splash_last_style';

  /// 'surprise' (default), 'quick', or a [SplashStyle] name.
  static final ValueNotifier<String> choice =
      ValueNotifier<String>(prefsNow?.getString(_kChoice) ?? 'surprise');

  /// Picking an opening shows it on the next open, even if today's full
  /// one already played.
  static void setChoice(String v) {
    _hook();
    choice.value = v;
    if (v != 'quick') prefsNow?.remove(_kDay);
    // Saved even if settings were still loading, and it follows the account
    // (kept through updates, sign-out and a new phone).
    warmPrefsNow().then((p) async {
      await p?.setString(_kChoice, v);
      AccountPrefs.touch();
    });
  }

  static bool _hooked = false;

  /// The account's copy arrived (after sign-in): its opening choice wins.
  static void _hook() {
    if (_hooked) return;
    _hooked = true;
    AccountPrefs.onRestore(() {
      final v = prefsNow?.getString(_kChoice);
      if (v != null) choice.value = v;
    });
  }

  // What the day marker was before [pick] spent today's full opening, so
  // [giveBack] can return it (an open that skipped the opening for a call).
  static String? _dayBefore;
  static bool _spent = false;

  /// This open didn't really show the full opening (it went straight to a
  /// call): the next open still gets it.
  static void giveBack() {
    if (!_spent) return;
    _spent = false;
    final p = prefsNow;
    if (p == null) return;
    final d = _dayBefore;
    if (d == null) {
      p.remove(_kDay);
    } else {
      p.setString(_kDay, d);
    }
  }

  static String _today() {
    final n = DateTime.now();
    return '${n.year}-${n.month}-${n.day}';
  }

  /// Decide (and remember) what this open shows. [reduceMotion]: the phone
  /// asks for less motion → always the quick fade.
  static SplashPlan pick({required bool reduceMotion}) {
    _hook();
    // A second pick (the settings arrived late) starts clean.
    _spent = false;
    final p = prefsNow;
    final c = p?.getString(_kChoice) ?? 'surprise';
    if (reduceMotion || c == 'quick') return const SplashPlan.quick();
    // A phone that struggles keeps to the quick opening — unless a style
    // was chosen on purpose.
    if (c == 'surprise' && PerfMode.savedLight) return const SplashPlan.quick();
    final today = _today();
    if (p != null && p.getString(_kDay) == today) {
      return const SplashPlan.quick();
    }
    SplashStyle style;
    final fav = SplashStyle.values.where((s) => s.name == c);
    if (fav.isNotEmpty) {
      style = fav.first;
    } else {
      final last = p?.getString(_kLast);
      final pool =
          SplashStyle.values.where((s) => s.name != last).toList();
      style = pool[math.Random().nextInt(pool.length)];
    }
    _dayBefore = p?.getString(_kDay);
    _spent = true;
    p?.setString(_kDay, today);
    p?.setString(_kLast, style.name);
    return SplashPlan.full(style);
  }
}
