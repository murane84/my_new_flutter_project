import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../screens/api_service.dart';
import 'our_wallet_service.dart';

/// Wallet work done without internet waits here, on this device, and goes
/// out by itself once the connection is back:
///
/// * an Our Wallet Diary entry (new, a correction, a cancel) and a ✓ / ✗,
/// * a "Report a problem" or an unread-format report to the back office.
///
/// Kept in account prefs (gone with sign-out, like the wallets' own copies),
/// tried again when the network comes back, when Aluta comes to the front,
/// and every minute while anything waits. When some went through,
/// [onProcessed] tells the person ("You're back online — 2 entries saved"),
/// with where to land: the saved entry, to check it, correct it or report
/// it. Anything the server refuses stays here, marked, until it's fixed or
/// dropped in its wallet.
class WalletOutbox with WidgetsBindingObserver {
  WalletOutbox._();
  static final WalletOutbox _i = WalletOutbox._();

  static const _key = 'wallet_outbox_v1';

  /// Everything waiting (newest last). Wallet pages show theirs.
  static final ValueNotifier<List<Map<String, dynamic>>> items =
      ValueNotifier(const []);

  /// Set by Home: some waiting work just went through (or was refused).
  /// [done]: one map per item — t (entry | confirm | report), kind, ref,
  /// entry_id (entries), ok, error (refused).
  static void Function(List<Map<String, dynamic>> done)? onProcessed;

  static bool _started = false;
  static bool _flushing = false;
  static Timer? _timer;
  static StreamSubscription<List<ConnectivityResult>>? _net;

  static Future<void> start() async {
    if (_started) return;
    _started = true;
    await _load();
    try {
      WidgetsBinding.instance.addObserver(_i);
    } catch (_) {}
    _net = Connectivity().onConnectivityChanged.listen((r) {
      if (r.any((x) => x != ConnectivityResult.none)) {
        // A moment for the connection to settle.
        Future.delayed(const Duration(seconds: 2), flush);
      }
    });
    _tick();
    unawaited(flush());
  }

  /// Signing out: nothing of this account left waiting here.
  static Future<void> stop() async {
    _started = false;
    _timer?.cancel();
    _timer = null;
    await _net?.cancel();
    _net = null;
    try {
      WidgetsBinding.instance.removeObserver(_i);
    } catch (_) {}
    items.value = const [];
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(flush());
  }

  static void _tick() {
    _timer?.cancel();
    _timer = null;
    if (!_started || items.value.every((e) => e['error'] != null)) return;
    _timer = Timer(const Duration(minutes: 1), () async {
      await flush();
      _tick();
    });
  }

