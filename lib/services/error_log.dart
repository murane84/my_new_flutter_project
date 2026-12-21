import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Computers: what goes wrong is written to `errors.log` beside Ozily's
/// settings. A released Ozily shows nothing when a part of it fails (see
/// main), so "it just stopped answering" left no trace at all.
///
/// The file stays on this computer: nothing sends it. Small, too: each
/// problem once per run, and a full file starts again.
class ErrorLog {
  ErrorLog._();

  static const _name = 'errors.log';
  static const _full = 200 * 1024;
  static const _perRun = 60;

  static final Set<String> _seen = {};
  static Future<void> _last = Future.value();

  static void start() {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.windows &&
            defaultTargetPlatform != TargetPlatform.linux)) {
      return;
    }
    final before = FlutterError.onError;
    FlutterError.onError = (d) {
      note(d.exception, d.stack, d.context?.toString() ?? '');
      before?.call(d);
    };
    final other = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (e, s) {
      note(e, s, 'in the background');
      return other?.call(e, s) ?? false;
    };
  }

  static void note(Object error, StackTrace? stack, String where) {
    try {
      final top = '$stack'.split('\n').take(14).join('\n');
      final what = '$error';
      final text = what.length > 600 ? what.substring(0, 600) : what;
      // The same problem on every frame is one problem.
      if (_seen.length >= _perRun || !_seen.add('$text\n$top')) return;
      final line = '${DateTime.now().toIso8601String()}  $where\n$text\n$top\n\n';
      _last = _last.then((_) => _add(line)).catchError((_) {});
    } catch (_) {/* never a problem of its own */}
  }

  static Future<void> _add(String line) async {
    final dir = await getApplicationSupportDirectory();
    final f = File('${dir.path}${Platform.pathSeparator}$_name');
    final full = await f.exists() && await f.length() > _full;
    await f.writeAsString(line,
        mode: full ? FileMode.write : FileMode.append, flush: true);
  }
}
