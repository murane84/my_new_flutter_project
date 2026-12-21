import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, ValueNotifier, defaultTargetPlatform, kIsWeb;
import 'package:http/http.dart' as h;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../e2ee/seal_media.dart';
import '../screens/chat/song_cache.dart';
import '../screens/token_helper.dart';
import '../utils/app_config.dart';
import '../utils/lanes.dart';
import '../utils/prefs_now.dart';
import '../utils/real_upload.dart';
import 'call_service.dart';
import 'chat_cache_store.dart';
import 'group_call_service.dart';
import 'local_backup_service.dart';
import 'media_backup_keys.dart';
import 'media_store.dart';
import 'plan_limits.dart';

export 'media_backup_keys.dart' show bytesText;

/// What Backup & restore shows about the memory backup.
class MediaBackupState {
  const MediaBackupState({
    this.known = false,
    this.offered = false,
    this.on = false,
    this.used = 0,
    this.limit = 0,
    this.files = 0,
    this.kinds = const {'voice'},
    this.offer,
    this.working,
    this.waitingNet = 0,
    this.waitingSpace = 0,
    this.onlyHere = 0,
    this.onlyHereBytes = 0,
    this.leftovers = 0,
    this.leftoverBytes = 0,
    this.otherKey = false,
  });

  /// The server has answered (nothing is shown before).
  final bool known;

  /// The server offers it to this person.
  final bool offered;

  /// They turned it on, on this phone.
  final bool on;

  /// Bytes kept, and how many my plan keeps (-1: no limit).
  final int used, limit;
  final int files;

  /// What my plan keeps ([mediaBackupKinds]).
  final Set<String> kinds;

  /// The next plan: {code, name, mb, all, price_tzs}, or null.
  final Map<String, dynamic>? offer;

  /// "Keeping 3 of 40…" while it works, else null.
  final String? working;

  /// Files waiting for Wi-Fi / for space.
  final int waitingNet, waitingSpace;

  /// Photos, videos, songs and files my plan doesn't keep: only here.
  final int onlyHere, onlyHereBytes;

  /// Kept files no chat on this phone has any more.
  final int leftovers, leftoverBytes;

  /// What's kept was locked with another recovery key (another phone's).
  final bool otherKey;

  MediaBackupState copyWith({
    bool? on,
    int? used,
    int? files,
    String? working,
    bool idle = false,
    int? waitingNet,
    int? waitingSpace,
    int? onlyHere,
    int? onlyHereBytes,
    int? leftovers,
    int? leftoverBytes,
    bool? otherKey,
  }) =>
      MediaBackupState(
        known: known,
        offered: offered,
        on: on ?? this.on,
        used: used ?? this.used,
        limit: limit,
        files: files ?? this.files,
        kinds: kinds,
        offer: offer,
        working: idle ? null : (working ?? this.working),
        waitingNet: waitingNet ?? this.waitingNet,
        waitingSpace: waitingSpace ?? this.waitingSpace,
        onlyHere: onlyHere ?? this.onlyHere,
        onlyHereBytes: onlyHereBytes ?? this.onlyHereBytes,
        leftovers: leftovers ?? this.leftovers,
        leftoverBytes: leftoverBytes ?? this.leftoverBytes,
        otherKey: otherKey ?? this.otherKey,
      );
}

/// One chat's media, as its message tells it.
class _Item {
  _Item(this.id, this.url, this.kind, this.name, this.mime, this.at,
      {required this.note});
  final String id, url, kind;
  final String? name, mime;
  final int at;

  /// An ordinary voice note (not one sealed in a heart: that's fetched only
  /// when its moment comes, by the person it's for).
  final bool note;
}

/// What this phone knows of the kept files (a small file of its own: only the
/// scrambled names, never which message they are).
class _Index {
  /// Kept with my recovery key: name → bytes.
  Map<String, int> have = {};

  /// Kept with another one (nothing here opens them).
  Map<String, int> other = {};

  /// Names to let go of: their messages were deleted here.
  Set<String> drop = {};

  /// When the server's list was last read (null: never).
  DateTime? listed;

  /// When the chats were last gone through to the end.
  DateTime? looked;

  /// Just restored: voice notes and photos come back by themselves.
  bool restoring = false;

  /// A new recovery key was made here: what the old one locked goes.
  bool startOver = false;

