import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The chats kept on this device (often the only copy: delivered messages
/// leave the server).
///
/// They used to live in the app's settings (SharedPreferences) as one long
/// text per chat. On Android every setting is loaded together when Ozily
/// starts and every save sends the whole chat across, so a few long chats
/// made starting and chatting heavy. Now each chat is its own file:
///  - reading a long chat is unpacked off the drawing thread;
///  - a save is held for a moment so a burst of changes writes once, then
///    packed off the drawing thread and written safely (a new file, then
///    swapped in, so a crash mid-write never loses the chat);
///  - the newest messages of every chat are kept in a small index, so the
///    chat list's previews don't unpack whole chats.
///  - like the address book, only what CHANGED is written: each save adds the
///    new, changed or removed messages to a small log next to the chat
///    (`<key>.log`), instead of re-packing and rewriting the whole history
///    (up to 3000 messages) for one tick. Reading a chat replays its log;
///    once the log grows long the chat is written whole again and the log
///    starts over.
/// Keys stay as before (`chat_cache_<me>_<friend>` / `…_g<conversation>`).
/// The first time, chats still in the settings move to files by themselves.
/// On the web (no files) the settings are kept.
class ChatCacheStore {
  ChatCacheStore._();

  static const prefix = 'chat_cache_';

  /// Told after a chat's changes are safely on disk (the automatic backup).
  static void Function()? onSaved;

  /// How many of a chat's newest messages the preview index keeps.
  static const _tailSize = 40;

  /// Long chats are unpacked / packed off the drawing thread.
  static const _bigText = 40000;

  static bool get _files => !kIsWeb;
  static Directory? _dir;
  static Future<void>? _ready;

  /// Chats recently read or written (newest last), a few at a time.
  static final Map<String, List<Map<String, dynamic>>> _mem = {};
  static const _memMax = 4;

  /// Saves waiting for their moment (newest content per chat).
  static final Map<String, List<Map<String, dynamic>>> _waiting = {};
  static final Map<String, Timer> _timers = {};

  /// Who waits for a chat's save to be on disk (see [write]).
  static final Map<String, List<Completer<void>>> _onDisk = {};

  /// Ozily going to the background writes every waiting save at once (a
  /// phone may close it there).
  static AppLifecycleListener? _life;

  /// Bumped when everything is cleared (signing out): a write already on
  /// its way then lands nowhere, so no chat comes back after a sign-out.
  static int _gen = 0;

  /// What's on disk per chat: each message's fingerprint (see [_sigOf]), so
  /// a save can tell what changed. Unknown → the next save writes it whole.
  static final Map<String, Map<String, int>> _sig = {};

  /// How many changes a chat's log holds (written whole again past [_logMax]).
  static final Map<String, int> _logLines = {};
  static const _logMax = 400;

  /// One save per chat at a time (log lines never interleave).
  static final Map<String, Future<void>> _chain = {};

  /// Each whole save of a chat gets a new stamp, written inside the chat
  /// file and as the first line of its log. A log is only ever replayed onto
  /// the chat file it was started for: if the phone dies between a whole
  /// save and clearing the old log, the old log's stamp no longer matches
  /// and it's simply ignored (it can never bring back an older tick or
  /// reaction over the newer chat file).
  static final Map<String, String> _stamp = {};
  static final math.Random _rand = math.Random();
  static String _newStamp() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
      '${_rand.nextInt(1 << 30).toRadixString(36)}';

  /// Each chat's newest messages (for the list's previews).
  static Map<String, List<Map<String, dynamic>>> _tails = {};
  static Timer? _tailsTimer;

  static Future<void> ready() => _ready ??= _init();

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
      final d = Directory('${base.path}${Platform.pathSeparator}chat_cache');
      await d.create(recursive: true);
      _dir = d;
      final tf = _tailsFile;
      if (tf != null && await tf.exists()) {
        try {
          _tails = await compute(_decodeTails, await tf.readAsString());
        } catch (_) {}
      }
      await _moveFromSettings();
    } catch (_) {
      _dir = null; // files unavailable: the settings keep working
    }
  }

  static File? _file(String key) =>
      _dir == null ? null : File('${_dir!.path}${Platform.pathSeparator}$key.json');
  static File? _logFile(String key) =>
      _dir == null ? null : File('${_dir!.path}${Platform.pathSeparator}$key.log');
  static File? get _tailsFile =>
      _dir == null ? null : File('${_dir!.path}${Platform.pathSeparator}_tails.json');

  /// Chats still in the settings → files (raw text as it is: no unpacking).
  static Future<void> _moveFromSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final keys = [
      for (final k in prefs.getKeys())
        if (k.startsWith(prefix)) k
    ];
    for (final k in keys) {
      final raw = prefs.getString(k);
      if (raw == null) {
        await prefs.remove(k);
        continue;
      }
      final f = _file(k)!;
      var text = raw;
      if (await f.exists()) {
        // Both here (rare): keep every message of both.
        text = mergeRaw(await f.readAsString(), raw);
      }
      await _writeText(f, text);
      await prefs.remove(k); // only once the file is safely written
    }
  }

  // ── Reading ──────────────────────────────────────────────────────────────

  /// A chat's messages (newest first, as saved), or null if none here.
  static Future<List<Map<String, dynamic>>?> read(String key) async {
    await ready();
    // A copy of the list (its messages shared): a caller adding to it
    // (a message still sending) never changes the kept copy.
    final hot = _waiting[key] ?? _mem[key];
    if (hot != null) return List.of(hot);
    String? raw;
    String? log;
    final f = _file(key);
    if (f != null) {
      try {
        (raw, log) = await _texts(key, f);
      } on FormatException {
        await _setAside(key, f); // not text any more
        return null;
      } catch (_) {
        // Held by something else for a moment (a virus scan…): once more.
        // Still held → the next save reads it first, so what's in it is
        // never written over (see [_withUnread]).
        await Future.delayed(const Duration(milliseconds: 200));
        try {
          (raw, log) = await _texts(key, f);
        } catch (_) {
          _unread.add(key);
          return null;
        }
      }
      _unread.remove(key);
    }
    if (raw != null || log != null) {
      // The chat file plus its log of changes, put together (and each
      // message's fingerprint taken) off the drawing thread when long.
      final job = (raw ?? '[]', log ?? '');
      try {
        final r = (raw ?? '').length + (log ?? '').length > _bigText
            ? await compute(_loadWithLog, job)
            : _loadWithLog(job);
        // A chat file from before stamps (or the settings): its next save
        // is whole, which gives it one.
        if (r.stamp != null) {
          _sig[key] = r.sigs;
          _stamp[key] = r.stamp!;
        } else {
          _sig.remove(key);
          _stamp.remove(key);
        }
        _logLines[key] = r.logLines;
        _remember(key, r.list);
        _tails[key] ??= _tailOf(r.list);
        return List.of(r.list);
      } catch (_) {
        if (f != null) await _setAside(key, f);
        return null;
      }
    }
    // The web, or a chat that couldn't move to a file yet.
    raw ??= (await SharedPreferences.getInstance()).getString(key);
    if (raw == null || raw.isEmpty) return null;
    final list = await _decode(raw);
    if (list == null) return null;
    _remember(key, list);
    _tails[key] ??= _tailOf(list);
    return List.of(list);
  }

  /// Chats whose file was there but couldn't be opened this run.
  static final Set<String> _unread = {};

  static Future<(String?, String?)> _texts(String key, File f) async {
    final lf = _logFile(key);
    return (
      await f.exists() ? _text(await f.readAsBytes()) : null,
      lf != null && await lf.exists()
          ? _text(await lf.readAsBytes(), log: true)
          : null,
    );
  }

  // Decoded here, so "not text" (damaged) and "can't be opened" (held by
  // something else) are told apart. A log's bad line only loses itself.
  static String _text(List<int> b, {bool log = false}) =>
      utf8.decode(b, allowMalformed: log);

  /// A damaged chat file is kept beside the chat (`….damaged`), never
  /// written over by the next save. Signing out clears it with the rest.
  static Future<void> _setAside(String key, File f) async {
    for (final x in [f, _logFile(key)]) {
      try {
        if (x == null || !await x.exists()) continue;
        final to = File('${x.path}.damaged');
        if (await to.exists()) continue; // the first one has the most in it
        await x.copy(to.path);
      } catch (_) {}
    }
  }

  /// [list] with what its unopened file holds. Throws while that file still
  /// can't be opened: not saved, rather than its messages lost.
  static Future<List<Map<String, dynamic>>> _withUnread(
      String key, File f, List<Map<String, dynamic>> list) async {
    if (!_unread.contains(key)) return list;
    var out = list;
    try {
      final (raw, log) = await _texts(key, f);
      if (raw != null) {
        final kept = _loadWithLog((raw, log ?? '')).list;
        out = await _decode(mergeRaw(jsonEncode(list), jsonEncode(kept))) ??
            list;
      }
    } on FileSystemException {
      rethrow;
    } catch (_) {
      await _setAside(key, f);
    }
    _unread.remove(key);
    return out;
  }

  /// What's already in memory for a chat, right now, without waiting: the
  /// whole chat if it's open / recently read, else its newest messages from
  /// the preview index (up to [_tailSize]); null if neither. For a chat's
  /// first frame — the rest follows from [read].
  static List<Map<String, dynamic>>? peekNewest(String key) {
    final hot = _waiting[key] ?? _mem[key];
    if (hot != null) return List.of(hot);
    final t = _tails[key];
    return t == null ? null : List.of(t);
  }

  /// A chat's newest messages (up to [_tailSize]) — enough for a preview,
  /// without unpacking the whole chat when the index has it.
  static Future<List<Map<String, dynamic>>?> newest(String key) async {
    await ready();
    final hot = _waiting[key] ?? _mem[key];
    if (hot != null) return _tailOf(hot);
    final t = _tails[key];
    if (t != null) return t;
    final full = await read(key);
    if (full == null) return null;
    _saveTailsSoon();
    return _tails[key];
  }

  /// Does this chat's kept text contain [needle] at all? A quick look
  /// (no unpacking) before reading a whole chat for one thing.
  static Future<bool> mentions(String key, String needle) async {
    await ready();
    final hot = _waiting[key] ?? _mem[key];
    if (hot != null) return true; // already unpacked: let the caller look
    try {
      final f = _file(key);
      final lf = _logFile(key);
      if (lf != null && await lf.exists() &&
          (await lf.readAsString()).contains(needle)) {
        return true;
      }
      if (f != null && await f.exists()) {
        return (await f.readAsString()).contains(needle);
      }
      final raw = (await SharedPreferences.getInstance()).getString(key);
      return raw != null && raw.contains(needle);
    } catch (_) {
      return true;
    }
  }

  /// Every chat key here starting with [start] (e.g. `chat_cache_<me>_`).
  static Future<List<String>> keys(String start) async {
    await ready();
    final out = <String>{};
    final d = _dir;
    if (d != null) {
      try {
        await for (final e in d.list()) {
          final name = e.uri.pathSegments.last;
          if (!name.endsWith('.json') || name.startsWith('_')) continue;
          final k = name.substring(0, name.length - 5);
          if (k.startsWith(start)) out.add(k);
        }
      } catch (_) {}
    }
    final prefs = await SharedPreferences.getInstance();
    for (final k in prefs.getKeys()) {
      if (k.startsWith(start)) out.add(k);
    }
    for (final k in _waiting.keys) {
      if (k.startsWith(start)) out.add(k);
    }
    return out.toList();
  }

  // ── Writing ──────────────────────────────────────────────────────────────

  /// Keep [list] as the chat's copy. Held a moment so a burst of changes
  /// writes once; [flush] writes at once. The future completes once this
  /// copy is safely on disk — wait for it before telling the server it may
  /// let go of these messages.
  static Future<void> write(String key, List<Map<String, dynamic>> list) {
    _waiting[key] = list;
    _remember(key, list);
    _tails[key] = _tailOf(list);
    _timers[key]?.cancel();
    _timers[key] = Timer(const Duration(milliseconds: 600), () => _put(key));
    final c = Completer<void>();
    (_onDisk[key] ??= []).add(c);
    return c.future;
  }

  /// Put a chat's raw text back (a backup / a locked copy), joined with
  /// what's here (nothing here is lost).
  static Future<void> putRaw(String key, String raw) async {
    final here = await read(key);
    final list = await _decode(here == null
        ? raw
        : mergeRaw(jsonEncode(here), raw));
    if (list == null) return;
    unawaited(write(key, list).catchError((_) {}));
    await flush();
  }

  /// Write every waiting save now (before a backup, signing out…).
  static Future<void> flush() async {
    final keys = _waiting.keys.toList();
    for (final k in keys) {
      _timers.remove(k)?.cancel();
      await _put(k);
    }
    await _saveTails();
  }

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
    var list = _waiting.remove(key);
    _timers.remove(key);
    final waiting = _onDisk.remove(key) ?? const [];
    if (list == null) {
      for (final c in waiting) {
        if (!c.isCompleted) c.complete();
      }
      return;
    }
    var ok = false;
    final gen = _gen;
    try {
      await ready();
      final f = _file(key);
      if (f != null && _unread.contains(key)) {
        final mine = list;
        list = await _withUnread(key, f, mine);
        if (gen != _gen) throw StateError('cleared');
        if (!identical(list, mine) && !_waiting.containsKey(key)) {
          _remember(key, list);
          _tails[key] = _tailOf(list);
        }
      }
      if (f != null && await _appendChanges(key, list, gen)) {
        ok = true; // only the changes, added to the log
      } else if (f != null) {
        // Whole: the first save of a chat this run, or its log grew long.
        final stamp = _newStamp();
        final r = list.length > 200
            ? await compute(_encodeWithSigs, (list, stamp))
            : _encodeWithSigs((list, stamp));
        if (gen != _gen) throw StateError('cleared');
        // Until the old log is gone its stamp no longer matches the new
        // chat file, so a crash right here can't replay it.
        _sig.remove(key);
        _stamp.remove(key);
        await _writeText(f, r.text);
        final lf = _logFile(key);
        if (lf != null && await lf.exists()) await lf.delete();
        _sig[key] = r.sigs;
        _stamp[key] = stamp;
        _logLines[key] = 0;
        onSaved?.call();
      } else {
        final text = list.length > 200
            ? await compute(jsonEncode, list)
            : jsonEncode(list);
        if (gen != _gen) throw StateError('cleared');
        await (await SharedPreferences.getInstance()).setString(key, text);
      }
      ok = true;
    } catch (_) {}
    for (final c in waiting) {
      if (c.isCompleted) continue;
      // Not written: the waiting side hears it, so it doesn't act as if
      // the chat were safely kept.
      ok ? c.complete() : c.completeError(StateError('not saved'));
    }
    _saveTailsSoon();
  }

  /// Add only what changed since the last save to the chat's log. False
  /// when the chat should be written whole instead (fingerprints unknown,
  /// the log is long, or most of the chat changed).
  static Future<bool> _appendChanges(
      String key, List<Map<String, dynamic>> list, int gen) async {
    final sigs = _sig[key];
    final stamp = _stamp[key];
    final lf = _logFile(key);
    if (sigs == null || stamp == null || lf == null) return false;
    if ((_logLines[key] ?? 0) >= _logMax) return false;
    final lines = <String>[];
    final fresh = <String, int>{};
    final seen = <String>{};
    for (final m in list) {
      final id = '${m['id']}';
      seen.add(id);
      final h = _sigOf(m);
      if (sigs[id] != h) {
        lines.add(jsonEncode({'u': m}));
        fresh[id] = h;
        if (lines.length > list.length ~/ 2 + 20) return false;
      }
    }
    final gone = [
      for (final id in sigs.keys)
        if (!seen.contains(id)) id
    ];
    for (final id in gone) {
      lines.add(jsonEncode({'d': id}));
    }
    if (lines.isEmpty) return true; // nothing changed
    if (gen != _gen) throw StateError('cleared');
    // A new log starts with the stamp of the chat file it belongs to — and
    // replaces any leftover log that doesn't belong to it (nothing in such
    // a log was counted, so nothing is lost).
    final fresh0 = (_logLines[key] ?? 0) == 0;
    final head = fresh0 ? '${jsonEncode({'stamp': stamp})}\n' : '';
    await lf.writeAsString('$head${lines.join('\n')}\n',
        mode: fresh0 ? FileMode.write : FileMode.append, flush: true);
    sigs.addAll(fresh);
    for (final id in gone) {
      sigs.remove(id);
    }
    _logLines[key] = (_logLines[key] ?? 0) + lines.length;
    onSaved?.call();
    return true;
  }

  /// A new file, then swapped in: a crash mid-write leaves the old copy.
  static Future<void> _writeText(File f, String text) async {
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    await tmp.rename(f.path);
  }

  static void _saveTailsSoon() {
    if (_dir == null) return;
    _tailsTimer?.cancel();
    _tailsTimer = Timer(const Duration(seconds: 2), _saveTails);
  }

  static Future<void> _saveTails() async {
    _tailsTimer?.cancel();
    _tailsTimer = null;
    final f = _tailsFile;
    if (f == null) return;
    try {
      final copy = Map<String, List<Map<String, dynamic>>>.of(_tails);
      await _writeText(f, await compute(jsonEncode, copy));
    } catch (_) {}
  }

  // ── Forgetting ───────────────────────────────────────────────────────────

  static Future<void> remove(String key) async {
    _timers.remove(key)?.cancel();
    _waiting.remove(key);
    for (final c in _onDisk.remove(key) ?? const <Completer<void>>[]) {
      if (!c.isCompleted) c.completeError(StateError('removed'));
    }
    _mem.remove(key);
    _tails.remove(key);
    _sig.remove(key);
    _stamp.remove(key);
    _logLines.remove(key);
    try {
      final f = _file(key);
      if (f != null && await f.exists()) await f.delete();
      final lf = _logFile(key);
      if (lf != null && await lf.exists()) await lf.delete();
      await (await SharedPreferences.getInstance()).remove(key);
    } catch (_) {}
    _saveTailsSoon();
  }

  /// Signing out: no chat of this account stays readable here (a locked
  /// copy is kept by AccountVault first).
  static Future<void> clearAll() async {
    _gen++;
    for (final t in _timers.values) {
      t.cancel();
    }
    _timers.clear();
    _waiting.clear();
    for (final l in _onDisk.values) {
      for (final c in l) {
        if (!c.isCompleted) c.completeError(StateError('cleared'));
      }
    }
    _onDisk.clear();
    _mem.clear();
    _sig.clear();
    _stamp.clear();
    _logLines.clear();
    _unread.clear();
    _tails = {};
    _tailsTimer?.cancel();
    await ready();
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

  // ── Helpers ──────────────────────────────────────────────────────────────

  static void _remember(String key, List<Map<String, dynamic>> list) {
    _mem.remove(key);
    _mem[key] = list;
    while (_mem.length > _memMax) {
      _mem.remove(_mem.keys.first);
    }
  }

  // Newest first, as chats are saved.
  static List<Map<String, dynamic>> _tailOf(List<Map<String, dynamic>> l) =>
      l.length <= _tailSize ? List.of(l) : l.sublist(0, _tailSize);

  static Future<List<Map<String, dynamic>>?> _decode(String raw) async {
    try {
      return raw.length > _bigText
          ? await compute(_decodeList, raw)
          : _decodeList(raw);
    } catch (_) {
      return null;
    }
  }

  /// [mine], unless it's only the shell of a message and [theirs] is whole:
  /// the server empties a delivered voice note / video, and a phone set up
  /// later can't open what was sent before it. Opening a chat there BEFORE
  /// restoring must not cost what the backup holds.
  static Map<String, dynamic> _fuller(
      Map<String, dynamic> mine, Map<String, dynamic> theirs) {
    bool has(Map<String, dynamic> m, String k) => '${m[k] ?? ''}'.isNotEmpty;
    if (mine['is_deleted'] == true || theirs['is_deleted'] == true) return mine;
    final emptied = mine['purged'] == true &&
        !has(mine, 'media_url') &&
        (has(theirs, 'media_url') ||
            (!has(mine, 'content') && has(theirs, 'content')));
    final locked = mine['seal_state'] != null &&
        theirs['seal_state'] == null &&
        (has(theirs, 'content') || has(theirs, 'media_url'));
    if (!emptied && !locked) return mine;
    return {
      ...mine,
      for (final k in const [
        'message_type', 'media_url', 'media_name', 'media_mime', 'media_size',
        'media_duration', 'seal_state' //
      ])
        k: theirs[k],
      if (has(theirs, 'content')) 'content': theirs['content'],
    };
  }

  /// Two copies of a chat as text → one, every message once (the first
  /// copy wins where both have it whole), newest first.
  static String mergeRaw(String here, String other) {
    try {
      final mine = _decodeList(here);
      final theirs = _decodeList(other);
      final ids = {for (final m in mine) '${m['id']}'};
      final others = {for (final m in theirs) '${m['id']}': m};
      final all = [
        for (final m in mine)
          others['${m['id']}'] == null ? m : _fuller(m, others['${m['id']}']!),
        for (final m in theirs)
          if (!ids.contains('${m['id']}')) m
      ];
      DateTime ts(Map<String, dynamic> m) =>
          DateTime.tryParse('${m['timestamp'] ?? ''}') ??
          DateTime.fromMillisecondsSinceEpoch(0);
      all.sort((a, b) => ts(b).compareTo(ts(a)));
      return jsonEncode(all.length > 3000 ? all.sublist(0, 3000) : all);
    } catch (_) {
      return here.isNotEmpty ? here : other;
    }
  }
}

