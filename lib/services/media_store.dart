import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb, listEquals;
import 'package:flutter/painting.dart' show PaintingBinding;
import 'package:path_provider/path_provider.dart';

import '../utils/lanes.dart';
import '../e2ee/seal_media.dart';
import '../screens/web_fs/blob_url.dart' show makeBlobUrl, revokeBlobUrl;
import '../utils/net.dart' as http;
import 'download_manager.dart';

/// A small on-device cache for downloaded media (space background photos,
/// pinned-moment photos/voice, …), keyed by the attachment id in its URL.
///
/// Why: the server keeps almost nothing long-term, and the desktop image
/// loaders don't persist to disk, so a photo would vanish offline / after a
/// restart. This writes each fetched image to app-support storage once, then
/// serves it from disk forever after — so memories survive with no connection,
/// and it's the store that makes purging moment media on the server safe.
class MediaStore {
  MediaStore._();
  static final MediaStore instance = MediaStore._();

  /// Where else a chat's file may be, once the server let it go: the
  /// person's own memory backup (MediaBackup). Puts it, opened, at [dest].
  static Future<bool> Function(String url, File dest)? secondCopy;

  /// Told when media leaves this device with its message (its kept copy
  /// then goes too).
  static void Function(String url)? dropped;

  Future<File?> _fromSecondCopy(String url, File dest) async {
    try {
      return await secondCopy?.call(url, dest) == true ? dest : null;
    } catch (_) {
      return null;
    }
  }

  static int _news = 0;

  /// Write [f] beside its place and move it in whole: nobody (a player, the
  /// memory backup) ever finds half a file there, even if Ozily is closed in
  /// the middle.
  static Future<void> putWhole(
      File f, Future<void> Function(File part) write) async {
    final part = File('${f.path}.new${_news++}');
    try {
      await write(part);
      await part.rename(f.path);
    } catch (_) {
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {}
      rethrow;
    }
  }

  Directory? _dir;

  Future<Directory?> _base() async {
    if (kIsWeb) return null; // no persistent FS on web
    if (_dir != null) return _dir;
    try {
      final base = await getApplicationSupportDirectory();
      final d = Directory('${base.path}/media_store');
      if (!await d.exists()) await d.create(recursive: true);
      _dir = d;
      return d;
    } catch (_) {
      return null;
    }
  }

  /// A stable, collision-free cache-file name for [url].
  ///
  /// Keying on the last path segment alone is unsafe: many CDNs (notably
  /// GIPHY) serve EVERY item under the same file name ("giphy.gif"), with the
  /// unique id earlier in the path — so that scheme collapses every GIF /
  /// sticker onto one cache file and the first one ever cached is then shown
  /// for all of them. Instead we hash the FULL query-stripped URL (a stable,
  /// cross-run FNV-1a hash) and keep the original extension for readability.
  String _idFor(String url) {
    // 🔒 An opened sealed file is named by its key (each file has its own),
    // so deleting the message can find it without its address.
    final key = SealMedia.keyOf(url);
    if (key != null) return _sealedId(key);
    final u = url.split('?').first;
    final segs = u.split('/').where((x) => x.isNotEmpty).toList();
    final last = segs.isNotEmpty ? segs.last : '';
    final dot = last.lastIndexOf('.');
    final ext =
        (dot > 0 && dot < last.length - 1) ? last.substring(dot) : '';
    final h = _stableHash(u).toRadixString(16).padLeft(8, '0');
    return 'm_$h$ext';
  }

  String _sealedId(List<int> key) {
    final k = String.fromCharCodes(key);
    final a = _stableHash(k).toRadixString(16).padLeft(8, '0');
    final b = _stableHash(k.split('').reversed.join() + k)
        .toRadixString(16)
        .padLeft(8, '0');
    return 's_$a$b';
  }

  /// Deterministic 32-bit FNV-1a hash — stable across app runs (unlike
  /// String.hashCode, which Dart does not guarantee to be), so the disk cache
  /// keeps hitting after a restart.
  int _stableHash(String s) {
    int h = 0x811c9dc5;
    for (final u in s.codeUnits) {
      h = (h ^ u) & 0xFFFFFFFF;
      h = (h * 0x01000193) & 0xFFFFFFFF;
    }
    return h;
  }

