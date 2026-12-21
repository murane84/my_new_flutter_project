import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/prefs_now.dart';
import '../utils/quiet_save.dart';

/// The copy of each Our Space kept on this phone (its diary and comments,
/// moments, playlist, settings…), so the Space opens complete and offline.
///
/// It used to sit in the app's settings as one long text. On Android the
/// whole settings file is loaded at every start and rewritten at every save
/// of ANY setting — so a Space with a long diary made starting, and every
/// little save anywhere in Ozily, heavier. Now each Space is its own file,
/// and like the chats, a save writes only what changed: the parts of the
/// Space that changed (its diary, its moments…) are added to a small log
/// beside it. Reading replays the log; once the log grows long, the Space
/// is written whole again with a new stamp and the log starts over (a log
/// is only replayed onto the file it was started for, so a crash between
/// the two can never bring an older part back).
///
/// Spaces are few, so they're all read into memory when Home starts: the
/// Space page still opens complete on its very first frame ([peek]).
/// The web (no files) keeps the settings, saved quietly ([QuietSave]).
class SpaceCopyStore {
  SpaceCopyStore._();

  static const prefix = 'space_full_';
  static const _logMax = 60;

  static bool get _files => !kIsWeb;
  static Directory? _dir;
  static Future<void>? _ready;
  static AppLifecycleListener? _life;
  static int _gen = 0;

  static final Map<String, Map<String, dynamic>> _mem = {};
  static final Map<String, Map<String, int>> _sig = {};
  static final Map<String, String> _stamp = {};
  static final Map<String, int> _logLines = {};
  static final Map<String, Timer> _timers = {};
  static final Set<String> _waiting = {};
  static final Map<String, Future<void>> _chain = {};
  static final math.Random _rand = math.Random();

  static String _newStamp() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
      '${_rand.nextInt(1 << 30).toRadixString(36)}';

  static File _file(String key) =>
      File('${_dir!.path}${Platform.pathSeparator}$key.json');
  static File _logFile(String key) =>
      File('${_dir!.path}${Platform.pathSeparator}$key.log');

  /// Open the files and read every Space into memory (once; Home calls it
  /// at start). Spaces still in the settings move to files here.
  static Future<void> warm() => _ready ??= _init();

  static Future<void> _init() async {
    try {
      _life ??= AppLifecycleListener(
          onHide: () => unawaited(flush()),
          onPause: () => unawaited(flush()),
          onDetach: () => unawaited(flush()));
    } catch (_) {}
    if (!_files) return;
    try {
      final base = await getApplicationSupportDirectory();
      final d = Directory('${base.path}${Platform.pathSeparator}space_copy');
      await d.create(recursive: true);
      _dir = d;
      await for (final e in d.list()) {
        final name = e.uri.pathSegments.last;
        if (!name.endsWith('.json')) continue;
        final key = name.substring(0, name.length - 5);
        await _load(key);
      }
      await _moveFromSettings();
    } catch (_) {
      _dir = null; // files unavailable: the settings keep working
    }
  }

  static Future<void> _load(String key) async {
    try {
      await _loadNow(key);
    } on FileSystemException {
      // Held by something else for a moment (a virus scan…): once more.
      await Future.delayed(const Duration(milliseconds: 200));
      try {
        await _loadNow(key);
      } catch (_) {
        await _setAside(key);
      }
    } catch (_) {
      await _setAside(key);
    }
  }

  /// A Space's file that can't be read is kept beside it (`….damaged`),
  /// never simply written over. Signing out clears it with the rest.
  static Future<void> _setAside(String key) async {
    for (final x in [_file(key), _logFile(key)]) {
      try {
        final to = File('${x.path}.damaged');
        if (await x.exists() && !await to.exists()) await x.copy(to.path);
      } catch (_) {}
    }
  }

  static Future<void> _loadNow(String key) async {
    final f = _file(key);
    final lf = _logFile(key);
    final raw = await f.exists() ? await f.readAsString() : null;
    final log = await lf.exists() ? await lf.readAsString() : '';
    if (raw == null) return;
    final job = (raw, log);
    final r = raw.length + log.length > 40000
        ? await compute(_loadWithLog, job)
        : _loadWithLog(job);
    _mem[key] = r.data;
    _logLines[key] = r.logLines;
    if (r.stamp != null) {
      _sig[key] = r.sigs;
      _stamp[key] = r.stamp!;
    }
  }