  static Future<void> _load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_key);
      if (raw == null) return;
      items.value = [
        for (final e in jsonDecode(raw) as List)
          Map<String, dynamic>.from(e as Map)
      ];
    } catch (_) {}
  }

  static Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (items.value.isEmpty) {
        await p.remove(_key);
      } else {
        await p.setString(_key, jsonEncode(items.value));
      }
    } catch (_) {}
  }

  static Future<void> _add(Map<String, dynamic> item) async {
    if (!_started) await start();
    items.value = [
      ...items.value,
      {
        'id': '${DateTime.now().microsecondsSinceEpoch}',
        'made': DateTime.now().toIso8601String(),
        ...item,
      }
    ];
    await _save();
    _tick();
  }

  /// An Our Wallet Diary entry that couldn't go out (see
  /// [OurWalletService.add] for the fields).
  static Future<void> addEntry(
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
  }) =>
      _add({
        't': 'entry',
        'kind': kind,
        'ref': ref,
        'p': purpose.name,
        'amt': amountCents,
        'm': ?member,
        if (note.trim().isNotEmpty) 'note': note.trim(),
        'at': (at ?? DateTime.now()).toUtc().toIso8601String(),
        'corrects': ?corrects,
        if (voided) 'void': true,
        'sm': ?spaceMembers,
      });

  static Future<void> addConfirm(String kind, int ref, int entryId, bool ok) =>
      _add({'t': 'confirm', 'kind': kind, 'ref': ref, 'entry': entryId, 'ok': ok});

  /// A report to the back office (Help & feedback) sent without internet.
  static Future<void> addReport({
    required String message,
    required String kind,
    String? area,
    String? platform,
    String? appVersion,
    String? context,
  }) =>
      _add({
        't': 'report',
        'message': message,
        'fkind': kind,
        'area': ?area,
        'platform': ?platform,
        'app_version': ?appVersion,
        'context': ?context,
      });

  /// [ApiService.sendFeedback]'s answer when nothing reached the server.
  static bool noConnection(String? err) =>
      err != null && err.startsWith('No connection');

  /// This wallet's waiting entries (for its page).
  static List<Map<String, dynamic>> entriesFor(String kind, int ref) => [
        for (final e in items.value)
          if (e['t'] == 'entry' && e['kind'] == kind && '${e['ref']}' == '$ref') e
      ];

  /// Drop one (a refused entry the person gave up on).
  static Future<void> drop(String id) async {
    items.value = [for (final e in items.value) if (e['id'] != id) e];
    await _save();
  }

  /// Try again now: one by one, in order; stops at the first one that still
  /// finds no internet.
  static Future<void> flush() async {
    if (_flushing || !_started || items.value.isEmpty) return;
    _flushing = true;
    final done = <Map<String, dynamic>>[];
    try {
      for (final item in List<Map<String, dynamic>>.of(items.value)) {
        if (item['error'] != null) continue; // refused: waits for the person
        final t = item['t'];
        try {
          if (t == 'entry') {
            final purpose = WalletPurposeX.parse(item['p']);
            if (purpose == null) throw WalletApiError('Unknown entry', 400);
            final e = await OurWalletService.add(
              '${item['kind']}',
              (item['ref'] as num).toInt(),
              purpose: purpose,
              amountCents: (item['amt'] as num).toInt(),
              member: (item['m'] as num?)?.toInt(),
              note: '${item['note'] ?? ''}',
              at: DateTime.tryParse('${item['at'] ?? ''}'),
              corrects: (item['corrects'] as num?)?.toInt(),
              voided: item['void'] == true,
              spaceMembers: (item['sm'] as List?)
                  ?.map((x) => (x as num).toInt())
                  .toList(),
            );
            done.add({
              't': 'entry',
              'kind': item['kind'],
              'ref': item['ref'],
              'entry_id': e.id,
              'void': item['void'] == true,
            });
          } else if (t == 'confirm') {
            await OurWalletService.confirm(
                (item['entry'] as num).toInt(), item['ok'] == true);
            done.add({
              't': 'confirm',
              'kind': item['kind'],
              'ref': item['ref'],
              'entry_id': item['entry'],
            });
          } else if (t == 'report') {
            final err = await ApiService().sendFeedback(
              message: '${item['message']}',
              kind: '${item['fkind'] ?? 'problem'}',
              area: item['area'] as String?,
              platform: item['platform'] as String?,
              appVersion: item['app_version'] as String?,
              context: item['context'] as String?,
            );
            if (err != null) {
              // sendFeedback answers in words; a network one keeps it waiting.
              if (noConnection(err)) break;
              throw WalletApiError(err, 400);
            }
            done.add({'t': 'report'});
          }
          items.value = [for (final e in items.value) if (e['id'] != item['id']) e];
          await _save();
        } catch (e) {
          if (OurWalletService.isOffline(e)) break; // still no internet
          // Refused: kept, marked, shown in its wallet to fix or drop.
          final msg = e is WalletApiError ? e.message : '$e';
          items.value = [
            for (final x in items.value)
              if (x['id'] == item['id']) {...x, 'error': msg} else x
          ];
          await _save();
          done.add({
            't': t,
            'kind': item['kind'],
            'ref': item['ref'],
            'error': msg,
          });
        }
      }
    } finally {
      _flushing = false;
    }
    _tick();
    if (done.isNotEmpty) {
      ourWalletEvents.value = {'refresh_all': true};
      onProcessed?.call(done);
    }
  }
}
