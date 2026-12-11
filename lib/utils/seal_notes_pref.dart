import 'package:flutter/foundation.dart' show ValueNotifier;

import '../e2ee/seal_verify.dart';
import '../services/account_prefs.dart';
import 'prefs_now.dart';

/// Whether the "… changed devices — the security code changed" notes show
/// in chats: all of them (a switch on the security-code page, and "Don't
/// show these" on a note), or one note hidden in one chat. Both follow the
/// account (kept through updates, sign-out and a new phone — see
/// [AccountPrefs]); the code check itself always lists every change.
class SealNotesPref {
  SealNotesPref._() {
    AccountPrefs.onRestore(() {
      _synced = false; // the account copy just came in: read it again
      showing;
    });
  }
  static final SealNotesPref instance = SealNotesPref._();

  static const kShow = 'seal_change_notes_v1';
  // One list for every chat ("<friend id>|<change>"), so it can follow the
  // account like the other settings.
  static const kHidden = 'seal_change_hidden_v1';

  /// Show the notes in chats (on by default).
  late final ValueNotifier<bool> show =
      ValueNotifier<bool>(prefsNow?.getBool(kShow) ?? true);
  bool _synced = false;

  /// [show], read again from the saved setting whenever it's asked before
  /// settings had loaded (or after the account copy arrived).
  bool get showing {
    if (!_synced && prefsNow != null) {
      _synced = true;
      show.value = prefsNow!.getBool(kShow) ?? true;
    }
    return show.value;
  }

  Future<void> setShow(bool on) async {
    _synced = true;
    show.value = on;
    final p = await warmPrefsNow();
    await p?.setBool(kShow, on);
    AccountPrefs.touch();
  }

  static String _id(int friendId, SealCodeChange c) =>
      '$friendId|${c.at.toUtc().millisecondsSinceEpoch}-${c.mine ? 'm' : 't'}';

  bool hidden(int friendId, SealCodeChange c) =>
      (prefsNow?.getStringList(kHidden) ?? const <String>[])
          .contains(_id(friendId, c));

  Future<void> hide(int friendId, SealCodeChange c) async {
    final p = await warmPrefsNow();
    if (p == null) return;
    final list = List<String>.of(p.getStringList(kHidden) ?? const []);
    final id = _id(friendId, c);
    if (list.contains(id)) return;
    list.add(id);
    // the newest 200 are plenty (codes rarely change)
    while (list.length > 200) {
      list.removeAt(0);
    }
    await p.setStringList(kHidden, list);
    AccountPrefs.touch();
  }
}
