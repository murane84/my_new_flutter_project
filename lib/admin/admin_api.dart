import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'admin_key.dart';

class AdminApiException implements Exception {
  AdminApiException(this.status, this.message);
  final int status;
  final String message;

  @override
  String toString() => message;
}

/// Talks to /admin/api. Every call after sign-in carries the admin session
/// token AND a signature from this device's key over
/// METHOD\nPATH\nTS\nNONCE\nSHA256(BODY) — the server refuses anything else.
/// The session token is kept for THIS browser tab only (sessionStorage): a
/// refresh keeps you signed in, closing the tab or the browser signs you out.
/// A copied token is still useless without this device's non-extractable key,
/// and the server's idle timeout, sign-out and "Lock admin" end it as before.
class AdminApi {
  AdminApi._();
  static final AdminApi instance = AdminApi._();

  /// Same origin as the page by default; `--dart-define=ADMIN_API=https://…`
  /// for local development against the live server.
  static const String _override = String.fromEnvironment('ADMIN_API');

  String get origin => _override.isNotEmpty ? _override : Uri.base.origin;

  String? _token;
  bool get signedIn => _token != null;

  // ── This-tab session (sessionStorage) ─────────────────────────────────────

  static const String _kTab = 'aluta_admin_session_v1';

  JSObject? get _tabStore {
    try {
      return globalContext.getProperty<JSObject?>('sessionStorage'.toJS);
    } catch (_) {
      return null;
    }
  }

  /// Keeps the signed-in session for this tab (called on entering the admin).
  void remember(Map<String, dynamic> session) {
    final t = _token;
    if (t == null) return;
    try {
      _tabStore?.callMethod<JSAny?>('setItem'.toJS, _kTab.toJS,
          jsonEncode({'token': t, 'session': session}).toJS);
    } catch (_) {}
  }

  /// The session saved for this tab, with its token loaded — or null.
  Map<String, dynamic>? restore() {
    try {
      final raw = _tabStore?.callMethod<JSString?>('getItem'.toJS, _kTab.toJS);
      if (raw == null) return null;
      final m = jsonDecode(raw.toDart);
      if (m is! Map) return null;
      final t = m['token'];
      final s = m['session'];
      if (t is! String || t.isEmpty || s is! Map) return null;
      _token = t;
      touch();
      return s.cast<String, dynamic>();
    } catch (_) {
      return null;
    }
  }

  void _dropTab() {
    try {
      _tabStore?.callMethod<JSAny?>('removeItem'.toJS, _kTab.toJS);
    } catch (_) {}
  }

  /// Fires when the server ends the session (idle, revoked, locked).
  final ValueNotifier<String?> sessionEnded = ValueNotifier<String?>(null);

  DateTime lastInteraction = DateTime.now();
  void touch() => lastInteraction = DateTime.now();
  bool get userIdle =>
      DateTime.now().difference(lastInteraction) > const Duration(minutes: 12);

  final _rnd = Random.secure();
  String _nonce() =>
      List.generate(16, (_) => _rnd.nextInt(256).toRadixString(16).padLeft(2, '0'))
          .join();

  Map<String, dynamic> _decode(http.Response r) {
    Map<String, dynamic> body = {};
    try {
      final d = jsonDecode(utf8.decode(r.bodyBytes));
      if (d is Map<String, dynamic>) body = d;
    } catch (_) {}
    if (r.statusCode >= 400) {
      final detail = body['detail'];
      String msg;
      if (detail is String) {
        msg = detail;
      } else if (detail is List && detail.isNotEmpty) {
        msg = 'Please check the form (${detail.length} problem(s)).';
      } else {
        msg = 'Request failed (${r.statusCode})';
      }
      throw AdminApiException(r.statusCode, msg);
    }
    return body;
  }

