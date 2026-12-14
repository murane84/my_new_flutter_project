import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../e2ee/seal_ingress.dart';
import '../e2ee/seal_scope.dart';
import '../e2ee/seal_space.dart';
import '../screens/api_service.dart';
import '../screens/token_helper.dart';
import '../utils/quiet_save.dart';
import '../utils/app_config.dart';
import '../utils/net.dart' as http;
import '../utils/breather.dart';

/// Our Wallet Diary — the shared money record of a group or an Our Space
/// bond (server: my_aluta_api/our_wallet.py and routers/our_wallet.py).
///
/// * A wallet is `('group', conversation id)`, `('space', my Space id)` or
///   `('pair', friend id)` — two people's wallet from their chat: for a
///   bonded pair it IS their Our Space wallet; for two friends it starts
///   only when both agree.
/// * Entries travel SEALED: a group's with the group's key (like its polls),
///   an Our Space one with the bond's key. The server refuses a readable
///   entry, so it never holds an amount or a note.
/// * Nothing is deleted: a mistake is fixed by a new entry that corrects it
///   (`corrects`), or cancels it (`void`).

/// What an entry was for, and how it moves the money.
enum WalletPurpose {
  contribution, // a member put money in
  income, // other money came in (sales, a gift to the group)
  expense, // paid from the pot
  advance, // a member paid for the pot from their own pocket: the pot owes them
  refund, // the pot paid a member back
  loan, // the pot lent a member money: they owe the pot (needs their ✓)
  repayment, // a member paid back a loan
}

extension WalletPurposeX on WalletPurpose {
  String get label => switch (this) {
        WalletPurpose.contribution => 'Contribution',
        WalletPurpose.income => 'Money in',
        WalletPurpose.expense => 'Expense',
        WalletPurpose.advance => 'Paid from own pocket',
        WalletPurpose.refund => 'Refund to member',
        WalletPurpose.loan => 'Loan to member',
        WalletPurpose.repayment => 'Loan repaid',
      };

  /// A member it's about (who contributed, who paid, who's refunded…).
  bool get hasMember => this != WalletPurpose.income && this != WalletPurpose.expense;

  /// Money into the pot's cash (+), out of it (−), or neither (0: an advance
  /// was paid from the member's own pocket).
  int get cashSign => switch (this) {
        WalletPurpose.contribution ||
        WalletPurpose.income ||
        WalletPurpose.repayment =>
          1,
        WalletPurpose.expense || WalletPurpose.refund || WalletPurpose.loan => -1,
        WalletPurpose.advance => 0,
      };

  /// It puts a debt on the member: it waits for their ✓.
  bool get needsTheirOk => this == WalletPurpose.loan;

  static WalletPurpose? parse(Object? s) {
    for (final p in WalletPurpose.values) {
      if (p.name == s) return p;
    }
    return null;
  }
}

/// One entry as the server keeps it, opened here when this device holds the
/// key ([data] null while it can't be opened yet).
class WalletEntry {
  final int id;
  final int? authorId;
  final String payload;
  final int? corrects;
  final int? taggedUserId;
  final String confirm; // none | waiting | ok | no
  final DateTime createdAt;
  Map<String, dynamic>? data;

  WalletEntry.fromJson(Map<String, dynamic> j)
      : id = (j['id'] as num).toInt(),
        authorId = (j['author_id'] as num?)?.toInt(),
        payload = (j['payload'] ?? '').toString(),
        corrects = (j['corrects'] as num?)?.toInt(),
        taggedUserId = (j['tagged_user_id'] as num?)?.toInt(),
        confirm = (j['confirm'] ?? 'none').toString(),
        createdAt =
            DateTime.tryParse('${j['created_at'] ?? ''}')?.toLocal() ?? DateTime.now();

  bool get opened => data != null;
  WalletPurpose? get purpose => WalletPurposeX.parse(data?['p']);
  int get amountCents => (data?['amt'] as num?)?.toInt() ?? 0;
  int? get member => (data?['m'] as num?)?.toInt();
  String get note => (data?['note'] ?? '').toString();
  bool get isVoid => data?['void'] == true;
  DateTime get occurredAt =>
      DateTime.tryParse('${data?['at'] ?? ''}')?.toLocal() ?? createdAt;

  /// Counts in the totals: opened, not waiting for (or refused) a ✓.
  bool get counts => opened && !isVoid && confirm != 'waiting' && confirm != 'no';
}