  Future<File?> _fileFor(String url) async {
    final d = await _base();
    if (d == null) return null;
    return File('${d.path}/${_idFor(url)}');
  }

  /// The already-cached file for [url], or null if it isn't on disk yet.
  Future<File?> cached(String url) async {
    try {
      final f = await _fileFor(url);
      if (f != null && await f.exists() && await f.length() > 0) return f;
    } catch (_) {}
    return null;
  }

  /// The local file for [url] from the memory backup only (bringing media
  /// back after a restore: the server let most of it go long ago).
  Future<File?> bringBack(String url) async {
    final hit = await cached(url);
    if (hit != null || kIsWeb) return hit;
    final f = await _fileFor(url);
    return f == null ? null : _fromSecondCopy(url, f);
  }

  /// The local file for [url]: returns the cached copy if present, otherwise
  /// downloads it (with [headers] for auth), persists it, and returns it.
  /// Returns null when offline-and-uncached or on any failure — callers then
  /// fall back to a network image (or the default backdrop).
  Future<File?> getFile(String url, Map<String, String> headers) async {
    final hit = await cached(url);
    if (hit != null) return hit;
    if (kIsWeb) return null;
    // 🔒 Sealed media: fetch the locked bytes, open them with the key the
    // address carries, and keep the opened file (only ever on this device).
    final key = SealMedia.keyOf(url);
    if (key != null) return _sealedFile(url, key, headers);
    try {
      final f = await _fileFor(url);
      if (f == null) return null;
      // Streamed to disk by the app-wide DownloadManager: survives leaving
      // the screen, resumes, joins a duplicate request. Silent (no shade
      // notification) — these are photos / wallpapers / clips.
      final res = await _net.run(() => DownloadManager.instance
          .fetch(url, f, headers: headers, notify: false));
      if (res.outcome == DownloadOutcome.cancelled) return null;
      if (!res.ok || res.file == null) return await _fromSecondCopy(url, f);
      if (res.file!.path != f.path) {
        await putWhole(f, (part) => res.file!.copy(part.path));
      }
      return (await f.exists() && await f.length() > 0) ? f : null;
    } catch (_) {}
    return null;
  }

  // Photos, clips and wallpapers load a few at a time — scrolling a chat full
  // of photos no longer starts dozens of downloads (and unlocks, each on its
  // own background worker) at once; the newest asked loads first.
  static final Lanes _net = Lanes(4);
  static final Lanes _unlock = Lanes(2);

  // One fetch-and-open per sealed file at a time (a thumbnail and its
  // viewer asking together share it).
  final Map<String, Future<File?>> _opening = {};

  Future<File?> _sealedFile(
      String url, Uint8List key, Map<String, String> headers) {
    final id = _idFor(url);
    final running = _opening[id];
    if (running != null) return running;
    final job = _sealedFileNow(url, key, headers);
    _opening[id] = job;
    job.whenComplete(() {
      _opening.remove(id);
    });
    return job;
  }

  Future<File?> _sealedFileNow(
      String url, Uint8List key, Map<String, String> headers) async {
    try {
      final f = await _fileFor(url);
      if (f == null) return null;
      final locked = File('${f.path}.locked');
      final res = await _net.run(() => DownloadManager.instance.fetch(
          SealMedia.bare(url), locked,
          headers: headers, notify: false));
      if (res.outcome == DownloadOutcome.cancelled) return null;
      if (!res.ok || res.file == null) return await _fromSecondCopy(url, f);
      // Opened piece by piece, file to file: a 200 MB video never sits in
      // memory twice.
      try {
        await _unlock.run(() => SealMedia.openFile(res.file!.path, f.path, key));
      } finally {
        try {
          if (await res.file!.exists()) await res.file!.delete();
          if (await locked.exists()) await locked.delete();
        } catch (_) {}
      }
      return (await f.exists() && await f.length() > 0) ? f : null;
    } catch (_) {
      return null; // never hand out the locked bytes
    }
  }