List<Map<String, dynamic>> _decodeList(String raw) => _decodeChat(raw).$1;

Map<String, List<Map<String, dynamic>>> _decodeTails(String raw) {
  final obj = jsonDecode(raw) as Map;
  return {
    for (final e in obj.entries)
      if (e.value is List)
        '${e.key}': [
          for (final m in e.value as List)
            if (m is Map) Map<String, dynamic>.from(m)
        ]
  };
}

/// A message's fingerprint: every field and value, in any order. Cheap — it
/// reads the message (text keeps its own cached hash) instead of packing
/// it — and the same on every thread of this run.
int _sigOf(Object? v) {
  if (v is Map) {
    var h = 0x2545F491;
    v.forEach((k, x) {
      h = (h + ((k.hashCode * 31) ^ _sigOf(x))) & 0x3fffffff;
    });
    return h;
  }
  if (v is List) {
    var h = 7;
    for (final x in v) {
      h = (h * 31 + _sigOf(x)) & 0x3fffffff;
    }
    return h;
  }
  return v.hashCode & 0x3fffffff;
}

/// A chat written whole: `{"stamp": …, "messages": […]}`.
({String text, Map<String, int> sigs}) _encodeWithSigs(
    (List<Map<String, dynamic>>, String) job) {
  final (list, stamp) = job;
  return (
    text: jsonEncode({'stamp': stamp, 'messages': list}),
    sigs: {for (final m in list) '${m['id']}': _sigOf(m)},
  );
}