/// Totals over the entries that count (corrected ones replaced).
class WalletTotals {
  int cash = 0; // what the pot holds now
  int collected = 0; // contributions + money in + repayments
  int spent = 0; // expenses + paid from own pocket
  final Map<int, int> potOwes = {}; // member → the pot owes them
  final Map<int, int> owesPot = {}; // member → they owe the pot
  final Map<int, int> contributed = {}; // member → put in
  int locked = 0; // entries this device can't open yet

  static WalletTotals of(List<WalletEntry> all) {
    final t = WalletTotals();
    for (final e in effective(all)) {
      if (!e.opened) {
        t.locked++;
        continue;
      }
      if (!e.counts) continue;
      final p = e.purpose;
      if (p == null) continue;
      final a = e.amountCents;
      t.cash += p.cashSign * a;
      final m = e.member ?? e.authorId;
      switch (p) {
        case WalletPurpose.contribution:
          t.collected += a;
          if (m != null) t.contributed[m] = (t.contributed[m] ?? 0) + a;
        case WalletPurpose.income:
          t.collected += a;
        case WalletPurpose.repayment:
          t.collected += a;
          if (m != null) t.owesPot[m] = (t.owesPot[m] ?? 0) - a;
        case WalletPurpose.expense:
          t.spent += a;
        case WalletPurpose.advance:
          t.spent += a;
          if (m != null) t.potOwes[m] = (t.potOwes[m] ?? 0) + a;
        case WalletPurpose.refund:
          if (m != null) t.potOwes[m] = (t.potOwes[m] ?? 0) - a;
        case WalletPurpose.loan:
          if (m != null) t.owesPot[m] = (t.owesPot[m] ?? 0) + a;
      }
    }
    t.potOwes.removeWhere((_, v) => v <= 0);
    t.owesPot.removeWhere((_, v) => v <= 0);
    return t;
  }

  /// The entries in force: an entry replaced by a later correction drops
  /// out; the correction itself stands (or cancels it, when `void`).
  static List<WalletEntry> effective(List<WalletEntry> all) {
    final replaced = {for (final e in all) if (e.corrects != null) e.corrects!};
    return [for (final e in all) if (!replaced.contains(e.id)) e];
  }
}

class WalletApiError implements Exception {
  final String message;
  final int status;
  WalletApiError(this.message, this.status);
  @override
  String toString() => message;
}

/// Live news from the server ('our_wallet' socket events, relayed by Home):
/// an open wallet screen reloads when it is about its wallet.
final ValueNotifier<Map<String, dynamic>?> ourWalletEvents = ValueNotifier(null);

class OurWalletService {
  OurWalletService._();

  static Future<Map<String, String>> _headers() async {
    final token = await getToken();
    if (token == null) throw WalletApiError('Signed out', 401);
    return {'Authorization': 'Bearer $token', 'Content-Type': 'application/json'};
  }

  static Future<Uri> _url(String path) async =>
      Uri.parse('${await AppConfig.baseUrl}/our-wallet$path');

  static dynamic _answer(http.Response r) {
    dynamic body;
    try {
      body = jsonDecode(r.body);
    } catch (_) {}
    if (r.statusCode >= 200 && r.statusCode < 300) return body;
    final detail = body is Map ? (body['detail'] ?? '').toString() : '';
    throw WalletApiError(
        detail.isNotEmpty ? detail : "Couldn't reach Our Wallet Diary — try again",
        r.statusCode);
  }

  static Future<dynamic> _get(String path) async {
    final r = await http
        .get(await _url(path), headers: await _headers())
        .timeout(const Duration(seconds: 15));
    return _answer(r);
  }

  static Future<dynamic> _post(String path, [Map<String, dynamic>? body]) async {
    final r = await http
        .post(await _url(path),
            headers: await _headers(), body: jsonEncode(body ?? const {}))
        .timeout(const Duration(seconds: 15));
    return _answer(r);
  }

  // ── state, switch, membership ─────────────────────────────────────────

  /// No answer from the server (no internet, a timeout) — as opposed to the
  /// server saying no. Such work waits on this device ([WalletOutbox]).
  static bool isOffline(Object e) => e is! WalletApiError || e.status == 0;

  // The last copy of each wallet this device saw, for reading it offline.
  // Entries stay sealed as the server sent them (opened with this device's
  // keys when shown); account prefs, so signing out clears them.
  static String _cacheKey(String what, String kind, int ref) =>
      'ow_cache_${what}_${kind}_$ref';