  static _Index from(Map<String, dynamic> j) => _Index()
    ..have = {
      for (final e in (j['have'] as Map? ?? const {}).entries)
        '${e.key}': (e.value as num).toInt()
    }
    ..drop = {for (final x in (j['drop'] as List? ?? const [])) '$x'}
    ..looked = DateTime.tryParse('${j['looked'] ?? ''}')
    ..restoring = j['restoring'] == true
    ..startOver = j['start_over'] == true;

  // (The other key's files and [listed] are read again each run of the app.)
  Map<String, dynamic> toJson() => {
        'have': have,
        'drop': drop.toList(),
        'looked': ?looked?.toIso8601String(),
        'restoring': restoring,
        'start_over': startOver,
      };
}

/// The run was overtaken (signed out, turned off, a new key).
class _Stopped implements Exception {
  const _Stopped();
}

class _Offline implements Exception {
  const _Offline();
}

/// 🔒 The memory backup: the chats' voice notes (everyone), and photos,
/// videos, songs and files (with a plan), kept on Ozily's server — each
/// locked on this phone with a key made from the recovery key
/// ([MediaBackupKeys]) before it leaves. The server sees a scrambled name, the
/// kind and the size; never the file, its name or which chat it's from.
///
/// It goes with the chats' own backup (same recovery key, same place) and is
/// off until the person turns it on. While the app is open and on Wi-Fi it
/// sends what isn't kept yet, newest first, one at a time, and carries on next
/// time from where it stopped. Out of space, or a plan over: new files wait,
/// and nothing that's kept is ever deleted for it.
///
/// After a restore, the chats come back first, then voice notes and photos;
/// a video, song or file comes when it's opened ([MediaStore.secondCopy]).
class MediaBackup {
  MediaBackup._();
  static final MediaBackup instance = MediaBackup._();

  final ValueNotifier<MediaBackupState> state =
      ValueNotifier(const MediaBackupState());

  /// Sending is the phone's job (as for the chats: a computer may hold less).
  static bool get here =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static const _every = Duration(hours: 3);

  /// The server lets delivered media go within days: older than this and
  /// not on this phone, a voice note isn't asked for again.
  static const _serverKeeps = Duration(days: 10);

  bool _busy = false;
  bool _again = false;
  Timer? _timer;

  /// Restores given up on for now because nothing came (this run of the app).
  int _tries = 0;

  /// Moves on when what's running must stop.
  int _gen = 0;

  String? _uid;

  /// This person's keys; [_noKey]: asked, and there's no recovery key here.
  /// (Remembered: every photo that can't load comes by, and reading the
  /// phone's secure storage each time would be slow. Whatever changes the key
  /// says so: [newKey], [restored], [turnedOff], [signedOut].)
  MediaBackupKeys? _keys;
  bool _noKey = false;
  _Index? _index;
  final Map<String, String> _fids = {};

  static String _me() => prefsNow?.getString('my_user_id') ?? 'x';
  static String _onKey(String uid) => 'aluta_backup_media_$uid';
  static String _dataKey(String uid) => 'aluta_backup_media_data_$uid';

  // ── Starting ─────────────────────────────────────────────────────────────

  /// From Home's first moment: media the server let go of can come from here.
  void connect() {
    if (kIsWeb) return;
    MediaStore.secondCopy = _bring;
    MediaStore.dropped = _dropped;
  }

  /// Once Home has settled: what's waiting carries on.
  Future<void> start() async {
    if (kIsWeb) return;
    connect();
    await warmPrefsNow();
    if (!_busy) await _tidyTemp();
    if (await _ready() && (_on || _index!.restoring || _index!.startOver ||
        _index!.drop.isNotEmpty)) {
      _later(const Duration(seconds: 90));
    }
  }

  /// Locked copies left by a send that Ozily was closed in the middle of.
  Future<void> _tidyTemp() async {
    try {
      await for (final f in (await getTemporaryDirectory()).list()) {
        if (f is File && f.uri.pathSegments.last.startsWith(_temp)) {
          await f.delete();
        }
      }
    } catch (_) {}
  }

  static const _temp = 'ozily_kept_';

