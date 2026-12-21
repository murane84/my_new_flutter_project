import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show
        TargetPlatform,
        compute,
        defaultTargetPlatform,
        kIsWeb,
        visibleForTesting;
import 'package:path_provider/path_provider.dart';

/// Computers keep Ozily's settings in one file, and every save empties it and
/// writes it again. Closed by force (or a power cut) in the middle of that,
/// the file is left cut short — and from then on NOTHING could read the
/// settings: Ozily stood on its splash for good.
///
/// Before anything reads them, this makes sure the file is whole. A good one is
/// copied aside; a broken one is put away (kept, as `….broken`) and the last
/// good copy takes its place. Chats and My Wallet Diary live in their own
/// files and aren't touched.
class PrefsGuard {
  PrefsGuard._();

  static const _name = 'shared_preferences.json';

  static Future<void> check() async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.windows &&
            defaultTargetPlatform != TargetPlatform.linux)) {
      return; // phones: the system keeps them safely
    }
    try {
      final dir = await getApplicationSupportDirectory()
          .timeout(const Duration(seconds: 3));
      mend(dir);
      // Ozily may stay open for days: the copy keeps up (off the window's
      // thread; one caught in the middle of a save is simply skipped).
      _again ??= Timer.periodic(const Duration(minutes: 10), (_) {
        compute(_copyAt, dir.path).ignore();
      });
    } catch (_) {/* the splash still opens without them */}
  }

  /// Signed out: the copy lets go of that account at once too, and so does a
  /// damaged file set aside.
  static Future<void> renew() async {
    if (_again == null) return; // phones and the web keep no copy
    try {
      final dir = await getApplicationSupportDirectory();
      copyAside(dir);
      final broken = _at(dir, '.broken');
      if (broken.existsSync()) broken.deleteSync();
    } catch (_) {}
  }

  static Timer? _again;

  static bool _copyAt(String path) => copyAside(Directory(path));

  static File _at(Directory dir, String end) =>
      File('${dir.path}${Platform.pathSeparator}$_name$end');

  /// The settings copied aside, if they're whole right now.
  @visibleForTesting
  static bool copyAside(Directory dir) {
    try {
      final bytes = _at(dir, '').readAsBytesSync();
      if (jsonDecode(utf8.decode(bytes)) is! Map) return false;
      // Beside its place first: this copy is never half there itself.
      // (…and really on the disk, not waiting in Windows' memory: a power cut
      // leaves such a file full of zeros.)
      final part = _at(dir, '.part')..writeAsBytesSync(bytes, flush: true);
      part.renameSync(_at(dir, '.good').path);
      return true;
    } catch (_) {
      return false;
    }
  }

  static bool _whole(File f) {
    try {
      return jsonDecode(f.readAsStringSync()) is Map;
    } catch (_) {
      return false;
    }
  }

  /// True when a broken file was put right.
  @visibleForTesting
  static bool mend(Directory dir) {
    File at(String end) => _at(dir, end);
    final f = at(''), good = at('.good');
    if (!f.existsSync()) return false;
    f.readAsBytesSync(); // only held for a moment by something else: not broken
    if (_whole(f)) {
      copyAside(dir);
      return false;
    }
    final broken = at('.broken');
    if (broken.existsSync()) broken.deleteSync();
    f.renameSync(broken.path);
    if (_whole(good)) {
      f.writeAsBytesSync(good.readAsBytesSync(), flush: true);
    }
    return true;
  }
}
