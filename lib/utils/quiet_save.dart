import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:shared_preferences/shared_preferences.dart';

/// Saving a list to the settings the quiet way.
///
/// On Android every settings save rewrites the WHOLE settings file, so a
/// friend list re-saved for every new message (its previews change) wrote
/// tens of KB of everything, again and again. Here a save waits a moment so
/// a burst writes once (packed at writing time, from the newest state), and
/// a text identical to the one last written isn't written at all. Ozily
/// going to the background writes anything waiting at once.
class QuietSave {
  QuietSave._();

  static final Map<String, String> _last = {};
  static final Map<String, String Function()> _waiting = {};
  static final Map<String, Timer> _timers = {};
  static AppLifecycleListener? _life;

  static void put(String key, String Function() encode,
      {Duration wait = const Duration(milliseconds: 1500)}) {
    _life ??= AppLifecycleListener(
        onHide: () => unawaited(flush()),
        onPause: () => unawaited(flush()),
        onDetach: () => unawaited(flush()));
    _waiting[key] = encode;
    _timers[key]?.cancel();
    _timers[key] = Timer(wait, () => unawaited(_write(key)));
  }

  /// Write everything waiting now (going to the background, signing out).
  static Future<void> flush() async {
    for (final k in _waiting.keys.toList()) {
      _timers.remove(k)?.cancel();
      await _write(k);
    }
  }

  /// Signing out: drop everything waiting, unwritten (nothing of the old
  /// account may land after the settings were cleared).
  static void dropAll() {
    for (final t in _timers.values) {
      t.cancel();
    }
    _timers.clear();
    _waiting.clear();
    _last.clear();
  }

  /// Forget a key's last text (it was removed or rewritten elsewhere).
  static void forget(String key) {
    _timers.remove(key)?.cancel();
    _waiting.remove(key);
    _last.remove(key);
  }

  static Future<void> _write(String key) async {
    _timers.remove(key);
    final encode = _waiting.remove(key);
    if (encode == null) return;
    try {
      final text = encode();
      if (_last[key] == text) return; // the same as what's saved
      await (await SharedPreferences.getInstance()).setString(key, text);
      _last[key] = text;
    } catch (_) {}
  }
}
