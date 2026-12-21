import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb, visibleForTesting;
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
    } catch (_) {/* the splash still opens without them */}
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
    File at(String end) => File('${dir.path}${Platform.pathSeparator}$_name$end');
    final f = at(''), good = at('.good'), part = at('.part');
    if (!f.existsSync()) return false;
    if (_whole(f)) {
      // Beside its place first: this copy is never half there itself.
      // (…and really on the disk, not waiting in Windows' memory: a power cut
      // leaves such a file full of zeros.)
      part.writeAsBytesSync(f.readAsBytesSync(), flush: true);
      part.renameSync(good.path);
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