  /// Opened bytes of a sealed address held in memory (the web has no disk
  /// cache) — a handful, newest kept.
  final Map<String, Uint8List> _webSealed = {};

  /// The bytes behind [url] — opened, when it's sealed media — on any
  /// platform. Null when it can't be fetched (or opened).
  Future<Uint8List?> bytes(String url, Map<String, String> headers) async {
    final key = SealMedia.keyOf(url);
    if (!kIsWeb) {
      if (key != null) {
        final f = await getFile(url, headers);
        return f?.readAsBytes();
      }
      final hit = await cached(url);
      if (hit != null) return hit.readAsBytes();
    } else if (key != null && _webSealed.containsKey(url)) {
      return _webSealed[url];
    }
    try {
      final r = await http.get(Uri.parse(SealMedia.bare(url)), headers: headers);
      if (r.statusCode != 200 || r.bodyBytes.isEmpty) {
        return key == null ? await (await bringBack(url))?.readAsBytes() : null;
      }
      if (key == null) return r.bodyBytes;
      final open = await SealMedia.openInBackground(r.bodyBytes, key);
      if (kIsWeb) {
        if (_webSealed.length >= 24) _webSealed.remove(_webSealed.keys.first);
        _webSealed[url] = open;
      }
      return open;
    } catch (_) {
      return null;
    }
  }

  /// Opened sealed media handed to a web player as a local blob address.
  final Map<String, String> _webBlobs = {};

  /// What a player on the WEB should load for [url]: plain media streams from
  /// its own address; sealed media is opened here first and given to the
  /// player as a local blob address, so the locked bytes never reach it.
  /// Null when sealed media can't be fetched or opened.
  Future<String?> webSource(String url, Map<String, String> headers,
      {String mime = 'application/octet-stream'}) async {
    if (!SealMedia.isSealed(url)) return url;
    final hit = _webBlobs[url];
    if (hit != null) return hit;
    final data = await bytes(url, headers);
    if (data == null) return null;
    final blob = makeBlobUrl(data, mime);
    if (blob.isEmpty) return null;
    _webBlobs[url] = blob;
    return blob;
  }

  /// Keep [data] as the file for [url] (e.g. my own sealed photo, which I
  /// already hold opened — no download, no unlocking).
  Future<void> putBytes(String url, Uint8List data) async {
    if (kIsWeb) {
      if (SealMedia.isSealed(url)) _webSealed[url] = data;
      return;
    }
    try {
      final f = await _fileFor(url);
      if (f == null) return;
      await putWhole(f, (part) => part.writeAsBytes(data, flush: true));
    } catch (_) {}
  }

  /// Deposit an already-downloaded [src] into the cache under [url]'s key
  /// (native file copy - no bytes through the Dart heap), so a later
  /// cached(url)/getFile(url) serves it from disk with no re-download. Used
  /// when a file is fetched for one purpose (save to Downloads) and may be
  /// opened/installed later.
  Future<void> store(String url, File src) async {
    try {
      final f = await _fileFor(url);
      if (f == null || f.path == src.path) return;
      if (!await src.exists() || await src.length() == 0) return;
      await putWhole(f, (part) => src.copy(part.path));
    } catch (_) {}
  }

  /// Where an opened sealed file is put, under its real name, for the
  /// system viewer ("Open with…") — removed with the message, and at
  /// sign-out. Null for ordinary media (or on the web).
  Future<Directory?> openedDirFor(String url) async {
    final key = SealMedia.keyOf(url);
    if (key == null || kIsWeb) return null;
    try {
      final t = await getTemporaryDirectory();
      return Directory('${t.path}/aluta_open/sealed/${_sealedId(key)}');
    } catch (_) {
      return null;
    }
  }

  // ── Opened sealed files kept elsewhere (e.g. a song in the song cache) ──

  Future<File?> _linksFile() async {
    final d = await _base();
    return d == null ? null : File('${d.path}/sealed_links.json');
  }