  /// Spaces still in the settings → files (what's already in a file is
  /// newer and stays).
  static Future<void> _moveFromSettings() async {
    final prefs = await SharedPreferences.getInstance();
    for (final k in prefs.getKeys().toList()) {
      if (!k.startsWith(prefix)) continue;
      final raw = prefs.getString(k);
      if (raw != null && !_mem.containsKey(k)) {
        try {
          final m = (jsonDecode(raw) as Map).cast<String, dynamic>();
          _mem[k] = m;
          await _writeWhole(k, m, _gen);
        } catch (_) {
          continue; // keep it in the settings rather than lose it
        }
      }
      await prefs.remove(k);
      QuietSave.forget(k);
    }
  }

  /// The Space's kept copy, now, from memory (null until [warm] has read
  /// it, or none kept). A copy of the map: changing it changes nothing here.
  static Map<String, dynamic>? peek(String key) {
    final m = _mem[key];
    if (m != null) return {...m};
    if (!_files || _dir == null) {
      // The web (or no files): the settings, if already loaded.
      try {
        final raw = prefsNow?.getString(key);
        if (raw != null) return (jsonDecode(raw) as Map).cast<String, dynamic>();
      } catch (_) {}
    }
    return null;
  }

  /// The Space's kept copy (waits for [warm]).
  static Future<Map<String, dynamic>?> read(String key) async {
    await warm();
    await warmPrefsNow();
    return peek(key);
  }

  /// Keep [data] as the Space's copy. Held a moment so a burst of live
  /// updates writes once; only the parts that changed are written.
  static void write(String key, Map<String, dynamic> data) {
    if (_files && _dir == null && _ready != null) {
      // Still opening the files: save once they're open (a save going to
      // the settings now would be dropped as older by the move to files).
      unawaited(warm().then((_) {
        if (_dir != null) {
          write(key, data);
        } else {
          QuietSave.put(key, () => jsonEncode(data));
        }
      }));
      return;
    }
    if (!_files || _dir == null) {
      QuietSave.put(key, () => jsonEncode(data));
      return;
    }
    _mem[key] = data;
    _waiting.add(key);
    _timers[key]?.cancel();
    _timers[key] = Timer(const Duration(milliseconds: 1500), () => _put(key));
  }

  /// Write every waiting save now (going to the background, a backup…).
  static Future<void> flush() async {
    for (final k in _waiting.toList()) {
      _timers.remove(k)?.cancel();
      await _put(k);
    }
  }

  /// Every Space key kept here.
  static Future<List<String>> keys() async {
    await warm();
    return _mem.keys.toList();
  }

  /// A Space from a backup. [keepHere]: a Space already on this phone stays
  /// as it is (it's newer).
  static Future<void> restore(String key, String raw,
      {bool keepHere = false}) async {
    await warm();
    if (keepHere && _mem.containsKey(key)) return;
    try {
      final m = (jsonDecode(raw) as Map).cast<String, dynamic>();
      if (!_files || _dir == null) {
        QuietSave.forget(key);
        await (await SharedPreferences.getInstance()).setString(key, raw);
        return;
      }
      _mem[key] = m;
      await _writeWhole(key, m, _gen);
    } catch (_) {}
  }

  /// Signing out: no Space of this account stays readable here.
  static Future<void> clearAll() async {
    _gen++;
    for (final t in _timers.values) {
      t.cancel();
    }
    _timers.clear();
    _waiting.clear();
    _mem.clear();
    _sig.clear();
    _stamp.clear();
    _logLines.clear();
    final d = _dir;
    if (d == null) return;
    try {
      await for (final e in d.list()) {
        try {
          await e.delete(recursive: true);
        } catch (_) {}
      }
    } catch (_) {}
  }

  // ── Writing ──────────────────────────────────────────────────────────────

  static Future<void> _put(String key) {
    final next = (_chain[key] ?? Future<void>.value())
        .catchError((_) {})
        .then((_) => _putNow(key));
    _chain[key] = next;
    next.whenComplete(() {
      if (identical(_chain[key], next)) _chain.remove(key);
    }).ignore();
    return next;
  }

  static Future<void> _putNow(String key) async {
    _timers.remove(key);
    if (!_waiting.remove(key)) return;
    final data = _mem[key];
    if (data == null || _dir == null) return;
    final gen = _gen;
    try {
      if (!await _appendChanges(key, data, gen)) {
        await _writeWhole(key, data, gen);
      }
    } catch (_) {}
  }

