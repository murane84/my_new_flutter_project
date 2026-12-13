import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show compute;
import 'package:on_audio_query/on_audio_query.dart';

import '../widgets/song_art.dart' show mediaArtAllowed;
import 'library_changes.dart';
import 'package:path_provider/path_provider.dart';

/// A shared, persistent cache for the device song list.
///
/// Two jobs:
///  1. Collapse the many full MediaStore scans the app used to run in quick
///     succession (every play, playlist open, launch) onto one query, coalescing
///     concurrent callers — this was part of what tripped Android's ANR.
///  2. PERSIST the last scan to disk so a cold launch — including the first
///     launch after an app update — serves the saved library instantly instead
///     of blocking on a fresh device scan. The heavy scan then runs in the
///     background (throttled), so low-end phones (e.g. Redmi) get their startup
///     headroom back and only pick up genuinely new songs. App data survives
///     updates on Android, so the saved library carries from one version to the
///     next; a brand-new install (no cache yet) scans once and saves it.
class SongLibrary {
  SongLibrary._();

  static final OnAudioQuery _q = OnAudioQuery();
  static List<SongModel>? _cache; // in-memory copy for this session
  static DateTime? _at; // when _cache was last set (memory freshness)
  static DateTime? _diskAt; // when the persisted snapshot was scanned
  static Future<List<SongModel>>? _inflight; // coalesce concurrent scans
  static bool _diskTried = false; // only hit disk once per session
  static File? _file;

  // path → song, for the list as it is now (built once per list).
  static Map<String, SongModel>? _byPath;
  static List<SongModel>? _byPathFor;

  // What the saved list was (count + each song's id and change time): a new
  // scan that finds the same library isn't written to disk again.
  static String? _sig;

  // Android's own "media changed" stamp when the list was read
  // (LibraryChanges): the same stamp → the phone's library is untouched and
  // isn't queried at all.
  static String? _stamp;

  // Serve the in-memory copy without any work inside this window.
  static const Duration _memFresh = Duration(minutes: 2);
  // Don't bother background-rescanning if the saved snapshot is newer than this
  // (covers quick restarts — no redundant scan).
  static const Duration _rescanAfter = Duration(hours: 6);

  static Future<File> _cacheFile() async {
    if (_file != null) return _file!;
    final dir = await getApplicationDocumentsDirectory();
    _file = File('${dir.path}/song_library_cache.json');
    return _file!;
  }

  /// Serve device songs (empty on failure). [force] bypasses every cache and
  /// does a fresh device scan (use for pull-to-refresh).
  static Future<List<SongModel>> songs({bool force = false}) async {
    if (!force &&
        _cache != null &&
        _at != null &&
        DateTime.now().difference(_at!) < _memFresh) {
      return _cache!;
    }
    final existing = _inflight;
    if (existing != null) return existing;

    // Cold start (nothing in memory) and not forcing: hand back the persisted
    // snapshot instantly, then refresh in the background if it's stale. This is
    // what keeps a launch/update from blocking on the full MediaStore scan.
    if (!force && _cache == null) {
      final disk = await _loadDisk();
      if (disk != null && disk.isNotEmpty) {
        _cache = disk;
        _at = DateTime.now();
        final stale = _diskAt == null ||
            DateTime.now().difference(_diskAt!) > _rescanAfter;
        // With Android's stamp, checking costs nothing: look every start (a
        // song saved since shows right away); else only once it's stale.
        if (stale || _stamp != null) _refreshInBackground();
        return disk;
      }
    }
    return _scan(useStamp: !force);
  }

  /// Force a fresh device scan (pull-to-refresh).
  static Future<List<SongModel>> refresh() => songs(force: true);

  /// The library's song for [path], when known — a look-up, not a walk
  /// through every song (asked each time a song starts).
  static Future<SongModel?> byPath(String path) async {
    final list = await songs();
    if (!identical(list, _byPathFor) || _byPath == null) {
      _byPath = {for (final s in list) s.data: s};
      _byPathFor = list;
    }
    return _byPath![path];
  }

  static String _signature(List<SongModel> list) {
    var h = list.length;
    for (final s in list) {
      final m = s.getMap;
      h = 0x1fffffff &
          (h * 31 + s.id.hashCode * 7 + '${m['date_modified']}'.hashCode);
    }
    return '${list.length}:$h';
  }

  // One check / scan at a time: everyone asking meanwhile shares it (the
  // permission and stamp questions included).
  static Future<List<SongModel>> _scan({bool useStamp = true}) {
    final running = _inflight;
    if (running != null) return running;
    final f = _scanNow(useStamp: useStamp);
    _inflight = f;
    return f.whenComplete(() {
      if (identical(_inflight, f)) _inflight = null;
    });
  }