  Future<Map<String, List<String>>> _links() async {
    try {
      final f = await _linksFile();
      if (f == null || !await f.exists()) return {};
      final d = jsonDecode(await f.readAsString());
      if (d is! Map) return {};
      return {
        for (final e in d.entries)
          '${e.key}': [for (final p in (e.value as List? ?? const [])) '$p']
      };
    } catch (_) {
      return {};
    }
  }

  Future<void> _saveLinks(Map<String, List<String>> links) async {
    try {
      final f = await _linksFile();
      if (f == null) return;
      if (links.isEmpty) {
        if (await f.exists()) await f.delete();
      } else {
        await putWhole(
            f, (part) => part.writeAsString(jsonEncode(links), flush: true));
      }
    } catch (_) {}
  }

  /// An opened copy of sealed media locked with [key] kept at [path]
  /// outside this store (a song in the song cache): it leaves with the
  /// message and at sign-out, like this store's own opened files.
  Future<void> linkSealed(List<int> key, String path) async {
    if (kIsWeb) return;
    await _linksDo((links) {
      final id = _sealedId(key);
      final list = links[id] ?? <String>[];
      if (!list.contains(path)) links[id] = [...list, path];
      return const [];
    });
  }

  // The links index is read-modified-written one change at a time.
  Future<void> _linksQueue = Future.value();

  /// Run [change] on the index (one at a time); deletes the paths it gives
  /// back.
  Future<void> _linksDo(
      List<String> Function(Map<String, List<String>> links) change) {
    final run = _linksQueue.then((_) async {
      final links = await _links();
      final drop = change(links);
      await _saveLinks(links);
      await _deletePaths(drop);
    });
    _linksQueue = run.catchError((_) {});
    return run.catchError((_) {});
  }

  Future<void> _deletePaths(Iterable<String> paths) async {
    for (final p in paths) {
      try {
        final f = File(p);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
  }

  /// Sign-out: every opened sealed file leaves this device (disk, the
  /// viewer copies, memory, decoded pictures).
  Future<void> wipeSealed() async {
    for (final b in _webBlobs.values) {
      revokeBlobUrl(b);
    }
    _webSealed.clear();
    _webBlobs.clear();
    try {
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
    } catch (_) {}
    if (kIsWeb) return;
    await _linksDo((links) {
      final all = links.values.expand((l) => l).toList();
      links.clear();
      return all;
    });
    try {
      final d = await _base();
      if (d != null) {
        await for (final f in d.list()) {
          if (f is File && f.uri.pathSegments.last.startsWith('s_')) {
            await f.delete();
          }
        }
      }
    } catch (_) {}
    try {
      final t = await getTemporaryDirectory();
      final o = Directory('${t.path}/aluta_open/sealed');
      if (await o.exists()) await o.delete(recursive: true);
    } catch (_) {}
  }

  /// Drop the opened copy of sealed media locked with [key] (its message
  /// was deleted) — from disk, or from memory on the web.
  Future<void> removeSealed(List<int> key) async {
    dropped?.call(SealMedia.withKey('/', key));
    if (kIsWeb) {
      bool same(String url) {
        final k = SealMedia.keyOf(url);
        return k != null && listEquals(k, key);
      }
      _webSealed.removeWhere((url, _) => same(url));
      _webBlobs.removeWhere((url, b) {
        if (!same(url)) return false;
        revokeBlobUrl(b);
        return true;
      });
      return;
    }
    try {
      final d = await _base();
      if (d == null) return;
      final f = File('${d.path}/${_sealedId(key)}');
      if (await f.exists()) await f.delete();
    } catch (_) {}
    await _linksDo((links) => links.remove(_sealedId(key)) ?? const []);
    try {
      final t = await getTemporaryDirectory();
      final o = Directory('${t.path}/aluta_open/sealed/${_sealedId(key)}');
      if (await o.exists()) await o.delete(recursive: true);
    } catch (_) {}
  }

  /// Drop a cached file (e.g. when a background is changed/removed).
  Future<void> remove(String url) async {
    try {
      final f = await _fileFor(url);
      if (f != null && await f.exists()) await f.delete();
    } catch (_) {}
  }
}