/// A chat file's messages and stamp. Older files (and the settings, and
/// backups) hold the bare list, with no stamp.
(List<Map<String, dynamic>>, String?) _decodeChat(String raw) {
  final obj = jsonDecode(raw);
  if (obj is Map) {
    final ms = obj['messages'];
    return (
      [
        if (ms is List)
          for (final m in ms)
            if (m is Map) Map<String, dynamic>.from(m)
      ],
      obj['stamp']?.toString(),
    );
  }
  return (
    [
      for (final m in obj as List)
        if (m is Map) Map<String, dynamic>.from(m)
    ],
    null,
  );
}

/// A chat file plus its log of changes → the chat (newest first, at most
/// 3000), each message's fingerprint, and how many changes the log held.
({
  List<Map<String, dynamic>> list,
  Map<String, int> sigs,
  int logLines,
  String? stamp
}) _loadWithLog((String, String) job) {
  final (raw, log) = job;
  final (base, stamp) = _decodeChat(raw);
  final lines = const LineSplitter().convert(log);
  // Only a log started for THIS chat file counts (see ChatCacheStore._stamp).
  var fits = false;
  if (stamp != null && lines.isNotEmpty) {
    try {
      final h = jsonDecode(lines.first);
      fits = h is Map && h['stamp']?.toString() == stamp;
    } catch (_) {}
  }
  if (!fits) {
    return (
      list: base,
      sigs: {for (final m in base) '${m['id']}': _sigOf(m)},
      logLines: 0,
      stamp: stamp,
    );
  }
  final byId = <String, Map<String, dynamic>>{
    for (final m in base) '${m['id']}': m
  };
  var n = 0;
  for (final line in lines.skip(1)) {
    if (line.trim().isEmpty) continue;
    n++;
    try {
      final op = jsonDecode(line);
      if (op is! Map) continue;
      final u = op['u'];
      if (u is Map) {
        final m = Map<String, dynamic>.from(u);
        byId['${m['id']}'] = m;
      } else if (op['d'] != null) {
        byId.remove('${op['d']}');
      }
    } catch (_) {
      // A line cut short by a crash: the ones before it still count.
    }
  }
  final keyed = [
    for (final m in byId.values)
      (
        DateTime.tryParse('${m['timestamp'] ?? ''}')?.millisecondsSinceEpoch ??
            0,
        m
      )
  ]..sort((a, b) => b.$1.compareTo(a.$1));
  var list = [for (final k in keyed) k.$2];
  if (list.length > 3000) list = list.sublist(0, 3000);
  return (
    list: list,
    sigs: {for (final m in list) '${m['id']}': _sigOf(m)},
    logLines: n,
    stamp: stamp,
  );
}