  static Future<List<SongModel>> _scanNow({bool useStamp = true}) async {
    // Only scan when the audio permission is ALREADY granted. Calling
    // querySongs() without it makes on_audio_query run its own permission
    // request on this background/launch path, where the coroutine races and
    // replies to the method channel twice ("Reply already submitted") — a
    // native crash at launch. permissionsStatus() is a read-only check and
    // never triggers that; the user-initiated music screen requests permission.
    bool granted = false;
    try {
      granted = await _q.permissionsStatus();
    } catch (_) {
      granted = false;
    }
    mediaArtAllowed.value = granted;
    if (!granted) {
      return _cache ?? const <SongModel>[];
    }
    // Android says nothing changed since the list was read: no query.
    final stamp = await LibraryChanges.media();
    if (useStamp && stamp != null && stamp == _stamp && _cache != null) {
      _at = DateTime.now();
      _touchDisk();
      return _cache!;
    }
    try {
      final r = await _q.querySongs();
      if (stamp != null) _stamp = stamp;
      final sig = _signature(r);
      final same = sig == _sig && _cache != null;
      _at = DateTime.now();
      if (same) {
        // Nothing changed on the phone: keep the list everyone already has
        // (no rebuilds downstream) and only note when it was checked (and
        // the new stamp, so next time no query at all).
        _touchDisk();
        if (stamp != null) _saveStamp(stamp);
        return _cache!;
      }
      _cache = r;
      _sig = sig;
      _persist(r); // fire-and-forget
      return r;
    } catch (_) {
      return _cache ?? const <SongModel>[];
    }
  }

  // Run a scan a few seconds later so it never competes with first-frame work.
  static void _refreshInBackground() {
    if (_inflight != null) return;
    Future.delayed(const Duration(seconds: 4), () {
      if (_inflight != null) return;
      _scan(useStamp: true);
    });
  }

  static Future<List<SongModel>?> _loadDisk() async {
    if (_diskTried) return _cache;
    _diskTried = true;
    try {
      final f = await _cacheFile();
      if (!await f.exists()) return null;
      final raw = await f.readAsString();
      if (raw.isEmpty) return null;
      // Unpacked off the drawing thread: a big library is megabytes of text
      // and used to freeze the first frames after opening.
      final map = await compute(_decode, raw);
      _stamp = await _loadStamp();
      final atMs = (map['at'] as num?)?.toInt();
      _diskAt =
          atMs != null ? DateTime.fromMillisecondsSinceEpoch(atMs) : null;
      // A scan that found nothing new only touched the file: that counts as
      // "checked" too.
      try {
        final mod = await f.lastModified();
        if (_diskAt == null || mod.isAfter(_diskAt!)) _diskAt = mod;
      } catch (_) {}
      final list = (map['songs'] as List)
          .whereType<Map>()
          .map((e) => SongModel(Map<String, dynamic>.from(e)))
          .toList();
      _sig = _signature(list);
      return list;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _persist(List<SongModel> list) async {
    try {
      final f = await _cacheFile();
      final payload = <String, dynamic>{
        'at': DateTime.now().millisecondsSinceEpoch,
        'songs': list
            .map((s) => Map<String, dynamic>.from(
                s.getMap.map((k, v) => MapEntry('$k', v))))
            .toList(),
      };
      // Packed off the drawing thread, written whole then swapped in.
      final text = await compute(jsonEncode, payload);
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(text, flush: true);
      await tmp.rename(f.path);
      _diskAt = DateTime.now();
      final st = _stamp;
      if (st != null) await _saveStamp(st);
    } catch (_) {
      // Best-effort — a failed persist just means the next launch rescans.
    }
  }

  // The stamp lives in its own tiny file: Android's stamp also moves for
  // photos and videos, and a library that turns out the same must not
  // rewrite the whole song list just to note it.
  static Future<File> _stampFile() async =>
      File('${(await _cacheFile()).path}.stamp');

  static Future<String?> _loadStamp() async {
    try {
      final f = await _stampFile();
      if (!await f.exists()) return null;
      final v = (await f.readAsString()).trim();
      return v.isEmpty ? null : v;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _saveStamp(String stamp) async {
    try {
      await (await _stampFile()).writeAsString(stamp, flush: true);
    } catch (_) {}
  }

  static Map<String, dynamic> _decode(String raw) =>
      jsonDecode(raw) as Map<String, dynamic>;

  /// The phone's library was checked and is the same: only the saved
  /// "checked at" moves (so the next start doesn't scan again too soon).
  static Future<void> _touchDisk() async {
    _diskAt = DateTime.now();
    try {
      final f = await _cacheFile();
      if (await f.exists()) await f.setLastModified(DateTime.now());
    } catch (_) {}
  }

  /// Drop the in-memory copy (e.g. after the library changed). The on-disk
  /// snapshot stays until the next successful scan overwrites it.
  static void invalidate() {
    _cache = null;
    _at = null;
  }
}