  /// A chat changed (AutoBackup tells): look again in a while.
  void soon() {
    if (!here || _timer?.isActive == true || _busy) return;
    if (!_on || _noKey) return;
    final last = _index?.looked;
    var wait = const Duration(minutes: 10);
    if (last != null) {
      final due = last.add(_every).difference(DateTime.now());
      if (due > wait) wait = due;
    }
    _later(wait);
  }

  void _later(Duration d) {
    _timer?.cancel();
    _timer = Timer(d, run);
  }

  bool get _on => prefsNow?.getString(_onKey(_me())) == '1';

  /// My plan keeps every kind, and I turned it on: what's opened here should
  /// stay where the backup finds it.
  bool get keepsAll =>
      here && _on && !_noKey && PlanLimits.instance.of('backup_all', 0) != 0;

  /// A plan started or ended: what waited for it can go now.
  void planChanged() {
    if (here && _on && !_noKey) unawaited(run());
  }

  /// Send on mobile data too (their choice; off to begin with).
  bool get onMobileData => prefsNow?.getString(_dataKey(_me())) == '1';

  Future<void> setMobileData(bool v) async {
    final p = await SharedPreferences.getInstance();
    v ? await p.setString(_dataKey(_me()), '1') : await p.remove(_dataKey(_me()));
    if (v) unawaited(run());
  }

  /// Turn it on, or stop sending. What's kept stays until they delete it.
  Future<void> setOn(bool v) async {
    final p = await SharedPreferences.getInstance();
    // ('0', not nothing: a choice made here, which a restore respects.)
    await p.setString(_onKey(_me()), v ? '1' : '0');
    if (!v) _gen++;
    state.value = state.value.copyWith(on: v, idle: !v);
    if (v) unawaited(run());
  }

  // ── What the chats' backup tells ─────────────────────────────────────────

  /// Backed up with a NEW recovery key: what the old key locked can't be
  /// opened any more, so it goes and everything is sent again.
  Future<void> newKey() async {
    if (kIsWeb) return;
    await _forgetHere();
    if (!await _ready()) return;
    _index!.startOver = true;
    await _save();
    unawaited(run());
  }

  /// The chats were restored here: their media follows.
  Future<void> restored() async {
    if (kIsWeb) return;
    connect();
    await _forgetHere();
    if (!await _ready()) return;
    _index!.restoring = true;
    await _save();
    try {
      await _list();
      if (_index!.have.isEmpty) {
        _index!.restoring = false;
        await _save();
      } else if (here) {
        // It was on before: it stays on (unless they turned it off here).
        final p = await SharedPreferences.getInstance();
        if (p.getString(_onKey(_me())) == null) {
          await p.setString(_onKey(_me()), '1');
        }
      }
    } catch (_) {/* asked again when it runs */}
    unawaited(run());
  }

  /// Backup turned off: the server deleted everything.
  Future<void> turnedOff() async {
    if (kIsWeb) return;
    final p = await SharedPreferences.getInstance();
    await p.remove(_onKey(_me()));
    await _forgetHere();
    state.value = const MediaBackupState();
  }

  /// Signing out (the recovery key leaves this phone too).
  Future<void> signedOut() async {
    if (kIsWeb) return;
    await _forgetHere();
    state.value = const MediaBackupState();
  }