  Future<Map<String, dynamic>> _postPlain(
      String path, Map<String, dynamic> body) async {
    final r = await http
        .post(Uri.parse('$origin$path'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(body))
        .timeout(const Duration(seconds: 25));
    return _decode(r);
  }

  // ── Sign-in ───────────────────────────────────────────────────────────────

  /// Whether first-device setup (the bootstrap code) is still possible.
  /// False once any admin device is trusted — or if the server can't be asked.
  Future<bool> setupOpen() async {
    try {
      final r = await http
          .get(Uri.parse('$origin/admin/api/setup-status'))
          .timeout(const Duration(seconds: 10));
      return _decode(r)['setup_open'] == true;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>> login({
    required String email,
    required String password,
    String? deviceName,
    String? bootstrapCode,
    String? recoveryCode,
  }) async {
    final pub = await AdminKey.publicKey();
    return _postPlain('/admin/api/login', {
      'email': email,
      'password': password,
      'public_key': pub,
      if (deviceName != null && deviceName.isNotEmpty) 'device_name': deviceName,
      if (bootstrapCode != null && bootstrapCode.isNotEmpty)
        'bootstrap_code': bootstrapCode,
      if (recoveryCode != null && recoveryCode.isNotEmpty)
        'recovery_code': recoveryCode,
    });
  }

  /// Answers a login challenge with this device's signature → session.
  Future<Map<String, dynamic>> verify(String challengeId, String nonce) async {
    final sig = await AdminKey.sign('login\n$nonce');
    final out = await _postPlain('/admin/api/login/verify',
        {'challenge_id': challengeId, 'signature': sig});
    _token = out['token'] as String?;
    sessionEnded.value = null;
    touch();
    return out;
  }

  Future<String> poll(int deviceId) async {
    final ts = DateTime.now().millisecondsSinceEpoch;
    final sig = await AdminKey.sign('poll\n$deviceId\n$ts');
    final out = await _postPlain('/admin/api/device/poll',
        {'device_id': deviceId, 'ts': ts, 'signature': sig});
    return (out['status'] ?? 'pending').toString();
  }

  // ── Signed requests ───────────────────────────────────────────────────────

  // At most 6 requests in flight: the first load asks for ~25 things at
  // once, and the server shares a small pool of database connections with
  // every phone. The rest wait their turn here.
  static const _maxInFlight = 6;
  int _inFlight = 0;
  final _waiting = <Completer<void>>[];

  Future<Map<String, dynamic>> _signed(String method, String path,
      [Map<String, dynamic>? body]) async {
    if (_inFlight >= _maxInFlight) {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    _inFlight++;
    try {
      return await _signedNow(method, path, body);
    } finally {
      _inFlight--;
      if (_waiting.isNotEmpty) _waiting.removeAt(0).complete();
    }
  }

  Future<Map<String, dynamic>> _signedNow(String method, String path,
      [Map<String, dynamic>? body]) async {
    final token = _token;
    if (token == null) throw AdminApiException(401, 'Please sign in');
    final raw = body == null ? '' : jsonEncode(body);
    final ts = DateTime.now().millisecondsSinceEpoch.toString();
    final nonce = _nonce();
    final hash = await AdminKey.sha256Hex(raw);
    final sig = await AdminKey.sign([method, path, ts, nonce, hash].join('\n'));
    final headers = {
      'Authorization': 'Admin $token',
      'X-Admin-Ts': ts,
      'X-Admin-Nonce': nonce,
      'X-Admin-Sig': sig,
      if (body != null) 'Content-Type': 'application/json',
    };
    final uri = Uri.parse('$origin$path');
    final http.Response r;
    try {
      if (method == 'GET') {
        r = await http.get(uri, headers: headers).timeout(const Duration(seconds: 25));
      } else {
        r = await http
            .post(uri, headers: headers, body: raw)
            .timeout(const Duration(seconds: 25));
      }
    } catch (e) {
      // A slow server or a dropped connection: every page shows it and
      // stops loading (it used to throw past the pages' error handling,
      // which left them on the loading skeleton forever).
      throw AdminApiException(
          0,
          e is TimeoutException
              ? 'The server took too long to answer — pull down to try again.'
              : "Couldn't reach the server — check the connection and pull down to try again.");
    }
    try {
      return _decode(r);
    } on AdminApiException catch (e) {
      if (e.status == 401 || e.status == 423) {
        _token = null;
        _dropTab();
        sessionEnded.value = e.message;
      }
      rethrow;
    }
  }

  Future<Map<String, dynamic>> get(String path) => _signed('GET', path);

  Future<Map<String, dynamic>> post(String path,
          [Map<String, dynamic>? body]) =>
      _signed('POST', path, body ?? const <String, dynamic>{});

  Future<void> logout() async {
    try {
      await post('/admin/api/logout');
    } catch (_) {}
    _token = null;
    _dropTab();
  }

  void forget() {
    _token = null;
    _dropTab();
  }
}