  static Future<bool> _appendChanges(
      String key, Map<String, dynamic> data, int gen) async {
    final sigs = _sig[key];
    final stamp = _stamp[key];
    if (sigs == null || stamp == null) return false;
    if ((_logLines[key] ?? 0) >= _logMax) return false;
    final lines = <String>[];
    final fresh = <String, int>{};
    for (final e in data.entries) {
      final h = spaceFingerprint(e.value);
      if (sigs[e.key] != h) {
        lines.add(jsonEncode({'k': e.key, 'v': e.value}));
        fresh[e.key] = h;
      }
    }
    final gone = [
      for (final k in sigs.keys)
        if (!data.containsKey(k)) k
    ];
    for (final k in gone) {
      lines.add(jsonEncode({'k': k, 'x': 1}));
    }
    if (lines.isEmpty) return true; // nothing changed
    if (lines.length > data.length ~/ 2 + 2) return false; // most of it
    if (gen != _gen) throw StateError('cleared');
    final lf = _logFile(key);
    final fresh0 = (_logLines[key] ?? 0) == 0;
    final head = fresh0 ? '${jsonEncode({'stamp': stamp})}\n' : '';
    await lf.writeAsString('$head${lines.join('\n')}\n',
        mode: fresh0 ? FileMode.write : FileMode.append, flush: true);
    sigs.addAll(fresh);
    for (final k in gone) {
      sigs.remove(k);
    }
    _logLines[key] = (_logLines[key] ?? 0) + lines.length;
    return true;
  }

  static Future<void> _writeWhole(
      String key, Map<String, dynamic> data, int gen) async {
    final stamp = _newStamp();
    final job = (data, stamp);
    final r = data.length > 4 ? await compute(_encodeWhole, job) : _encodeWhole(job);
    if (gen != _gen) throw StateError('cleared');
    _sig.remove(key);
    _stamp.remove(key);
    final f = _file(key);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(r.text, flush: true);
    await tmp.rename(f.path);
    final lf = _logFile(key);
    if (await lf.exists()) await lf.delete();
    _sig[key] = r.sigs;
    _stamp[key] = stamp;
    _logLines[key] = 0;
  }
}

/// A value's fingerprint: every field and value, in any order (the same on
/// every thread of this run).
int spaceFingerprint(Object? v) {
  if (v is Map) {
    var h = 0x2545F491;
    v.forEach((k, x) {
      h = (h + ((k.hashCode * 31) ^ spaceFingerprint(x))) & 0x3fffffff;
    });
    return h;
  }
  if (v is List) {
    var h = 7;
    for (final x in v) {
      h = (h * 31 + spaceFingerprint(x)) & 0x3fffffff;
    }
    return h;
  }
  return v.hashCode & 0x3fffffff;
}

({String text, Map<String, int> sigs}) _encodeWhole(
    (Map<String, dynamic>, String) job) {
  final (data, stamp) = job;
  return (
    text: jsonEncode({'stamp': stamp, 'data': data}),
    sigs: {for (final e in data.entries) e.key: spaceFingerprint(e.value)},
  );
}

({
  Map<String, dynamic> data,
  Map<String, int> sigs,
  int logLines,
  String? stamp
}) _loadWithLog((String, String) job) {
  final (raw, log) = job;
  final obj = (jsonDecode(raw) as Map).cast<String, dynamic>();
  final stamp = obj['stamp']?.toString();
  final data = Map<String, dynamic>.from(
      (obj['data'] as Map?)?.cast<String, dynamic>() ?? const {});
  final lines = const LineSplitter().convert(log);
  var fits = false;
  if (stamp != null && lines.isNotEmpty) {
    try {
      final h = jsonDecode(lines.first);
      fits = h is Map && h['stamp']?.toString() == stamp;
    } catch (_) {}
  }
  var n = 0;
  if (fits) {
    for (final line in lines.skip(1)) {
      if (line.trim().isEmpty) continue;
      n++;
      try {
        final op = jsonDecode(line);
        if (op is! Map) continue;
        final k = op['k']?.toString();
        if (k == null) continue;
        if (op['x'] != null) {
          data.remove(k);
        } else {
          data[k] = op['v'];
        }
      } catch (_) {
        // A line cut short by a crash: the ones before it still count.
      }
    }
  }
  return (
    data: data,
    sigs: {for (final e in data.entries) e.key: spaceFingerprint(e.value)},
    logLines: n,
    stamp: stamp,
  );
}
