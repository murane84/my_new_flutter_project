import 'dart:async';

import 'package:flutter/widgets.dart';

import 'prefs_now.dart';

/// Keeps what's typed in a composer, so closing it (a swipe, a call coming
/// in, the app killed or updated) never loses the words: they're there again
/// next time it opens, until [clear] after a successful send.
///
/// Saved on device only (SharedPreferences, which outlives app updates);
/// signing out clears it with the rest of this account's local data.
/// Chats keep their own drafts (`draft_<chat>`, shown on the Circle tile).
class TextDraft {
  TextDraft(this.key, this.controllers) {
    _restore();
    for (final c in controllers) {
      c.addListener(_changed);
    }
  }

  /// One place: `diary_<space>`, `capsule_<space>`, `feedback`…
  final String key;

  /// The fields kept together (a title and a body…), in order.
  final List<TextEditingController> controllers;

  Timer? _t;

  /// Sent, or handed to the page to send: no more saving from here.
  bool _done = false;

  String _k(int i) => 'compose_draft_${key}_$i';

  /// Whether anything was restored (e.g. to say "Draft restored").
  bool restored = false;

  void _restore() {
    final p = prefsNow;
    if (p == null) return;
    for (var i = 0; i < controllers.length; i++) {
      final c = controllers[i];
      final saved = p.getString(_k(i));
      // Only into an empty field: never over a seed or an edit.
      if (saved != null && saved.isNotEmpty && c.text.isEmpty) {
        c.value = TextEditingValue(
            text: saved,
            selection: TextSelection.collapsed(offset: saved.length));
        restored = true;
      }
    }
  }

  void _changed() {
    if (_done) return;
    _t?.cancel();
    _t = Timer(const Duration(milliseconds: 400), save);
  }

  /// Write now (also called from [dispose]).
  void save() {
    _t?.cancel();
    final p = prefsNow;
    if (p == null) return;
    for (var i = 0; i < controllers.length; i++) {
      final t = controllers[i].text;
      if (t.trim().isEmpty) {
        p.remove(_k(i));
      } else {
        p.setString(_k(i), t);
      }
    }
  }

  /// Sent / saved for real: forget the draft.
  void clear() {
    _t?.cancel();
    _done = true;
    TextDraft.forget(key, controllers.length);
  }

  /// After [clear], a composer that stays open (Feedback) keeps drafting
  /// what's typed next.
  void reopen() => _done = false;

  /// The composer closes with its words and the PAGE sends them: keep the
  /// draft as it is now (so a failed send loses nothing) but stop saving;
  /// the page calls [forget] once the send worked.
  void handOff() {
    save();
    _done = true;
  }

  /// Forget a draft without a live composer (the page saved it later).
  static void forget(String key, [int fields = 2]) {
    final p = prefsNow;
    if (p == null) return;
    for (var i = 0; i < fields; i++) {
      p.remove('compose_draft_${key}_$i');
    }
  }

  /// Call before disposing the controllers: keeps the latest words.
  void dispose({bool keep = true}) {
    for (final c in controllers) {
      c.removeListener(_changed);
    }
    if (keep && !_done) save();
    _t?.cancel();
  }
}