  /// Stop what's running and forget the keys and the list held here.
  Future<void> _forgetHere() async {
    final uid = _uid ?? _me();
    _gen++;
    _timer?.cancel();
    _keys = null;
    _noKey = false;
    _index = null;
    _uid = null;
    _fids.clear();
    _firstList = null;
    try {
      final f = await _file(uid);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  // ── Keys and the index ───────────────────────────────────────────────────

  /// Keys and index of whoever is signed in. False: no recovery key here.
  Future<bool> _ready() async {
    final uid = _me();
    if (_uid != uid) {
      if (_uid != null) state.value = const MediaBackupState(); // not theirs
      _uid = uid;
      _keys = null;
      _noKey = false;
      _index = null;
      _fids.clear();
    }
    if (_noKey || uid == 'x') return false;
    var k = _keys;
    if (k == null) {
      final gen = _gen;
      final recovery = await LocalBackupService.instance.savedRecoveryKey();
      if (gen != _gen || _uid != uid) return false; // changed meanwhile
      if (recovery == null) {
        _noKey = true;
        return false;
      }
      k = await MediaBackupKeys.from(recovery);
      if (gen != _gen || _uid != uid) return false;
      _keys = k;
    }
    final keys = k;
    if (_index == null) {
      var read = _Index();
      try {
        final f = await _file(uid);
        if (await f.exists()) {
          read = _Index.from(
              jsonDecode(await f.readAsString()) as Map<String, dynamic>);
          read.have.removeWhere((fid, _) => !keys.owns(fid));
          read.drop.removeWhere((fid) => !keys.owns(fid));
        }
      } catch (_) {}
      _index ??= read;
    }
    return _uid == uid;
  }

  Future<File> _file(String uid) async => File(
      '${(await getApplicationSupportDirectory()).path}/media_backup_$uid.json');

  // One at a time (a message deleted while files are being sent).
  Future<void> _saving = Future.value();

  Future<void> _save() => _saving = _saving.then((_) async {
        final i = _index, uid = _uid;
        if (i == null || uid == null) return;
        try {
          final f = await _file(uid);
          final tmp = File('${f.path}.tmp');
          await tmp.writeAsString(jsonEncode(i.toJson()), flush: true);
          await tmp.rename(f.path);
        } catch (_) {}
      });

  Future<String> _fid(String id) async =>
      _fids[id] ??= await _keys!.fidOf(id);

  // ── The server ───────────────────────────────────────────────────────────

  /// Plain http, not utils/net: a quiet job's failure mustn't explain
  /// someone's next toast.
  Future<Map<String, dynamic>> _ask(String method, String path,
      [Object? body]) async {
    final t = await getToken();
    if (t == null) throw const _Stopped();
    final req = h.Request(
        method, Uri.parse('${await AppConfig.baseUrl}/backup/media$path'))
      ..headers['Authorization'] = 'Bearer $t';
    if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    final client = h.Client();
    try {
      final r = await h.Response.fromStream(
              await client.send(req).timeout(const Duration(seconds: 30)))
          .timeout(const Duration(seconds: 30));
      if (r.statusCode != 200) throw const _Offline();
      return jsonDecode(r.body) as Map<String, dynamic>;
    } on _Offline {
      rethrow;
    } catch (_) {
      throw const _Offline();
    } finally {
      client.close();
    }
  }

  /// Read what's kept, all pages.
  Future<void> _list() async {
    final gen = _gen;
    final have = <String, int>{}, other = <String, int>{};
    Object? after = 0;
    while (after != null) {
      final r = await _ask('GET', '?limit=1000&after=$after');
      if (gen != _gen) throw const _Stopped();
      for (final f in (r['files'] as List).cast<Map>()) {
        final fid = '${f['fid']}';
        (_keys!.owns(fid) ? have : other)[fid] = (f['size'] as num).toInt();
      }
      after = r['next'];
    }
    _index!
      ..have = have
      ..other = other
      ..listed = DateTime.now();
    await _save();
  }

  /// Where things stand, for the Backup page.
  Future<void> refresh() async {
    if (kIsWeb) return;
    await warmPrefsNow();
    try {
      final s = await _ask('GET', '/space');
      final ready = await _ready();
      final was = state.value;
      state.value = MediaBackupState(
        known: true,
        offered: s['on'] == true,
        on: ready && _on,
        used: (s['used'] as num?)?.toInt() ?? 0,
        limit: (s['limit'] as num?)?.toInt() ?? 0,
        files: (s['files'] as num?)?.toInt() ?? 0,
        kinds: {for (final k in (s['kinds'] as List? ?? const [])) '$k'},
        offer: (s['offer'] as Map?)?.cast<String, dynamic>(),
        working: was.working,
        waitingNet: was.waitingNet,
        waitingSpace: was.waitingSpace,
        onlyHere: was.onlyHere,
        onlyHereBytes: was.onlyHereBytes,
        leftovers: was.leftovers,
        leftoverBytes: was.leftoverBytes,
        otherKey: was.otherKey,
      );
    } catch (_) {/* offline: as it was */}
  }

  Future<bool> _netOk() async {
    if (onMobileData) return true;
    final now = await Connectivity().checkConnectivity();
    return now.contains(ConnectivityResult.wifi) ||
        now.contains(ConnectivityResult.ethernet);
  }

  // ── The work ─────────────────────────────────────────────────────────────

  Future<void> run() async {
    if (kIsWeb) return;
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    _timer?.cancel();
    final gen = _gen;
    Duration? next;
    try {
      next = await _work(gen);
    } on _Stopped {
      // Whoever stopped it knows why.
    } catch (_) {
      next = const Duration(hours: 1); // offline, or the server busy
    } finally {
      _busy = false;
      state.value = state.value.copyWith(idle: true);
    }
    if (_again) {
      _again = false;
      _later(const Duration(seconds: 5));
    } else if (next != null && gen == _gen) {
      _later(next);
    }
  }

  void _still(int gen) {
    if (gen != _gen || _uid != _me()) throw const _Stopped();
  }

  /// Returns when to look again (null: when a chat changes).
  Future<Duration?> _work(int gen) async {
    if (!await _ready()) return null;
    final i = _index!;
    if (!_on && !i.restoring && !i.startOver && i.drop.isEmpty) return null;
    await refresh();
    _still(gen);
    if (!state.value.known) throw const _Offline();
    if (i.listed == null) await _list();
    _still(gen);

    if (i.startOver) {
      await _forget(i.other.keys.toList());
      _still(gen);
      i.startOver = false;
      await _save();
      await refresh();
    }

    final items = await _items(gen);
    final byFid = <String, _Item>{};
    for (final it in items) {
      byFid[await _fid(it.id)] = it;
    }
    _still(gen);

    // Deleted here — unless another message still has it.
    // (One deleted from here on waits for the next look.)
    final drop = i.drop.toList();
    if (drop.isNotEmpty) {
      final go = [
        for (final f in drop)
          if (!byFid.containsKey(f) && i.have.containsKey(f)) f
      ];
      await _forget(go);
      _still(gen);
      i.drop.removeAll(drop);
      await _save();
    }

    var netOk = await _netOk();
    if (i.restoring) {
      if (!netOk) return const Duration(hours: 1);
      await _bringBack(byFid, gen);
      i.restoring = false;
      await _save();
    }

    final left = [
      for (final f in i.have.entries)
        if (!byFid.containsKey(f.key)) f.value
    ];
    // Another phone's recovery key took over: this one's files would only
    // take up its space.
    final otherKey = i.other.isNotEmpty && i.have.isEmpty;
    state.value = state.value.copyWith(
      leftovers: items.isEmpty ? 0 : left.length + i.other.length,
      leftoverBytes: items.isEmpty
          ? 0
          : left.fold<int>(0, (a, b) => a + b) +
              i.other.values.fold<int>(0, (a, b) => a + b),
      otherKey: otherKey,
    );
    if (!here || !_on || !state.value.offered || otherKey) return null;
    return _send(byFid, netOk, gen);
  }

  /// Every chat's media, newest first, each once.
  Future<List<_Item>> _items(int gen) async {
    final out = <String, _Item>{};
    for (final key in await ChatCacheStore.keys('chat_cache_${_uid}_')) {
      final list = await ChatCacheStore.read(key);
      _still(gen);
      for (final m in list ?? const <Map<String, dynamic>>[]) {
        if (m['is_deleted'] == true) continue;
        final url = m['media_url'];
        final id = url is String ? MediaBackupKeys.idOf(url) : null;
        final kind = id == null ? null : MediaBackupKeys.kindOf(m);
        if (id == null || kind == null) continue;
        final at = DateTime.tryParse('${m['timestamp'] ?? ''}')
                ?.millisecondsSinceEpoch ??
            0;
        final had = out[id];
        if (had != null && had.at >= at) continue;
        out[id] = _Item(id, url as String, kind, m['media_name'] as String?,
            m['media_mime'] as String?, at,
            note: kind == 'voice' && m['message_type'] != 'heart');
      }
      await Future<void>.delayed(Duration.zero); // the screen comes first
    }
    return out.values.toList()..sort((a, b) => b.at.compareTo(a.at));
  }

  Future<String> _full(String url) async =>
      url.startsWith('http') ? url : '${await AppConfig.baseUrl}$url';

  Future<File?> _local(_Item it) async {
    if (it.kind == 'song') {
      final id = SongCache.assetId(it.url);
      final p = id == null
          ? null
          : await SongCache.cachedPath(id, filename: it.name, mime: it.mime);
      if (p != null) return File(p);
    }
    return MediaStore.instance.cached(await _full(it.url));
  }

  Future<Duration?> _send(
      Map<String, _Item> byFid, bool netOk, int gen) async {
    final i = _index!;
    final s = state.value;
    var used = s.used, files = s.files;
    var net = 0, space = 0, only = 0, onlyBytes = 0, fails = 0, sent = 0;
    final todo = [
      for (final e in byFid.entries)
        if (!i.have.containsKey(e.key)) e
    ];
    for (var n = 0; n < todo.length; n++) {
      final fid = todo[n].key, it = todo[n].value;
      _still(gen);
      var f = await _local(it);
      if (f == null) {
        // A voice note not played yet is fetched to be kept. Anything else
        // waits until it's opened here (nobody's data is spent for them).
        final recent = DateTime.now().millisecondsSinceEpoch - it.at <
            _serverKeeps.inMilliseconds;
        if (!it.note || !recent || !netOk) continue;
        final url = await _full(it.url);
        f = await MediaStore.instance.getFile(url, mediaAuthHeaders(url));
        if (f == null) continue;
      }
      final len = await f.length();
      if (len == 0) continue;
      if (!s.kinds.contains(it.kind)) {
        only++;
        onlyBytes += len;
        continue;
      }
      final size = SealMedia.sealedSize(len);
      if (s.limit >= 0 && used + size > s.limit) {
        space++;
        continue;
      }
      if (netOk && !await _netOk()) netOk = false;
      if (!netOk) {
        net++;
        continue;
      }
      await _callOver(gen);
      state.value = state.value.copyWith(
          used: used,
          files: files,
          working: sent == 0 ? 'Backing up…' : 'Backing up… $sent done');
      try {
        final r = await _sendOne(fid, it.kind, f, size, gen);
        if (r == 'full') {
          space++;
        } else if (r == null) {
          i.have[fid] = size;
          used += size;
          files++;
          fails = 0;
          if (++sent % 20 == 0) await _save();
        }
      } on _Offline {
        net++;
        if (++fails >= 3) {
          await _save();
          rethrow; // no point going on now: again in an hour
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    _still(gen);
    i.looked = DateTime.now();
    await _save();
    state.value = state.value.copyWith(
        used: used,
        files: files,
        waitingNet: net,
        waitingSpace: space,
        onlyHere: only,
        onlyHereBytes: onlyBytes);
    return net > 0 ? const Duration(hours: 1) : null;
  }

  /// Lock one file and send it. Null: it's kept. Else why not.
  Future<String?> _sendOne(
      String fid, String kind, File f, int size, int gen) async {
    final r = await _ask(
        'POST', '/start', {'fid': fid, 'kind': kind, 'size': size});
    if (r['have'] == true) return null;
    final url = r['url'];
    if (url is! String) return '${r['why']}';
    final tmp = File('${(await getTemporaryDirectory()).path}/'
        '$_temp${DateTime.now().microsecondsSinceEpoch}');
    try {
      await SealMedia.sealFile(f.path, tmp.path,
          withKey: await _keys!.keyFor(fid));
      // Changed while it was being locked: next time.
      if (await tmp.length() != size) return 'changed';
      _still(gen);
      // Straight to the bucket: no sign-in goes with it, the address is the
      // permission (for this one file, this size, one hour).
      final req = h.StreamedRequest('PUT', Uri.parse(url))
        ..contentLength = size;
      unawaited(req.sink.addStream(tmp.openRead()).then((_) => req.sink.close(),
          onError: (_) => req.sink.close()));
      final res = await sendWithProgress(req, (_, _) => _still(gen));
      await res.stream.drain<void>();
      if (res.statusCode != 200) throw const _Offline();
      await _ask('POST', '/done', {'fid': fid});
      return null;
    } on _Stopped {
      rethrow;
    } catch (_) {
      throw const _Offline();
    } finally {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
    }
  }

  /// A call needs the line more.
  Future<void> _callOver(int gen) async {
    while (CallService.instance.isActive ||
        GroupCallService.instance.isActive) {
      await Future<void>.delayed(const Duration(seconds: 20));
      _still(gen);
    }
  }

  // ── Bringing back ────────────────────────────────────────────────────────

  /// Voice notes and photos, newest first; the rest when it's opened.
  Future<void> _bringBack(Map<String, _Item> byFid, int gen) async {
    final todo = [
      for (final e in byFid.entries)
        if (_index!.have.containsKey(e.key) &&
            (e.value.kind == 'voice' || e.value.kind == 'photo'))
          e.value
    ];
    var back = 0, fails = 0;
    for (var n = 0; n < todo.length; n++) {
      _still(gen);
      if (await _local(todo[n]) != null) continue;
      if (!await _netOk()) throw const _Offline(); // goes on in an hour
      state.value = state.value.copyWith(
          working: back == 0 ? 'Bringing back…' : 'Bringing back… $back done');
      if (await MediaStore.instance.bringBack(await _full(todo[n].url)) !=
          null) {
        back++;
        fails = 0;
      } else if (++fails >= 3 && _tries < 3) {
        _tries++;
        throw const _Offline(); // the server, not the files: in an hour
      }
      // (Still so the fourth time: those come, if they can, when opened.)
    }
  }

  final Lanes _down = Lanes(2);
  Future<void>? _firstList;

  /// [MediaStore.secondCopy]: the kept copy of [url], opened, at [dest].
  Future<bool> _bring(String url, File dest) async {
    final id = MediaBackupKeys.idOf(url);
    if (id == null || !await _ready()) return false;
    final fid = await _fid(id);
    if (_index!.have.isEmpty && _index!.listed == null) {
      // Not read yet (just restored): once per run of the app.
      await (_firstList ??= _list().catchError((_) {
        _firstList = null;
      }));
    }
    if (_index?.have.containsKey(fid) != true) return false;
    return _down.run(() async {
      final locked = File('${dest.path}.kept');
      final client = h.Client();
      try {
        final r = await _ask('POST', '/fetch', {'fids': [fid]});
        final from = (r['urls'] as Map?)?[fid];
        if (from is! String) return false;
        final res = await client
            .send(h.Request('GET', Uri.parse(from)))
            .timeout(const Duration(seconds: 30));
        if (res.statusCode != 200) return false;
        await res.stream
            .timeout(const Duration(seconds: 60))
            .pipe(locked.openWrite());
        await SealMedia.openFile(
            locked.path, dest.path, await _keys!.keyFor(fid));
        return true;
      } catch (_) {
        return false;
      } finally {
        client.close();
        try {
          if (await locked.exists()) await locked.delete();
        } catch (_) {}
      }
    });
  }

  // ── Letting go ───────────────────────────────────────────────────────────

  Future<void> _forget(List<String> fids) async {
    for (var k = 0; k < fids.length; k += 500) {
      final part = fids.sublist(k, math.min(k + 500, fids.length));
      await _ask('POST', '/forget', {'fids': part});
      for (final f in part) {
        _index?.have.remove(f);
        _index?.other.remove(f);
      }
    }
  }

  /// [MediaStore.dropped]: media left this phone with its message. Its kept
  /// copy goes at the next look — then it's certain no other message has it.
  void _dropped(String url) {
    if (!here) return;
    unawaited(() async {
      try {
        final id = MediaBackupKeys.idOf(url);
        if (id == null || !await _ready()) return;
        final fid = await _fid(id);
        final i = _index!;
        if (!i.have.containsKey(fid) || !i.drop.add(fid)) return;
        await _save();
        if (_busy) {
          _again = true;
        } else {
          _later(const Duration(minutes: 2));
        }
      } catch (_) {}
    }());
  }

  /// By hand: delete the kept files no chat here has any more, or that
  /// another recovery key locked. Throws when the server can't be reached.
  Future<void> clearLeftovers() async {
    if (_busy || !await _ready()) throw const _Offline();
    final gen = _gen;
    await _list();
    final here = {for (final it in await _items(gen)) await _fid(it.id)};
    _still(gen);
    await _forget([
      ..._index!.other.keys,
      for (final f in _index!.have.keys)
        if (!here.contains(f)) f
    ]);
    await _save();
    state.value =
        state.value.copyWith(leftovers: 0, leftoverBytes: 0, otherKey: false);
    await refresh();
    unawaited(run());
  }

  /// By hand: stop, and delete every kept voice note, photo, video, song and
  /// file. The chats' own backup stays. Throws when nothing was deleted.
  Future<void> deleteAll() async {
    final was = _on;
    await setOn(false);
    try {
      await _ask('DELETE', '');
    } catch (_) {
      if (was) await setOn(true); // nothing changed
      rethrow;
    }
    await _forgetHere();
    state.value = const MediaBackupState();
    await refresh();
  }
}
