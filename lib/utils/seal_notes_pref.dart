import 'package:flutter/foundation.dart' show ValueNotifier;

import '../e2ee/seal_verify.dart';
import 'prefs_now.dart';

/// Whether the "… changed devices — the security code changed" notes show
/// in chats: all of them (a switch on the security-code page, and "Don't
/// show these" on a note), or one note hidden in one chat. Kept on this
/// device only; the code check itself always shows every change.
class SealNotesPref {
  SealNotesPref._();
  static final SealNotesPref instance = SealNotesPref._();

  static const _kShow = 'seal_change_notes_v1';
  static String _kHidden(int friendId) => 'seal_change_hidden_$friendId';

  /// Show the notes in chats (on by default). Read again from the saved
  /// setting whenever it's asked before settings had loaded.
  late final ValueNotifier<bool> show =
      ValueNotifier<bool>(prefsNow?.getBool(_kShow) ?? true);
  bool _synced = false;

  bool get showing {
    if (!_synced && prefsNow != null) {
      _synced = true;
      show.value = prefsNow!.getBool(_kShow) ?? true;
    }
    return show.value;
  }

  Future<void> setShow(bool on) async {
    _synced = true;
    show.value = on;
    final p = await warmPrefsNow();
    await p?.setBool(_kShow, on);
  }

  static String _id(SealCodeChange c) =>
      '${c.at.toUtc().millisecondsSinceEpoch}-${c.mine ? 'm' : 't'}';

  bool hidden(int friendId, SealCodeChange c) =>
      (prefsNow?.getStringList(_kHidden(friendId)) ?? const <String>[])
          .contains(_id(c));

  Future<void> hide(int friendId, SealCodeChange c) async {
    final p = await warmPrefsNow();
    if (p == null) return;
    final list = List<String>.of(p.getStringList(_kHidden(friendId)) ?? const []);
    final id = _id(c);
    if (list.contains(id)) return;
    list.add(id);
    // the newest 50 are plenty (codes rarely change)
    while (list.length > 50) {
      list.removeAt(0);
    }
    await p.setStringList(_kHidden(friendId), list);
  }
}