  // The offline copy is re-written only when the wallet actually changed
  // (or its "as of" time is over 10 minutes old), once a burst settles: on
  // Android each save rewrites the WHOLE settings file, and every live
  // update used to re-save the full entry list.
  static final Map<String, (String, DateTime)> _cacheLast = {};

  static Future<void> _cachePut(String key, Object json) async {
    try {
      final v = jsonEncode(json);
      final now = DateTime.now();
      final last = _cacheLast[key];
      if (last != null &&
          last.$1 == v &&
          now.difference(last.$2) < const Duration(minutes: 10)) {
        return;
      }
      _cacheLast[key] = (v, now);
      QuietSave.put(key,
          () => '{"at":${jsonEncode(now.toIso8601String())},"v":$v}');
    } catch (_) {/* best-effort (web storage can be full) */}
  }

  static Future<(DateTime, dynamic)?> _cacheGet(String key) async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(key);
      if (raw == null) return null;
      final m = jsonDecode(raw) as Map;
      return (DateTime.tryParse('${m['at']}') ?? DateTime.now(), m['v']);
    } catch (_) {
      return null;
    }
  }

  /// The last copy of this wallet seen here (state, entries opened on this
  /// device, and when), or null.
  static Future<({Map<String, dynamic> state, List<WalletEntry> entries, DateTime at})?>
      cached(String kind, int ref) async {
    final st = await _cacheGet(_cacheKey('state', kind, ref));
    if (st == null || st.$2 is! Map) return null;
    final state = Map<String, dynamic>.from(st.$2 as Map);
    final out = <WalletEntry>[];
    final en = await _cacheGet(_cacheKey('entries', kind, ref));
    if (state['am_in'] == true && en != null && en.$2 is List) {
      final asked = <String>{};
      final b = Breather();
      for (final e in en.$2 as List) {
        try {
          final w = WalletEntry.fromJson(Map<String, dynamic>.from(e as Map));
          w.data = await _open(w.payload, asked)
              .timeout(const Duration(seconds: 4), onTimeout: () => null);
          out.add(w);
        } catch (_) {}
        await b.breathe();
      }
    }
    return (state: state, entries: out, at: st.$1);
  }

  // A state read already on its way is joined: one live update refreshes the
  // open wallet screen AND the chat/group menu, both asking for the same
  // state at once. Each caller gets its own copy.
  static final Map<String, Future<Map<String, dynamic>>> _stateReads = {};

  static Future<Map<String, dynamic>> state(String kind, int ref) async {
    final key = '$kind/$ref';
    final f = _stateReads[key] ??= _stateNow(kind, ref).whenComplete(() {
      _stateReads.remove(key);
    });
    return _deepCopy(await f) as Map<String, dynamic>;
  }

  static dynamic _deepCopy(dynamic v) {
    if (v is Map) {
      return <String, dynamic>{
        for (final e in v.entries) '${e.key}': _deepCopy(e.value)
      };
    }
    if (v is List) return [for (final x in v) _deepCopy(x)];
    return v;
  }

  static Future<Map<String, dynamic>> _stateNow(String kind, int ref) async {
    final s = Map<String, dynamic>.from(await _get('/$kind/$ref') as Map);
    _cachePut(_cacheKey('state', kind, ref), s);
    if (kind == 'group') {
      groupStates.value = {...groupStates.value, ref: s};
      _checkedAt[ref] = DateTime.now();
    } else if (kind == 'pair') {
      pairStates.value = {...pairStates.value, ref: s};
      _pairCheckedAt[ref] = DateTime.now();
    }
    return s;
  }

  /// The last known state of the wallet I share with each friend (for the
  /// chat's ⋯ menu).
  static final ValueNotifier<Map<int, Map<String, dynamic>>> pairStates =
      ValueNotifier(const {});
  static final Map<int, DateTime> _pairCheckedAt = {};

  /// Look it up quietly while that chat is open — at most once a minute.
  static void prefetchPair(int friendId, {bool now = false}) {
    final at = _pairCheckedAt[friendId];
    if (!now && at != null && DateTime.now().difference(at).inSeconds < 60) return;
    _pairCheckedAt[friendId] = DateTime.now();
    state('pair', friendId).catchError((_) => const <String, dynamic>{});
  }

  /// How the chat menu shows it: null = on (normal), else a short note.
  static String? pairMenuNote(int friendId) {
    final s = pairStates.value[friendId];
    if (s == null) return null;
    if (s['other_can_use'] == false) {
      return s['invited'] == true ? 'invited to update' : 'invite to update';
    }
    if (s['enabled'] == true) return null;
    final by = s['proposal_by'];
    if (by == null) return 'start one';
    return by == s['other'] ? 'they asked' : 'waiting';
  }

  static Future<Map<String, dynamic>> pairPropose(int friendId) async =>
      Map<String, dynamic>.from(await _post('/pair/$friendId/propose') as Map);

  static Future<Map<String, dynamic>> pairAnswer(int friendId, bool yes) async =>
      Map<String, dynamic>.from(
          await _post('/pair/$friendId/answer', {'yes': yes}) as Map);

  static Future<Map<String, dynamic>> pairWithdraw(int friendId) async =>
      Map<String, dynamic>.from(await _post('/pair/$friendId/withdraw') as Map);

  /// Their Aluta can't show it yet: invite them to update, for this reason
  /// (it also counts as proposing).
  static Future<Map<String, dynamic>> pairInviteUpdate(int friendId) async =>
      Map<String, dynamic>.from(
          await _post('/pair/$friendId/invite-update') as Map);

  static Future<Map<String, dynamic>> pairStop(int friendId) async =>
      Map<String, dynamic>.from(await _post('/pair/$friendId/stop') as Map);

  /// The last known state of each group's wallet (for the group menu: an
  /// item greyed out for someone who isn't in, or while it's off).
  static final ValueNotifier<Map<int, Map<String, dynamic>>> groupStates =
      ValueNotifier(const {});
  static final Map<int, DateTime> _checkedAt = {};

  /// Look it up quietly when a group is on screen — at most once a minute.
  static void prefetchGroup(int cid) {
    final at = _checkedAt[cid];
    if (at != null && DateTime.now().difference(at).inSeconds < 60) return;
    _checkedAt[cid] = DateTime.now();
    state('group', cid).catchError((_) => const <String, dynamic>{});
  }

  /// Look it up now (a wallet event about this group just came in).
  static void refreshGroup(int cid) {
    _checkedAt[cid] = DateTime.now();
    state('group', cid).catchError((_) => const <String, dynamic>{});
  }

  /// How the group menu shows the wallet for [cid]: null = normal.
  static String? groupMenuNote(int cid) {
    final s = groupStates.value[cid];
    if (s == null) return null;
    if (s['enabled'] != true) return s['is_admin'] == true ? 'turn on' : 'off';
    if (s['am_in'] != true) return s['my_request'] != null ? 'asked' : 'ask to join';
    return null;
  }

  static Future<Map<String, dynamic>> setEnabled(int cid, bool on) async =>
      Map<String, dynamic>.from(await _post('/group/$cid/enable', {'on': on}) as Map);

  /// Invite the group's members on an older Aluta to update (`invited_now`
  /// in the answer says how many were invited just now).
  static Future<Map<String, dynamic>> groupInviteUpdates(int cid) async =>
      Map<String, dynamic>.from(await _post('/group/$cid/invite-updates') as Map);

  static Future<Map<String, dynamic>> leave(int cid) async =>
      Map<String, dynamic>.from(await _post('/group/$cid/leave') as Map);

  static Future<Map<String, dynamic>> remove(int cid, int uid) async =>
      Map<String, dynamic>.from(
          await _post('/group/$cid/members/$uid/remove') as Map);

  static Future<Map<String, dynamic>> askToJoin(int cid) async =>
      Map<String, dynamic>.from(await _post('/group/$cid/request') as Map);

  static Future<Map<String, dynamic>> withdraw(int requestId) async =>
      Map<String, dynamic>.from(
          await _post('/requests/$requestId/withdraw') as Map);

  static Future<Map<String, dynamic>> vote(int requestId, bool yes) async =>
      Map<String, dynamic>.from(
          await _post('/requests/$requestId/vote', {'yes': yes}) as Map);

  // ── entries ───────────────────────────────────────────────────────────

  /// Every entry, opened where this device holds the key.
  static Future<List<WalletEntry>> entries(String kind, int ref) async {
    final out = <WalletEntry>[];
    final raw = <Object?>[];
    var after = 0;
    while (true) {
      final j = await _get('/$kind/$ref/entries?after=$after&limit=500') as Map;
      raw.addAll(j['entries'] as List? ?? const []);
      final page = [
        for (final e in (j['entries'] as List? ?? const []))
          WalletEntry.fromJson(Map<String, dynamic>.from(e as Map)),
      ];
      out.addAll(page);
      if (page.length < 500) break;
      after = page.last.id;
    }
    _cachePut(_cacheKey('entries', kind, ref), raw);
    final asked = <String>{};
    final b = Breather(); // hundreds of entries: the screen keeps drawing
    for (final e in out) {
      e.data = await _open(e.payload, asked);
      await b.breathe();
    }
    return out;
  }

  static final Map<String, Map<String, dynamic>> _opened = {};

  static Future<Map<String, dynamic>?> _open(String sealed, Set<String> asked) async {
    final hit = _opened[sealed];
    if (hit != null) return hit;
    if (!SealScope.isSealed(sealed)) return null;
    try {
      final t = await SealSpace.instance.open(sealed, asked: asked);
      if (SealScope.isSealed(t) ||
          t == SealSpace.waitingForKey ||
          t == SealSpace.unlockFailed) {
        return null;
      }
      final d = jsonDecode(t);
      if (d is! Map) return null;
      return _opened[sealed] = Map<String, dynamic>.from(d);
    } catch (_) {
      return null;
    }
  }

  /// Sign-out: nothing opened (or known about another account) stays.
  static void forget() {
    _cacheLast.clear();
    _opened.clear();
    _checkedAt.clear();
    _pairCheckedAt.clear();
    groupStates.value = const {};
    pairStates.value = const {};
  }

  /// [data] sealed for this wallet: a group's key for a group, the bond's
  /// key for Our Space ([spaceMembers]: me + partner, used when the Space's
  /// key isn't loaded on this device yet). Never returns it readable.
  static Future<String> _seal(String kind, int ref, Map<String, dynamic> data,
      {List<int>? spaceMembers}) async {
    final text = jsonEncode(data);
    String sealed;
    if (kind == 'group') {
      final members = await ApiService().groupMembers(ref);
      if (members == null) {
        throw WalletApiError("Couldn't check the group's members — try again", 0);
      }
      sealed = await SealSpace.instance.sealGroup(ref, members, text, stay: true);
    } else if (kind == 'pair') {
      // The two of us — the same key as our Our Space when we're bonded.
      final me = await SealIngress.myUid();
      if (me == null) throw WalletApiError('Signed out', 401);
      sealed = await SealSpace.instance.seal(<int>[me, ref], text, stay: true);
    } else {
      try {
        sealed = await SealSpace.instance.sealForSpace(ref, text);
      } on SealSpaceNotReady {
        if (spaceMembers == null || spaceMembers.length < 2) rethrow;
        sealed = await SealSpace.instance.seal(spaceMembers, text, stay: true);
      }
    }
    if (!SealScope.isSealed(sealed)) {
      throw WalletApiError("Couldn't lock this entry — try again", 0);
    }
    _opened[sealed] = data;
    return sealed;
  }

  /// Post an entry. [corrects]: the entry it replaces. [voided]: it cancels
  /// [corrects] instead.
  static Future<WalletEntry> add(
    String kind,
    int ref, {
    required WalletPurpose purpose,
    required int amountCents,
    int? member,
    String note = '',
    DateTime? at,
    int? corrects,
    bool voided = false,
    List<int>? spaceMembers,
  }) async {
    final me = await SealIngress.myUid();
    final data = <String, dynamic>{
      'v': 1,
      'p': purpose.name,
      'amt': amountCents,
      if (purpose.hasMember && member != null) 'm': member,
      if (note.trim().isNotEmpty) 'note': note.trim(),
      'at': (at ?? DateTime.now()).toUtc().toIso8601String(),
      if (voided) 'void': true,
    };
    String sealed;
    try {
      sealed = await _seal(kind, ref, data, spaceMembers: spaceMembers);
    } on WalletApiError {
      rethrow;
    } catch (_) {
      throw WalletApiError(
          "Couldn't lock this entry right now — check your connection and try again",
          0);
    }
    final tag = purpose.hasMember && member != null ? member : null;
    final j = await _post('/$kind/$ref/entries', {
      'payload': sealed,
      'tagged_user_id': ?tag,
      'needs_ok': tag != null && tag != me && purpose.needsTheirOk && !voided,
      'corrects': ?corrects,
    });
    return WalletEntry.fromJson(Map<String, dynamic>.from(j as Map))..data = data;
  }

  /// A gentle nudge to members who haven't contributed this month (the
  /// server only learns who to nudge, never amounts). How many were told.
  static Future<int> remind(String kind, int ref, List<int> userIds) async {
    final r = await _post('/$kind/$ref/remind', {'user_ids': userIds});
    return ((r is Map ? r['reminded'] : 0) as num?)?.toInt() ?? 0;
  }

  static Future<void> confirm(int entryId, bool ok) =>
      _post('/entries/$entryId/confirm', {'ok': ok});
}
