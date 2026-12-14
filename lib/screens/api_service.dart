import 'dart:async';
import 'dart:convert';
import 'dart:io' show File;
import 'package:path_provider/path_provider.dart' show getTemporaryDirectory;
import '../utils/net.dart' as http;
import '../services/install_id.dart';
import 'package:http_parser/http_parser.dart' show MediaType;
import 'package:logger/logger.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'token_helper.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'user.dart';
import '../utils/app_config.dart';
import '../utils/session_events.dart';
import '../utils/this_device.dart';
import '../services/biometric_service.dart';
import '../services/story_posting.dart';
import '../services/media_store.dart';
import '../e2ee/seal_media.dart';
import '../e2ee/seal_ingress.dart';
import '../e2ee/seal_keystore.dart' show SealKeyStore;
import '../e2ee/seal_messenger.dart' show SealPayload, SealPeerAway;
import '../e2ee/seal_space.dart';
import '../main.dart' show navigatorKey;
import '../utils/toast_helper.dart' show showToast, ToastType;
import '../e2ee/seal_polls.dart';
import '../e2ee/seal_scope.dart';
import '../e2ee/seal_primitives.dart' show SealError;
import 'chat/song_cache.dart';
import '../services/password_check.dart';

final _logger = Logger();

/// 🔒 The server refused a group write sealed for members who changed since
/// this phone last looked (or with a big group's key that moved on).
class KeyMovedOn implements Exception {}

class ApiService {
  Future<String> get _baseUrl => AppConfig.baseUrl;

  // ── One read, shared ────────────────────────────────────────────────────
  // At start-up the opening screen and Home both ask for the friend list,
  // groups, spaces and stories within a second or two. During the first
  // 15 s of a run only, a list read that is still on its way, or began under
  // 3 s ago, is shared instead of asked again (no second download, no second
  // unlock of sealed names). Each caller gets its own copy, so changing one
  // never touches another's. After start-up every read goes to the server,
  // so a change you just made is never hidden by an older answer.
  static final DateTime _runStarted = DateTime.now();

  static Future<List<Map<String, dynamic>>> _shareList(
      String key, Future<List<Map<String, dynamic>>> Function() read) async {
    final rows = await _shareRead<List<Map<String, dynamic>>>(key, read);
    return [for (final r in rows) _copyMap(r)];
  }

  static Future<Map<String, dynamic>> _shareMap(
      String key, Future<Map<String, dynamic>> Function() read) async {
    return _copyMap(await _shareRead<Map<String, dynamic>>(key, read));
  }

  static final Map<String, (DateTime, Future<Object>)> _sharedAny = {};

  static Future<T> _shareRead<T extends Object>(
      String key, Future<T> Function() read) {
    final now = DateTime.now();
    if (now.difference(_runStarted) > const Duration(seconds: 15)) {
      _sharedAny.clear();
      return read();
    }
    final hit = _sharedAny[key];
    if (hit != null &&
        now.difference(hit.$1) < const Duration(seconds: 3) &&
        hit.$2 is Future<T>) {
      return hit.$2 as Future<T>;
    }
    final f = read();
    _sharedAny[key] = (now, f);
    // A failed read is never handed to the next caller.
    f.then((_) {}, onError: (_) {
      if (identical(_sharedAny[key]?.$2, f)) _sharedAny.remove(key);
    });
    return f;
  }

  static Map<String, dynamic> _copyMap(Map<String, dynamic> m) =>
      {for (final e in m.entries) e.key: _copyValue(e.value)};

  static dynamic _copyValue(dynamic v) {
    if (v is Map<String, dynamic>) return _copyMap(v);
    if (v is Map) return {for (final e in v.entries) e.key: _copyValue(e.value)};
    if (v is List) return [for (final x in v) _copyValue(x)];
    return v;
  }

  Map<String, String> _authHeaders(String token) => {
    'Authorization': 'Bearer $token',
    'Content-Type': 'application/json',
    // 🔒 This Aluta opens sealed group messages: send them as they are (an
    // older one gets an "update Aluta" note in place of the lock's code).
    'X-Aluta-Seal': '1',
    // Which Aluta this is: the server answers every build in a form it can
    // show (an older one gets the older form or a clear note — compat.py).
    'X-Aluta-Build': ?_clientBuild,
    // This install's own random id (services/install_id.dart): accounts used
    // on one install count as one person when people agree on shared things.
    'X-Aluta-Install': ?InstallId.cached,
  };

  static String? _clientBuild;

  /// My Aluta membership: member number, Founding Circle, who invited me,
  /// invites left — or null when it can't be fetched. Cached per session.
  static Map<String, dynamic>? _membership;
  Future<Map<String, dynamic>?> myMembership({bool fresh = false}) async {
    if (_membership != null && !fresh) return _membership;
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http
          .get(Uri.parse('${await _baseUrl}/users/me/membership'),
              headers: _authHeaders(token))
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode != 200) return null;
      final d = jsonDecode(resp.body);
      if (d is Map<String, dynamic>) _membership = d;
      return _membership;
    } catch (_) {
      return null;
    }
  }

  /// My invite code to share (one open at a time), or the server's reason
  /// when I can't invite more right now (`{'error': …}`).
  Future<Map<String, dynamic>?> myInviteCode() async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
          Uri.parse('${await _baseUrl}/users/me/invites'),
          headers: _authHeaders(token));
      final d = _tryDecode(resp.body);
      if (resp.statusCode == 200 && d != null) return d;
      return {'error': (d?['detail'] ?? 'Couldn’t make an invite').toString()};
    } catch (_) {
      return null;
    }
  }

  /// Who invited with [code] (their first name), or null when the code isn't
  /// open. Before signing in (the registration screen).
  Future<String?> inviteFrom(String code) async {
    try {
      final resp = await http
          .get(Uri.parse('${await _baseUrl}/invites/'
              '${Uri.encodeComponent(code.trim())}'))
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode != 200) return null;
      final f = (_tryDecode(resp.body)?['from'] ?? '').toString().trim();
      return f.isEmpty ? null : f;
    } catch (_) {
      return null;
    }
  }

  /// Who brought me to Aluta (their name), if anyone did.
  Future<String?> myInviterName() async => (await myInviter())?.name;

  /// Who brought me to Aluta: their name and photo (relative URL; null when
  /// they have none, or an older server doesn't say).
  Future<({String name, String? avatar})?> myInviter() async {
    final m = await myMembership();
    final n = (m?['invited_by_name'] ?? '').toString().trim();
    if (n.isEmpty) return null;
    final a = (m?['invited_by_avatar'] ?? '').toString().trim();
    return (name: n, avatar: a.isEmpty ? null : a);
  }

  /// Start-up: this install's build number, for [_authHeaders].
  static Future<void> warmClientBuild() async {
    try {
      final b = (await PackageInfo.fromPlatform()).buildNumber.trim();
      if (int.tryParse(b) != null) _clientBuild = b;
    } catch (_) {}
  }

  // Delegates to the platform-aware token store (web-safe).
  Future<String?> _getToken() async => getToken();

  /// This device's end-to-end id (null until its keys exist).
  Future<String?> _sealDeviceId() async {
    try {
      await SealKeyStore.instance.load();
      return SealKeyStore.instance.deviceIdOrNull;
    } catch (_) {
      return null;
    }
  }

  String _platformName() {
    if (kIsWeb) return 'web';
    return defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android';
  }

  /// Register this device's FCM token so the backend can push
  /// message/call notifications when the app is backgrounded or closed.
  Future<bool> saveDeviceToken(String token) async {
    try {
      final t = await _getToken();
      if (t == null) return false;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/devices/token'),
        headers: _authHeaders(t),
        body: jsonEncode({
          'token': token,
          'platform': _platformName(),
          // 🔒 So each push carries this phone's own sealed copy.
          'seal_device': ?await _sealDeviceId(),
        }),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.e('saveDeviceToken exception: $e');
      return false;
    }
  }

  /// Unregister this device's FCM token (on logout) so it stops receiving the
  /// account's pushes. Best-effort.
  Future<void> deleteDeviceToken(String token) async {
    try {
      final t = await _getToken();
      if (t == null) return;
      await http.delete(
        Uri.parse('${await _baseUrl}/devices/token'),
        headers: _authHeaders(t),
        body: jsonEncode({'token': token}),
      );
    } catch (e) {
      _logger.e('deleteDeviceToken exception: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Two-factor authentication + password recovery (TOTP / Google Authenticator)
  // ---------------------------------------------------------------------------

  /// Whether authenticator 2FA is currently enabled for the signed-in user.
  Future<bool> twoFactorStatus() async {
    try {
      final t = await _getToken();
      if (t == null) return false;
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/auth/2fa/status'),
        headers: _authHeaders(t),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return (_tryDecode(resp.body)?['enabled'] ?? false) == true;
      }
    } catch (e) {
      _logger.e('twoFactorStatus exception: $e');
    }
    return false;
  }

  /// Begin authenticator enrollment. Returns {secret, otpauth_uri} to render as
  /// a QR. Not active until [twoFactorVerify] confirms a code.
  Future<Map<String, dynamic>> twoFactorSetup() async {
    try {
      final t = await _getToken();
      if (t == null) {
        return {'success': false, 'message': 'Please sign in again.'};
      }
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/auth/2fa/setup'),
        headers: _authHeaders(t),
      );
      final body = _tryDecode(resp.body);
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return {
          'success': true,
          'secret': body?['secret'] ?? '',
          'otpauth_uri': body?['otpauth_uri'] ?? '',
        };
      }
      return {
        'success': false,
        'message': body?['detail'] ?? 'Could not start setup.',
      };
    } catch (e) {
      _logger.e('twoFactorSetup exception: $e');
      return {'success': false, 'message': 'Network error. Check your connection.'};
    }
  }

  /// Confirm the first authenticator code, turning 2FA on.
  Future<Map<String, dynamic>> twoFactorVerify(String code) async {
    try {
      final t = await _getToken();
      if (t == null) {
        return {'success': false, 'message': 'Please sign in again.'};
      }
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/auth/2fa/verify'),
        headers: _authHeaders(t),
        body: jsonEncode({'code': code}),
      );
      final body = _tryDecode(resp.body);
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return {'success': true};
      }
      return {
        'success': false,
        'message': body?['detail'] ?? 'Invalid or expired code.',
      };
    } catch (e) {
      _logger.e('twoFactorVerify exception: $e');
      return {'success': false, 'message': 'Network error. Check your connection.'};
    }
  }

  /// Turn 2FA off — prove ownership with a current [code] OR the account
  /// [password].
  Future<Map<String, dynamic>> twoFactorDisable({
    String? code,
    String? password,
  }) async {
    try {
      final t = await _getToken();
      if (t == null) {
        return {'success': false, 'message': 'Please sign in again.'};
      }
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/auth/2fa/disable'),
        headers: _authHeaders(t),
        body: jsonEncode({
          if (code != null && code.isNotEmpty) 'code': code,
          if (password != null && password.isNotEmpty) 'password': password,
        }),
      );
      final body = _tryDecode(resp.body);
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return {'success': true};
      }
      return {
        'success': false,
        'message': body?['detail'] ?? 'Could not turn off 2FA.',
      };
    } catch (e) {
      _logger.e('twoFactorDisable exception: $e');
      return {'success': false, 'message': 'Network error. Check your connection.'};
    }
  }

  /// The account password, checked by the server while signed in (the
  /// Wallet Diary lock without a phone lock, and on the web). Changes
  /// nothing. {success} or {success: false, message}.
  Future<Map<String, dynamic>> confirmPassword(String password) async {
    try {
      final t = await _getToken();
      if (t == null) {
        return {'success': false, 'message': 'Please sign in again.'};
      }
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/auth/confirm-password'),
        headers: _authHeaders(t),
        body: jsonEncode({'password': password}),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return {'success': true};
      }
      final body = _tryDecode(resp.body);
      return {
        'success': false,
        'message': body?['detail'] ?? "That password isn't right.",
      };
    } catch (e) {
      // No answer from the server: PasswordCheck uses this device's own check.
      return {'success': false, 'offline': true};
    }
  }

  /// Ask the backend to email a password-reset code. Always resolves to a
  /// generic success (the server never reveals whether the email exists).
  Future<Map<String, dynamic>> requestEmailResetCode(String email) async {
    try {
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/auth/password-reset/request'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'email': email}),
      );
      final body = _tryDecode(resp.body);
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return {
          'success': true,
          'message': body?['message'] ?? 'If that email is registered, a code was sent.',
        };
      }
      return {
        'success': false,
        'message': body?['detail'] ?? 'Could not send a code right now.',
      };
    } catch (e) {
      _logger.e('requestEmailResetCode exception: $e');
      return {'success': false, 'message': 'Network error. Check your connection.'};
    }
  }

  /// Reset a FORGOTTEN password using the emailed code.
  Future<Map<String, dynamic>> resetPasswordWithEmailCode({
    required String email,
    required String code,
    required String newPassword,
  }) async {
    try {
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/auth/password-reset/confirm'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'email': email,
          'code': code,
          'new_password': newPassword,
        }),
      );
      final body = _tryDecode(resp.body);
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return {
          'success': true,
          'message': body?['message'] ?? 'Password updated.',
        };
      }
      return {
        'success': false,
        'message': body?['detail'] ?? 'Invalid or expired code.',
      };
    } catch (e) {
      _logger.e('resetPasswordWithEmailCode exception: $e');
      return {'success': false, 'message': 'Network error. Check your connection.'};
    }
  }

  /// Reset a FORGOTTEN password using the authenticator code (no auth token
  /// needed — the code is the proof of ownership).
  Future<Map<String, dynamic>> resetPasswordWithTotp({
    required String email,
    required String code,
    required String newPassword,
  }) async {
    try {
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/auth/password-reset'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'email': email,
          'code': code,
          'new_password': newPassword,
        }),
      );
      final body = _tryDecode(resp.body);
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return {
          'success': true,
          'message': body?['message'] ?? 'Password updated.',
        };
      }
      return {
        'success': false,
        'message': body?['detail'] ?? 'Could not reset password.',
      };
    } catch (e) {
      _logger.e('resetPasswordWithTotp exception: $e');
      return {'success': false, 'message': 'Network error. Check your connection.'};
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Ozilane Key (auth.ozilane.com) — passwordless identity: link a phone, then
  // recover a password / sign in by approving on the phone. No email or SMS.
  // ─────────────────────────────────────────────────────────────────────────

  /// Is the Ozilane integration configured on the server? (public)
  Future<bool> ozilaneAvailable() async {
    try {
      final resp =
          await http.get(Uri.parse('${await _baseUrl}/auth/ozilane/available'));
      final b = _tryDecode(resp.body);
      return resp.statusCode == 200 && b?['available'] == true;
    } catch (e) {
      _logger.e('ozilaneAvailable exception: $e');
      return false;
    }
  }

  /// Linked-phone status for the signed-in user.
  Future<Map<String, dynamic>> ozilaneStatus() async {
    try {
      final t = await _getToken();
      if (t == null) return {'configured': false, 'enrolled': false};
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/auth/ozilane/status'),
        headers: _authHeaders(t),
      );
      final b = _tryDecode(resp.body);
      if (resp.statusCode >= 200 && resp.statusCode < 300 && b != null) {
        return Map<String, dynamic>.from(b);
      }
      return {'configured': false, 'enrolled': false};
    } catch (e) {
      _logger.e('ozilaneStatus exception: $e');
      return {'configured': false, 'enrolled': false};
    }
  }

  /// Begin linking a phone. On success returns {pairingUri, pairingUrl,
  /// enrollmentId, expiresAt}. [backupCode] proves ownership when re-linking.
  Future<Map<String, dynamic>> ozilaneLinkStart({String? backupCode}) async {
    try {
      final t = await _getToken();
      if (t == null) {
        return {'success': false, 'message': 'Please sign in again.'};
      }
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/auth/ozilane/link/start'),
        headers: _authHeaders(t),
        body: jsonEncode({
          if (backupCode != null && backupCode.isNotEmpty)
            'backup_code': backupCode,
        }),
      );
      final b = _tryDecode(resp.body);
      if (resp.statusCode >= 200 && resp.statusCode < 300 && b != null) {
        return {'success': true, ...Map<String, dynamic>.from(b)};
      }
      return {
        'success': false,
        'message': b?['detail'] ?? 'Could not start linking.',
      };
    } catch (e) {
      _logger.e('ozilaneLinkStart exception: $e');
      return {'success': false, 'message': 'Network error. Check your connection.'};
    }
  }

  /// Poll an enrollment. Returns {status: PENDING|ACTIVE|REVOKED|EXPIRED, ...}.
  Future<Map<String, dynamic>> ozilaneLinkStatus(String enrollmentId) async {
    try {
      final t = await _getToken();
      if (t == null) return {'status': 'ERROR'};
      final resp = await http.get(
        Uri.parse(
            '${await _baseUrl}/auth/ozilane/link/status?enrollment_id=${Uri.encodeQueryComponent(enrollmentId)}'),
        headers: _authHeaders(t),
      );
      final b = _tryDecode(resp.body);
      if (resp.statusCode >= 200 && resp.statusCode < 300 && b != null) {
        return Map<String, dynamic>.from(b);
      }
      return {'status': 'ERROR'};
    } catch (e) {
      _logger.e('ozilaneLinkStatus exception: $e');
      return {'status': 'ERROR'};
    }
  }

  /// Unlink this account's phone.
  Future<bool> ozilaneUnlink() async {
    try {
      final t = await _getToken();
      if (t == null) return false;
      final resp = await http.delete(
        Uri.parse('${await _baseUrl}/auth/ozilane/link'),
        headers: _authHeaders(t),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.e('ozilaneUnlink exception: $e');
      return false;
    }
  }

  // ---- pre-auth: phone-approval recovery + passwordless sign-in ----

  Future<Map<String, dynamic>> _ozStart(String path, String identifier) async {
    try {
      final resp = await http.post(
        Uri.parse('${await _baseUrl}$path'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'identifier': identifier}),
      );
      final b = _tryDecode(resp.body);
      if (resp.statusCode >= 200 && resp.statusCode < 300 && b != null) {
        return {
          'success': true,
          'challenge_id': b['challenge_id'],
          'match_number': b['match_number'],
          'expires_at': b['expires_at'],
        };
      }
      return {'success': false, 'message': b?['detail'] ?? 'Could not start.'};
    } catch (e) {
      _logger.e('_ozStart exception: $e');
      return {'success': false, 'message': 'Network error. Check your connection.'};
    }
  }

  /// Poll a challenge → PENDING | APPROVED | DENIED | EXPIRED | CONSUMED | ERROR.
  Future<String> _ozPoll(String path, String challengeId) async {
    try {
      final resp = await http.get(Uri.parse(
          '${await _baseUrl}$path?challenge_id=${Uri.encodeQueryComponent(challengeId)}'));
      final b = _tryDecode(resp.body);
      if (resp.statusCode >= 200 && resp.statusCode < 300 && b != null) {
        return (b['status'] ?? 'PENDING').toString();
      }
      return 'ERROR';
    } catch (e) {
      _logger.e('_ozPoll exception: $e');
      return 'ERROR';
    }
  }

  Future<Map<String, dynamic>> ozRecoverStart(String identifier) =>
      _ozStart('/auth/ozilane/recover/start', identifier);
  Future<String> ozRecoverStatus(String challengeId) =>
      _ozPoll('/auth/ozilane/recover/status', challengeId);

  Future<Map<String, dynamic>> ozRecoverConfirm({
    required String challengeId,
    required String newPassword,
  }) async {
    try {
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/auth/ozilane/recover/confirm'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(
            {'challenge_id': challengeId, 'new_password': newPassword}),
      );
      final b = _tryDecode(resp.body);
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return {
          'success': true,
          'message': b?['message'] ?? 'Password updated.',
          'email': b?['email'],
        };
      }
      return {
        'success': false,
        'message': b?['detail'] ?? 'Could not reset password.',
      };
    } catch (e) {
      _logger.e('ozRecoverConfirm exception: $e');
      return {'success': false, 'message': 'Network error. Check your connection.'};
    }
  }

  Future<Map<String, dynamic>> _ozCodeReset(
    String path, {
    required String identifier,
    required String code,
    required String newPassword,
  }) async {
    try {
      final resp = await http.post(
        Uri.parse('${await _baseUrl}$path'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'identifier': identifier,
          'code': code,
          'new_password': newPassword,
        }),
      );
      final b = _tryDecode(resp.body);
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return {
          'success': true,
          'message': b?['message'] ?? 'Password updated.',
          'email': b?['email'],
        };
      }
      return {
        'success': false,
        'message': b?['detail'] ?? 'Invalid or expired code.',
      };
    } catch (e) {
      _logger.e('_ozCodeReset exception: $e');
      return {'success': false, 'message': 'Network error. Check your connection.'};
    }
  }

  Future<Map<String, dynamic>> ozRecoverTotp({
    required String identifier,
    required String code,
    required String newPassword,
  }) =>
      _ozCodeReset('/auth/ozilane/recover/totp',
          identifier: identifier, code: code, newPassword: newPassword);

  Future<Map<String, dynamic>> ozRecoverBackup({
    required String identifier,
    required String code,
    required String newPassword,
  }) =>
      _ozCodeReset('/auth/ozilane/recover/backup',
          identifier: identifier, code: code, newPassword: newPassword);

  Future<Map<String, dynamic>> ozSignInStart(String identifier) =>
      _ozStart('/auth/ozilane/signin/start', identifier);
  Future<String> ozSignInStatus(String challengeId) =>
      _ozPoll('/auth/ozilane/signin/status', challengeId);

  /// Complete passwordless sign-in. Saves the tokens (like [login]) and returns
  /// {success, username, access_token}.
  Future<Map<String, dynamic>> ozSignInComplete(String challengeId,
      {bool trust = false}) async {
    try {
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/auth/ozilane/signin/complete'),
        // (which device this is: it gets its own session)
        headers: {'Content-Type': 'application/json',
            ...await thisDeviceHeaders()},
        body: jsonEncode({'challenge_id': challengeId, 'trust': trust}),
      );
      final b = _tryDecode(resp.body);
      if (resp.statusCode >= 200 && resp.statusCode < 300 && b != null) {
        final token = (b['access_token'] ?? '').toString();
        final refresh = (b['refresh_token'] ?? '').toString();
        if (token.isNotEmpty) await saveToken(token);
        if (refresh.isNotEmpty) await saveRefreshToken(refresh);
        _noteSignedOutToMakeRoom(b);
        if (b['trust_token'] != null) {
          await saveTrustToken(b['trust_token'].toString());
        }
        return {
          'success': true,
          'username': b['username'] ?? '',
          'email': b['email'] ?? '',
          'access_token': token,
        };
      }
      return {
        'success': false,
        'message': b?['detail'] ?? 'Could not complete sign-in.',
      };
    } catch (e) {
      _logger.e('ozSignInComplete exception: $e');
      return {'success': false, 'message': 'Network error. Check your connection.'};
    }
  }

  /// Turn two-step sign-in on/off (confirmed with a current Ozilane code).
  Future<Map<String, dynamic>> ozTwoStepSet({
    required bool enable,
    required String code,
  }) async {
    try {
      final t = await _getToken();
      if (t == null) {
        return {'success': false, 'message': 'Please sign in again.'};
      }
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/auth/ozilane/twostep'),
        headers: _authHeaders(t),
        body: jsonEncode({'enable': enable, 'code': code}),
      );
      final b = _tryDecode(resp.body);
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return {'success': true, 'enabled': b?['enabled'] == true};
      }
      return {
        'success': false,
        'message': b?['detail'] ?? 'Could not change two-step sign-in.',
      };
    } catch (e) {
      _logger.e('ozTwoStepSet exception: $e');
      return {'success': false, 'message': 'Network error. Check your connection.'};
    }
  }

  /// Finish a two-step sign-in with an Ozilane offline code or a backup code
  /// when the phone can't approve (the password is re-checked server-side).
  Future<Map<String, dynamic>> ozTwoStepCode({
    required String email,
    required String password,
    required String code,
    required String kind, // 'totp' | 'backup'
    bool trust = false,
  }) async {
    try {
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/auth/ozilane/twostep/code'),
        headers: {'Content-Type': 'application/json',
            ...await thisDeviceHeaders()},
        body: jsonEncode({
          'email': email,
          'password': password,
          'code': code,
          'kind': kind,
          'trust': trust,
        }),
      );
      final b = _tryDecode(resp.body);
      if (resp.statusCode >= 200 && resp.statusCode < 300 && b != null) {
        final token = (b['access_token'] ?? '').toString();
        final refresh = (b['refresh_token'] ?? '').toString();
        if (token.isNotEmpty) await saveToken(token);
        if (refresh.isNotEmpty) await saveRefreshToken(refresh);
        _noteSignedOutToMakeRoom(b);
        if (b['trust_token'] != null) {
          await saveTrustToken(b['trust_token'].toString());
        }
        return {'success': true, 'username': b['username'] ?? ''};
      }
      return {
        'success': false,
        'message': b?['detail'] ?? 'Invalid or expired code.',
      };
    } catch (e) {
      _logger.e('ozTwoStepCode exception: $e');
      return {'success': false, 'message': 'Network error. Check your connection.'};
    }
  }

  // REGISTER
  Future<Map<String, dynamic>> register(
    String email,
    String password,
    String username, {
    String? phone,
    String? invite, // a friend's invite code
  }) async {
    try {
      final response = await http.post(
        Uri.parse('${await _baseUrl}/auth/register/'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'email': email,
          'password': password,
          'username': username,
          if (phone != null && phone.isNotEmpty) 'phone': phone,
          if (invite != null && invite.trim().isNotEmpty)
            'invite': invite.trim(),
        }),
      );

      if (response.statusCode >= 200 && response.statusCode < 300) {
        return {'success': true};
      }

      final body = _tryDecode(response.body);
      final message = body?['detail'] ?? 'Registration failed. Please try again.';
      _logger.w('Register failed: ${response.statusCode} - ${response.body}');
      return {
        'success': false,
        'message': message,
        // Another account holds the number now: "This is my number now".
        'claimable': response.headers['x-phone-claimable'] == '1',
      };
    } catch (e) {
      _logger.e('Register exception: $e');
      return {'success': false, 'message': 'Network error. Check your connection.'};
    }
  }

  /// "This is my number now": a new SIM carries a number another account
  /// holds. Its holder is asked first; if they say it's still theirs, the
  /// team decides (server routers/phone_claims.py).
  Future<Map<String, dynamic>> claimPhone({
    required String phone,
    required String email,
    String? name,
    String? note,
  }) async {
    try {
      final r = await http.post(
        Uri.parse('${await _baseUrl}/phone-claims'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'phone': phone, 'email': email, 'name': ?name, 'note': ?note}),
      );
      if (r.statusCode >= 200 && r.statusCode < 300) return {'success': true};
      return {
        'success': false,
        'message': _tryDecode(r.body)?['detail'] ?? 'Couldn’t send it. Please try again.',
      };
    } catch (_) {
      return {'success': false, 'message': 'Network error. Check your connection.'};
    }
  }

  /// Someone says my number is theirs now: open claims on it.
  Future<List<Map<String, dynamic>>> myPhoneClaims() async {
    final token = await _getToken();
    if (token == null) return const [];
    try {
      final r = await http.get(Uri.parse('${await _baseUrl}/users/me/phone-claims'),
          headers: _authHeaders(token));
      if (r.statusCode != 200) return const [];
      final list = (_tryDecode(r.body)?['claims'] as List?) ?? const [];
      return [for (final c in list) if (c is Map) c.cast<String, dynamic>()];
    } catch (_) {
      return const [];
    }
  }

  /// "Still mine" (the team decides) or "Not mine any more" (it moves now).
  Future<bool> answerPhoneClaim(int id, {required bool stillMine, String? note}) async {
    final token = await _getToken();
    if (token == null) return false;
    try {
      final r = await http.post(
          Uri.parse('${await _baseUrl}/users/me/phone-claims/$id/answer'),
          headers: _authHeaders(token),
          body: jsonEncode({'still_mine': stillMine, 'note': ?note}));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  // LOGIN
  Future<Map<String, dynamic>> login(String email, String password) async {
    try {
      final trust = await getTrustToken();
      final response = await http.post(
        Uri.parse('${await _baseUrl}/auth/login'),
        headers: {'Content-Type': 'application/json',
            ...await thisDeviceHeaders()},
        body: jsonEncode({
          'email': email,
          'password': password,
          if (trust != null && trust.isNotEmpty) 'trust_token': trust,
        }),
      );

      if (response.statusCode >= 200 && response.statusCode < 300) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        // Two-step sign-in: the linked phone must approve after the password.
        if (data['two_step_required'] == true) {
          return {
            'success': false,
            'two_step_required': true,
            'challenge_id': data['challenge_id'],
            'match_number': data['match_number'],
            'email': data['email'] ?? email,
          };
        }
        final String token = data['access_token'] ?? '';
        if (token.isNotEmpty) {
          await saveToken(token);
        }
        final String refresh = data['refresh_token'] ?? '';
        if (refresh.isNotEmpty) {
          await saveRefreshToken(refresh);
        }
        _noteSignedOutToMakeRoom(data);
        // The offline check for the Wallet Diary / Our Space lock.
        await PasswordCheck.remember(password);
        return {
          'success': true,
          'username': data['username'] ?? '',
          'access_token': token,
          'user_id': data['user_id'],
          'must_change_password': data['must_change_password'] == true,
        };
      }

      final body = _tryDecode(response.body);
      String message;
      if (response.statusCode == 401) {
        message = 'Invalid email or password.';
      } else {
        message = body?['detail'] ?? 'Login failed. Please try again.';
      }
      _logger.w('Login failed: ${response.statusCode} - ${response.body}');
      return {'success': false, 'message': message};
    } catch (e) {
      _logger.e('Login exception: $e');
      return {'success': false, 'message': 'Network error. Check your connection.'};
    }
  }

  // ── QR device linking (log the desktop app in from the phone) ──────────────

  /// Desktop: start a QR-login handshake. Returns {code, pair_code, expires_in}.
  Future<Map<String, dynamic>?> createLoginLink(
      {String? label, String? platform, String? sealPub}) async {
    try {
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/auth/link/new'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'label': ?label,
          'platform': ?platform,
          // 🔒 one-time key for the chat-history hand-over
          'seal_pub': ?sealPub,
        }),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = jsonDecode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      return null;
    } catch (e) {
      _logger.e('createLoginLink exception: $e');
      return null;
    }
  }

  /// Desktop: poll a handshake. Returns {status: pending|approved|expired, ...}.
  /// On "approved" it also saves the returned tokens locally (like a login).
  /// 🔒 "Bring my messages": the asking device's code (null on failure).
  Future<String?> newHistoryRequest(String sealPub) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final r = await http
          .post(Uri.parse('${await _baseUrl}/e2ee/history/new'),
              headers: _authHeaders(token),
              body: jsonEncode({'seal_pub': sealPub}))
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return null;
      final c = (jsonDecode(r.body) as Map)['code'];
      return c is String && c.isNotEmpty ? c : null;
    } catch (_) {
      return null;
    }
  }

  /// 🔒 "Bring my messages": the asking device's key, read by another device
  /// of mine (it checks the fingerprint before sealing anything).
  Future<String?> historyRequestKey(String code) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final r = await http
          .get(
              Uri.parse('${await _baseUrl}/e2ee/history/pub')
                  .replace(queryParameters: {'code': code}),
              headers: _authHeaders(token))
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return null;
      final p = (jsonDecode(r.body) as Map)['seal_pub'];
      return p is String ? p : null;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> pollLoginLink(String code) async {
    try {
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/auth/link/poll')
            .replace(queryParameters: {'code': code}),
        headers: {'Content-Type': 'application/json'},
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = jsonDecode(resp.body);
        if (data is Map<String, dynamic>) {
          if (data['status'] == 'approved') {
            final t = (data['access_token'] ?? '').toString();
            final r = (data['refresh_token'] ?? '').toString();
            if (t.isNotEmpty) await saveToken(t);
            if (r.isNotEmpty) await saveRefreshToken(r);
          }
          return data;
        }
      }
      return {'status': 'error'};
    } catch (e) {
      _logger.e('pollLoginLink exception: $e');
      return {'status': 'error'};
    }
  }

  /// Phone (signed in): authorise a desktop link by scanned code or typed pair.
  Future<bool> approveLoginLink({String? code, String? pairCode}) async =>
      await approveLoginLinkFull(code: code, pairCode: pairCode) != null;

  /// Like [approveLoginLink], returning the server's answer (null = failed):
  /// with [handover] it carries the computer's `seal_pub` for the 🔒 chat
  /// history hand-over.
  Future<Map<String, dynamic>?> approveLoginLinkFull(
      {String? code, String? pairCode, bool handover = false}) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/auth/link/approve'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'code': ?code,
          'pair_code': ?pairCode,
          if (handover) 'handover': true,
        }),
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      try {
        final d = jsonDecode(resp.body);
        return d is Map<String, dynamic> ? d : <String, dynamic>{};
      } catch (_) {
        return <String, dynamic>{};
      }
    } catch (e) {
      _logger.e('approveLoginLink exception: $e');
      return null;
    }
  }

  /// Phone: upload the saved-name map so the desktop can personalise names.
  Future<bool> uploadContactNames(Map<String, String> names) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/users/contacts/names'),
        headers: _authHeaders(token),
        body: jsonEncode({'names': names}),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.e('uploadContactNames exception: $e');
      return false;
    }
  }

  /// List the account's linked-device sessions (for the Linked-devices screen).
  Future<List<Map<String, dynamic>>> listDevices() async {
    try {
      final token = await _getToken();
      if (token == null) return [];
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/auth/devices'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode == 200) {
        final body = jsonDecode(resp.body);
        if (body is List) return body.whereType<Map<String, dynamic>>().toList();
      }
      return [];
    } catch (e) {
      _logger.e('listDevices exception: $e');
      return [];
    }
  }

  /// Past the device limit, a sign-in signs out the device used least
  /// recently: Home says which, once.
  void _noteSignedOutToMakeRoom(Map b) {
    final who = (b['signed_out_device'] ?? '').toString().trim();
    if (who.isNotEmpty) SessionEvents.instance.signedOutToMakeRoom = who;
  }

  /// Sign out every device but this one. Returns how many, or null.
  Future<int?> revokeOtherDevices() async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/auth/devices/revoke-others'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      final b = jsonDecode(resp.body);
      return b is Map ? (b['signed_out'] as num?)?.toInt() ?? 0 : 0;
    } catch (e) {
      _logger.e('revokeOtherDevices exception: $e');
      return null;
    }
  }

  /// Sign a linked device out remotely.
  Future<bool> revokeDevice(int deviceId) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/auth/devices/$deviceId/revoke'),
        headers: _authHeaders(token),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.e('revokeDevice exception: $e');
      return false;
    }
  }

  /// Desktop: download the user's saved-name map after QR login.
  Future<Map<String, String>> fetchContactNames() async {
    try {
      final token = await _getToken();
      if (token == null) return {};
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/users/contacts/names'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body);
        final m = (data is Map) ? data['names'] : null;
        if (m is Map) {
          return m.map((k, v) => MapEntry(k.toString(), v.toString()));
        }
      }
      return {};
    } catch (e) {
      _logger.e('fetchContactNames exception: $e');
      return {};
    }
  }

  /// Back up the user's edited song details (path → {t,a,al,g,y}) to their
  /// account so they survive a reinstall/update or a new device. Full-map
  /// replace — the client only calls this after pulling+merging the server copy.
  Future<bool> uploadTrackOverrides(Map<String, dynamic> overrides) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/users/track-overrides'),
        headers: _authHeaders(token),
        body: jsonEncode({'overrides': overrides}),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.e('uploadTrackOverrides exception: $e');
      return false;
    }
  }

  /// Fetch the account's backed-up song-detail edits after login. Returns a
  /// map of track path → compact meta map ({t,a,al,g,y}).
  Future<Map<String, Map<String, dynamic>>> fetchTrackOverrides() async {
    try {
      final token = await _getToken();
      if (token == null) return {};
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/users/track-overrides'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body);
        final m = (data is Map) ? data['overrides'] : null;
        if (m is Map) {
          final out = <String, Map<String, dynamic>>{};
          m.forEach((k, v) {
            if (v is Map) {
              out[k.toString()] = v.cast<String, dynamic>();
            }
          });
          return out;
        }
      }
      return {};
    } catch (e) {
      _logger.e('fetchTrackOverrides exception: $e');
      return {};
    }
  }

  // ── Feedback ("Send feedback" page → admin panel) ───────────────────────────

  /// Wallet Diary: a format learned from this person confirming a reading
  /// (a shape and which tag is which — no values). Fire and forget.
  Future<void> shareLearnedFormat(Map<String, dynamic> format) async {
    try {
      final token = await _getToken();
      if (token == null) return;
      await http.post(Uri.parse('${await _baseUrl}/wallet-formats/learned'),
          headers: _authHeaders(token), body: jsonEncode(format));
    } catch (e) {
      _logger.w('shareLearnedFormat: $e');
    }
  }

  /// Wallet Diary: the formats everyone's app has learned (5 people agreed,
  /// no one disagreed, within 30 days). Null when not reachable.
  Future<List<dynamic>?> learnedFormats() async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.get(Uri.parse('${await _baseUrl}/wallet-formats/pack'),
          headers: _authHeaders(token));
      if (resp.statusCode != 200) return null;
      final d = _tryDecode(resp.body);
      final f = d?['formats'];
      return f is List ? f : null;
    } catch (e) {
      _logger.w('learnedFormats: $e');
      return null;
    }
  }

  /// Send a piece of feedback. Returns null on success, else a message to show.
  Future<String?> sendFeedback({
    required String message,
    required String kind,
    String? area,
    int? rating,
    String? platform,
    String? appVersion,
    String? context, // where it was sent from (Wallet Diary reports)
  }) async {
    try {
      final token = await _getToken();
      if (token == null) return 'Please sign in again';
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/feedback'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'message': message,
          'kind': kind,
          'area': ?area,
          'rating': ?rating,
          'platform': ?platform,
          'app_version': ?appVersion,
          'context': ?context,
        }),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) return null;
      final d = _tryDecode(resp.body);
      final detail = d?['detail'];
      return detail is String ? detail : 'Could not send — try again';
    } catch (e) {
      _logger.e('sendFeedback exception: $e');
      return 'No connection — try again';
    }
  }

  /// What I've sent before, newest first (with status + any team reply).
  Future<List<Map<String, dynamic>>> myFeedback() async {
    try {
      final token = await _getToken();
      if (token == null) return const [];
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/feedback/mine'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode == 200) {
        final d = _tryDecode(resp.body);
        final l = d?['feedback'];
        if (l is List) {
          return l
              .whereType<Map>()
              .map((e) => e.cast<String, dynamic>())
              .toList();
        }
      }
    } catch (e) {
      _logger.e('myFeedback exception: $e');
    }
    return const [];
  }

  // LOGOUT
  Future<void> logoutUser() async {
    // If biometric quick-unlock is enrolled, KEEP the enrollment + refresh token
    // so the user can fingerprint straight back in on their own device (the
    // login screen shows a fingerprint button). Without biometric, signing out
    // is a full wipe. The access token is always cleared either way.
    final keepForBiometric = await BiometricService.instance.isEnabled();
    try {
      final token = await _getToken();
      if (token != null) {
        // Always flag offline.
        await http.post(
          Uri.parse('${await _baseUrl}/users/me/online?is_online=false'),
          headers: _authHeaders(token),
        );
        // Full server logout can revoke the refresh token, so only call it when
        // we are NOT keeping that token for fingerprint re-login.
        if (!keepForBiometric) {
          // (it lives under /auth — the old "/logout" answered 405, so a
          // sign-out never revoked this device's refresh token)
          await http.post(
            Uri.parse('${await _baseUrl}/auth/logout'),
            headers: _authHeaders(token),
          );
        }
      }
      await removeToken();
      if (!keepForBiometric) await removeRefreshToken();
    } catch (e) {
      _logger.e('Logout exception: $e');
      await removeToken();
      if (!keepForBiometric) await removeRefreshToken();
    }
  }

  // ── Silent token refresh ────────────────────────────────────────────────
  // Exchanges the long-lived refresh token for a fresh access token so an
  // expired access token is invisible to the user. Returns true on success.
  // True only when /auth/refresh EXPLICITLY rejects the refresh token (401/403)
  // — i.e. the session is genuinely dead. Network errors / transient failures
  // leave it false, so a blip never signs the user out.
  bool _refreshRejected = false;
  bool get refreshWasRejected => _refreshRejected;

  // App-wide (ApiService is made per call): one refresh at a time — a burst
  // of expired calls shares it instead of each hitting /auth/refresh — and a
  // refresh token the server refused is never sent again (a new sign-in
  // brings a new one). The session's end is announced once, from here.
  static Future<(bool, bool)>? _refreshing;
  static String? _refusedRefresh;

  Future<bool> refreshAccessToken() async {
    final running = _refreshing;
    var ok = false, rejected = false;
    try {
      (ok, rejected) = await (running ?? (_refreshing = _refreshOnce()));
    } finally {
      // (never left set by a refresh that threw — the next one would wait
      // on it forever)
      if (running == null) _refreshing = null;
    }
    _refreshRejected = rejected;
    if (rejected) SessionEvents.instance.markExpired();
    return ok;
  }

  /// (refreshed, the server refused the session)
  Future<(bool, bool)> _refreshOnce() async {
    final refresh = await getRefreshToken();
    if (refresh == null || refresh.isEmpty) return (false, true);
    if (refresh == _refusedRefresh) return (false, true);
    final ok = await _refreshCall(refresh);
    if (_refreshRejected) _refusedRefresh = refresh;
    return (ok, _refreshRejected);
  }

  Future<bool> _refreshCall(String refresh) async {
    _refreshRejected = false;
    try {
      final res = await http.post(
        Uri.parse('${await _baseUrl}/auth/refresh'),
        headers: _authHeaders(refresh),
      );
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final data = jsonDecode(res.body);
        final newToken = data is Map ? data['access_token'] as String? : null;
        if (newToken != null && newToken.isNotEmpty) {
          await saveToken(newToken);
          return true;
        }
        return false; // odd 2xx without a token — treat as transient
      }
      if (res.statusCode == 401 || res.statusCode == 403) {
        _refreshRejected = true; // server definitively rejected the token
      }
      return false;
    } catch (_) {
      return false; // network/transient — NOT a reason to log out
    }
  }

  // SET ONLINE STATUS (keepalive / reconnect / logout)
  Future<bool> setOnlineStatus(bool isOnline) async {
    try {
      Future<http.Response?> post(String? tok) async {
        if (tok == null) return null;
        return http.post(
          Uri.parse('${await _baseUrl}/users/me/online?is_online=$isOnline'
              // My clock, so "deliver at their morning" knows my morning.
              '&tz_offset=${DateTime.now().timeZoneOffset.inMinutes}'),
          headers: _authHeaders(tok),
        );
      }

      var res = await post(await _getToken());
      if (res == null) return false;

      // Access token expired? Silently refresh and retry once. Only if the
      // refresh itself fails do we treat the session as truly expired.
      if (res.statusCode == 401 || res.statusCode == 403) {
        if (await refreshAccessToken()) {
          res = await post(await _getToken());
        }
        if (res == null || res.statusCode == 401 || res.statusCode == 403) {
          if (refreshWasRejected) SessionEvents.instance.markExpired();
          return false;
        }
      }
      return res.statusCode >= 200 && res.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  // GET CURRENT USER
  Future<Map<String, dynamic>> getUserData() =>
      _shareMap('me', _getUserDataNow);

  Future<Map<String, dynamic>> _getUserDataNow() async {
    try {
      await InstallId.load();
      final token = await _getToken();
      if (token == null) throw Exception('No access token found');

      var activeToken = token;
      var response = await http.get(
        Uri.parse('${await _baseUrl}/users/me'),
        headers: _authHeaders(activeToken),
      ).timeout(const Duration(seconds: 12));

      // Access token expired? Silently refresh and retry once.
      if (response.statusCode == 401 || response.statusCode == 403) {
        if (await refreshAccessToken()) {
          final fresh = await _getToken();
          if (fresh != null) {
            activeToken = fresh;
            response = await http.get(
              Uri.parse('${await _baseUrl}/users/me'),
              headers: _authHeaders(activeToken),
            );
          }
        }
      }

      if (response.statusCode >= 200 && response.statusCode < 300) {
        final data = jsonDecode(response.body);
        if (data is Map<String, dynamic>) {
          // Cache identity locally so offline code (e.g. chat cache keys) has a
          // stable user id without needing the network.
          try {
            final p = await SharedPreferences.getInstance();
            final uid = data['id'];
            if (uid != null) await p.setString('my_user_id', uid.toString());
            final un = data['username'];
            if (un != null) await p.setString('username', un.toString());
          } catch (_) {}
          return data;
        }
        throw Exception('Invalid user data format');
      } else if (response.statusCode == 401 || response.statusCode == 403) {
        if (refreshWasRejected) SessionEvents.instance.markExpired();
        throw Exception('Session expired. Please log in again.');
      }
      throw Exception('Failed to fetch user data');
    } catch (e) {
      _logger.e('Get user data exception: $e');
      return {};
    }
  }

  Future<Map<String, dynamic>> getCurrentUser(String token) => getUserData();

  // UPDATE PROFILE — username / phone / password. Email is immutable.
  Future<Map<String, dynamic>> updateProfile({
    String? username,
    String? phone,
    String? avatarUrl,
    String? currentPassword,
    String? newPassword,
  }) async {
    final token = await _getToken();
    if (token == null) return {'success': false, 'message': 'Not signed in'};
    try {
      final response = await http.patch(
        Uri.parse('${await _baseUrl}/users/me/update'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'username': ?username,
          'phone': ?phone,
          'avatar_url': ?avatarUrl,
          if (currentPassword != null && currentPassword.isNotEmpty)
            'current_password': currentPassword,
          if (newPassword != null && newPassword.isNotEmpty)
            'new_password': newPassword,
        }),
      );
      if (response.statusCode >= 200 && response.statusCode < 300) {
        if (newPassword != null && newPassword.isNotEmpty) {
          await PasswordCheck.remember(newPassword); // the lock's offline check
        }
        return {
          'success': true,
          'user': jsonDecode(response.body) as Map<String, dynamic>,
        };
      }
      final body = _tryDecode(response.body);
      return {
        'success': false,
        'message': body?['detail'] ?? 'Could not update profile',
      };
    } catch (e) {
      _logger.e('Update profile exception: $e');
      return {
        'success': false,
        'message': 'Network error. Check your connection.',
      };
    }
  }

  // DELETE ACCOUNT — wipes the account + data on the server, clears local creds.
  Future<Map<String, dynamic>> deleteAccount() async {
    final token = await _getToken();
    if (token == null) return {'success': false, 'message': 'Not signed in'};
    try {
      final response = await http.delete(
        Uri.parse('${await _baseUrl}/users/me'),
        headers: _authHeaders(token),
      );
      if (response.statusCode >= 200 && response.statusCode < 300) {
        try {
          await removeToken();
          await removeRefreshToken();
        } catch (_) {}
        return {'success': true};
      }
      final body = _tryDecode(response.body);
      return {
        'success': false,
        'message': body?['detail'] ?? 'Could not delete account',
      };
    } catch (e) {
      _logger.e('Delete account exception: $e');
      return {
        'success': false,
        'message': 'Network error. Check your connection.',
      };
    }
  }

  // FETCH USERS / FRIENDS WITH UNREAD COUNTS
  // NOTE: throws on any error so callers can distinguish "API error"
  // from a genuinely empty friends list and preserve cached data.
  Future<List<Map<String, dynamic>>> fetchUsers() =>
      _shareList('users', _fetchUsersNow);

  Future<List<Map<String, dynamic>>> _fetchUsersNow() async {
    final token = await _getToken();
    if (token == null) throw Exception('No access token');

    final response = await http.get(
      Uri.parse('${await _baseUrl}/users/friends/unread_counts'),
      headers: _authHeaders(token),
    ).timeout(const Duration(seconds: 15));

    if (response.statusCode >= 200 && response.statusCode < 300) {
      final body = jsonDecode(response.body);
      if (body is List) return body.whereType<Map<String, dynamic>>().toList();
      throw Exception('Invalid users list format');
    }
    // 401 = session expired, 4xx/5xx = server error — both throw so UI
    // can catch and keep showing cached friends instead of clearing list.
    _logger.w('fetchUsers failed: ${response.statusCode}');
    throw Exception('HTTP ${response.statusCode}');
  }

  Future<List<Map<String, dynamic>>> getFriends() => fetchUsers();

  Future<List<User>> getFriendsWithUnreadCounts() async {
    final token = await getToken();
    final response = await http.get(
      Uri.parse('${await _baseUrl}/users/friends/unread_counts'),
      headers: _authHeaders(token ?? ''),
    );
    if (response.statusCode == 200) {
      final List<dynamic> data = jsonDecode(response.body);
      return data.map((u) => User.fromMap(u as Map<String, dynamic>)).toList();
    }
    throw Exception('Failed to fetch friends');
  }

  // FETCH MESSAGES
  /// The sender's peek at their own timed heart before it opens: the sealed
  /// note + media fields (server: `GET /messages/{id}/heart/sealed`). Null on
  /// failure.
  Future<Map<String, dynamic>?> heartSealedPreview(int messageId) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final res = await http.get(
          Uri.parse('${await _baseUrl}/messages/$messageId/heart/sealed'),
          headers: _authHeaders(token));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final body = jsonDecode(res.body);
        if (body is Map<String, dynamic>) {
          // 🔒 Sealed: the note lives on my own devices only.
          if (body['e2ee'] == true) {
            body['content'] =
                await SealIngress.textOfMessage(messageId) ?? '';
          }
          return body;
        }
      }
    } catch (_) {}
    return null;
  }

  /// Pin a message for [hours] hours. Returns the updated message map (with
  /// its new `pinned_until`) on success, or null on failure.
  Future<Map<String, dynamic>?> pinMessage(int messageId, int hours) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final uri = Uri.parse('${await _baseUrl}/messages/$messageId/pin')
          .replace(queryParameters: {'hours': hours.toString()});
      final res = await http.post(uri, headers: _authHeaders(token));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final body = jsonDecode(res.body);
        if (body is Map<String, dynamic>) return body;
      }
    } catch (_) {}
    return null;
  }

  /// Remove the pin from a message. Returns true on success.
  Future<bool> unpinMessage(int messageId) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final uri = Uri.parse('${await _baseUrl}/messages/$messageId/unpin');
      final res = await http.post(uri, headers: _authHeaders(token));
      return res.statusCode >= 200 && res.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  Future<List<Map<String, dynamic>>> fetchMessagesBetween(
    int userId,
    int friendId, {
    int skip = 0,
    int limit = 50,
    String? lastTimestamp,
  }) async {
    try {
      final token = await _getToken();
      if (token == null) throw Exception('No access token found');

      final params = <String, String>{
        'skip': skip.toString(),
        'limit': limit.toString(),
      };
      if (lastTimestamp != null) params['after'] = lastTimestamp;

      final uri = Uri.parse(
        '${await _baseUrl}/messages/$userId/$friendId',
      ).replace(queryParameters: params);

      final response = await http.get(uri, headers: _authHeaders(token));

      if (response.statusCode >= 200 && response.statusCode < 300) {
        final body = jsonDecode(response.body);
        if (body is List) {
          return await SealIngress.openAll(
            body.whereType<Map<String, dynamic>>().toList());
        }
        throw Exception('Invalid messages format');
      }
      // Throw so callers can catch and preserve cached messages
      _logger.w('fetchMessagesBetween failed: ${response.statusCode}');
      throw Exception('HTTP ${response.statusCode}');
    } catch (e) {
      _logger.e('Fetch messages exception: $e');
      rethrow; // propagate — caller decides whether to show cached data
    }
  }

  Future<List<Map<String, dynamic>>> fetchVisibleMessagesWithFriend(
    int friendId, {
    int skip = 0,
    int limit = 50,
  }) async {
    try {
      final token = await _getToken();
      if (token == null) return [];

      final uri = Uri.parse(
        '${await _baseUrl}/messages/$friendId/all_messages',
      ).replace(
        queryParameters: {'skip': skip.toString(), 'limit': limit.toString()},
      );

      final response = await http.get(uri, headers: _authHeaders(token));
      if (response.statusCode == 200) {
        final body = jsonDecode(response.body);
        if (body is List) {
          return await SealIngress.openAll(
            body.whereType<Map<String, dynamic>>().toList());
        }
      }
      return [];
    } catch (e) {
      _logger.e('Error fetching visible messages: $e');
      return [];
    }
  }

  // SEND MESSAGE
  /// Why the last [sendMessage] was refused for good (e.g. "Unblock them to
  /// send a message"), or null when it simply failed (network…).
  static String? lastSendRefusal;

  /// An accepted bond with this friend? (Set by Home.) A sealed song sent
  /// to a bonded partner still joins Our Playlist: only then does the app
  /// tell the server its title.
  static bool Function(int peer)? bondedWith;

  Future<Map<String, dynamic>?> sendMessage(
    int receiverId,
    String content, {
    String? messageType, // text | image | file | audio
    String? mediaUrl, // relative, e.g. /attachments/<id>
    String? mediaName,
    String? mediaMime,
    int? mediaSize,
    int? mediaDuration, // audio length in ms
    int? conversationId, // when set → send to a GROUP conversation instead of a DM
    List<int>? mentions, // @-mentioned member ids (group only)
    bool? mentionAll, // true when "@all" was used (group only)
    String? heartMood, // secret heart: love|miss|sorry|thanks|proud
    DateTime? unlockAt, // secret heart: sealed until this moment
    int? heartFor, // group heart meant for ONE member (only they can open)
    bool? heartSave, // sender lets the receiver save the heart's media
    String? poll, // group poll spec JSON {q, options, multi}
    String? meta, // JSON extras, e.g. {"bed": {title, url, clip}}
    // 🔒 The file at [mediaUrl] was locked on this phone with this key
    // (SealMedia): the key, real name and type go inside the sealed copy.
    List<int>? mediaKey,
    bool keyRetry = false, // (internal: once more after a big group's key moved on)
  }) async {
    lastSendRefusal = null;
    try {
      final token = await _getToken();
      if (token == null) throw Exception('No access token');

      // Group send: POST to the conversation (no receiver_id — the members are
      // the recipients). DM send stays on the legacy /messages/ path unchanged.
      final Uri uri = conversationId != null
          ? Uri.parse('${await _baseUrl}/conversations/$conversationId/messages')
          : Uri.parse('${await _baseUrl}/messages/');
      final Map<String, dynamic> payload = {
        'content': content,
        'message_type': ?messageType,
        'media_url': ?mediaUrl,
        'media_name': ?mediaName,
        'media_mime': ?mediaMime,
        'media_size': ?mediaSize,
        'media_duration': ?mediaDuration,
        'mentions': ?mentions,
        'mention_all': ?mentionAll,
        'heart_mood': ?heartMood,
        if (unlockAt != null) 'unlock_at': unlockAt.toUtc().toIso8601String(),
        'heart_for': ?heartFor,
        'heart_save': ?heartSave,
        'poll': ?poll,
        'meta': ?meta,
      };
      if (conversationId == null) payload['receiver_id'] = receiverId;

      // 🔒 1:1 text goes end-to-end encrypted when the friend's Aluta can
      // read it (media, hearts, songs and groups follow). If it should be
      // sealed but can't be right now, the send fails like a network error —
      // never quietly in the clear.
      Map<String, dynamic>? sealed;
      // (A shared location / contact card is sealed like text: its JSON
      // lives in the words.)
      final plainText = (messageType == null ||
              messageType == 'text' ||
              messageType == 'location' ||
              messageType == 'contact') &&
          mediaUrl == null &&
          heartMood == null &&
          unlockAt == null;
      // A 1:1 secret heart's note (Dedicate from the player too) is sealed
      // like text; its photo / song file follows with media.
      final heartNote = messageType == 'heart' && heartFor == null;
      final sealedMedia = mediaKey != null && mediaUrl != null
          ? <String, dynamic>{
              'k': base64Url.encode(mediaKey).replaceAll('=', ''),
              'n': ?mediaName,
              'mm': ?mediaMime,
            }
          : null;
      // 🔒 A group chat: the words (and a locked file's key) sealed with the
      // members' shared key. Plain only while a member's Aluta can't read
      // sealed groups yet and the group was never sealed, or in a group of
      // more than 32; never plain once sealed on this device.
      var groupSealed = false;
      int? me;
      // A group heart's note is sealed like the group's words — one meant
      // for a single member with just the two of them ([heartFor]); a poll's
      // question and options with the group's key (votes stay numbers).
      final groupHeart = messageType == 'heart';
      final groupPoll = poll != null && messageType == 'poll';
      if (conversationId != null &&
          (content.isNotEmpty || sealedMedia != null) &&
          (poll == null || groupPoll) &&
          (plainText || sealedMedia != null || groupHeart || groupPoll)) {
        me = await SealIngress.myUid();
        final stay =
            me != null && await SealIngress.groupSealedBefore(me, conversationId);
        final groupList = await groupMembers(conversationId);
        final members = groupHeart && heartFor != null && me != null
            ? (groupList == null ? null : <int>[me, heartFor])
            : groupList;
        if (members == null) {
          if (stay || sealedMedia != null) return null; // can't tell now
        } else if (!stay &&
            sealedMedia == null &&
            !await SealIngress.canSealGroupMedia(conversationId, members,
                cap: 'm2')) {
          // A group never sealed before whose members' Aluta can't all open
          // sealed group messages yet (1.0.19 and older — they'd see the
          // lock's code; "m2" says an Aluta opens them): as before, until
          // they update.
        } else if (groupPoll &&
            !await SealIngress.canSealGroupMedia(conversationId, groupList,
                cap: 'm2')) {
          // A member's Aluta can't read a sealed poll yet: as before.
        } else {
          try {
            payload['content'] = await SealSpace.instance.sealGroup(
                conversationId, members,
                SealPayload.store(content, sealedMedia),
                stay: stay);
            if (groupPoll) {
              payload['poll'] = await SealPolls.sealSpec(
                  conversationId, members, poll, stay: stay);
            }
            if (sealedMedia != null) {
              payload['media_name'] = 'sealed';
              payload['media_mime'] = SealMedia.uploadMime;
            }
            groupSealed = true;
          } on SealSpaceNotReady {
            // A member's Aluta can't read sealed groups yet (never sealed).
            if (sealedMedia != null) return null;
          } catch (e) {
            _logger.w('Group seal failed: $e');
            return null; // should be sealed but can't be right now
          }
        }
      }
      if (conversationId == null &&
          (content.isNotEmpty || sealedMedia != null) &&
          poll == null &&
          (plainText || heartNote || sealedMedia != null)) {
        try {
          sealed = await SealIngress.sealFor(receiverId, content,
              media: sealedMedia);
        } catch (e) {
          _logger.w('Seal failed: $e');
          if (e is SealPeerAway) {
            lastSendRefusal =
                "They aren't signed in to Ozily right now — try again later";
          }
          return null;
        }
        if (sealed != null) {
          payload['content'] = '';
          payload.addAll(sealed);
          if (sealedMedia != null) {
            // The real name and type ride only inside the sealed copy.
            payload['media_name'] = 'sealed';
            payload['media_mime'] = SealMedia.uploadMime;
          }
        } else if (sealedMedia != null) {
          return null; // a locked file needs its key sealed with it
        }
      }

      final response = await http.post(
        uri,
        headers: _authHeaders(token),
        body: jsonEncode(payload),
      );

      if (response.statusCode >= 200 && response.statusCode < 300) {
        final data = jsonDecode(response.body);
        if (data is Map<String, dynamic>) {
          if (groupSealed) {
            data['content'] = content;
            data['e2ee_group'] = 1;
            if (groupPoll) data['poll'] = SealPolls.mergeRaw(data['poll'], poll);
            if (sealedMedia != null) SealIngress.attachMedia(data, sealedMedia);
            // (A heart sealed for just one member says nothing about the
            // whole group.)
            if (me != null && !(groupHeart && heartFor != null)) {
              await SealIngress.markGroupSealed(me, conversationId!);
            }
          }
          if (sealed != null) {
            // A timed heart stays covered for its sender too (as before):
            // the text waits on this phone until the moment.
            if (unlockAt == null) data['content'] = content;
            if (sealedMedia != null) SealIngress.attachMedia(data, sealedMedia);
            await SealIngress.sent(receiverId, data, content,
                media: sealedMedia);
            if (messageType == 'song' &&
                content.trim().isNotEmpty &&
                (bondedWith?.call(receiverId) ?? false)) {
              unawaited(_soundtrackShare(data['id'], content.trim()));
            }
          }
          return data;
        }
      }
      _logger.w('Send message failed: ${response.statusCode}');
      // 🔒 A big group's key moved on (its members changed and this phone
      // hadn't heard yet): take the new key and send once more.
      if (response.statusCode == 409 &&
          conversationId != null &&
          !keyRetry &&
          response.body.contains('key_moved_on')) {
        SealSpace.instance.forgetScope(SealScope.group(conversationId));
        forgetGroupMembers(conversationId);
        return await sendMessage(receiverId, content,
            messageType: messageType,
            mediaUrl: mediaUrl,
            mediaName: mediaName,
            mediaMime: mediaMime,
            mediaSize: mediaSize,
            mediaDuration: mediaDuration,
            conversationId: conversationId,
            mentions: mentions,
            mentionAll: mentionAll,
            heartMood: heartMood,
            unlockAt: unlockAt,
            heartFor: heartFor,
            heartSave: heartSave,
            poll: poll,
            meta: meta,
            mediaKey: mediaKey,
            keyRetry: true);
      }
      // A refusal (blocked / not someone you know) won't succeed on retry —
      // keep the server's reason so the chat can say it.
      if (response.statusCode == 403) {
        try {
          final d = jsonDecode(response.body);
          final detail = d is Map ? d['detail']?.toString() : null;
          if (detail != null && detail.isNotEmpty) lastSendRefusal = detail;
        } catch (_) {}
      }
      return null;
    } catch (e) {
      _logger.e('Send message exception: $e');
      return null;
    }
  }

  /// Match device address-book phone numbers against registered Aluta users;
  /// the server auto-adds matches as friends. Returns {matched:[users], added:N}.
  Future<Map<String, dynamic>> syncContacts(List<String> phones) async {
    try {
      final token = await _getToken();
      if (token == null) return {'matched': [], 'added': 0};
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/users/contacts/sync'),
        headers: _authHeaders(token),
        body: jsonEncode({'phones': phones}),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = _tryDecode(resp.body);
        if (data != null) return data;
      }
      _logger.w('syncContacts failed: ${resp.statusCode}');
      return {'matched': [], 'added': 0};
    } catch (e) {
      _logger.e('syncContacts exception: $e');
      return {'matched': [], 'added': 0};
    }
  }

  /// Look up ONE user to add as a friend, by exact @username or full phone
  /// number. Returns {"user": {...}, "is_friend": bool} on a match, or null if
  /// no user matched / on error.
  Future<Map<String, dynamic>?> lookupUser(String query) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/users/lookup'
            '?q=${Uri.encodeQueryComponent(query)}'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = jsonDecode(resp.body);
        if (data is Map) return Map<String, dynamic>.from(data);
      }
      return null;
    } catch (e) {
      _logger.w('lookupUser failed: $e');
      return null;
    }
  }

  /// Add [userId] to the caller's circle (instant + mutual). Returns true on ok.
  Future<bool> addFriend(int userId) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/users/friends/add'),
        headers: _authHeaders(token),
        body: jsonEncode({'user_id': userId}),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.w('addFriend failed: $e');
      return false;
    }
  }

  /// Remove [userId] from the caller's circle (drops the friendship both ways).
  Future<bool> removeFriend(int userId) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.delete(
        Uri.parse('${await _baseUrl}/users/friends/$userId'),
        headers: _authHeaders(token),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.w('removeFriend failed: $e');
      return false;
    }
  }

  /// "Tell me when they're online": start (POST) or stop (DELETE) a one-shot
  /// watch on [friendId]. Returns 'watching', 'online' (already online, so
  /// nothing stored), 'stopped', or null on failure.
  Future<String?> setOnlineWatch(int friendId, bool on,
      {String? purpose}) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final uri = Uri.parse('${await _baseUrl}/users/$friendId/online-watch'
          '${on && purpose != null ? '?purpose=$purpose' : ''}');
      final resp = on
          ? await http.post(uri, headers: _authHeaders(token))
          : await http.delete(uri, headers: _authHeaders(token));
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      if (!on) return 'stopped';
      final data = jsonDecode(resp.body);
      return (data is Map && data['online'] == true) ? 'online' : 'watching';
    } catch (e) {
      _logger.w('setOnlineWatch failed: $e');
      return null;
    }
  }

  /// Quick status ("free" | "busy" | "driving" | "sleeping" | null to
  /// clear). Returns the saved status map ({status, expires_at}) or null.
  Future<Map<String, dynamic>?> setQuickStatus(String? status) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.put(
        Uri.parse('${await _baseUrl}/users/me/quick-status'),
        headers: _authHeaders(token),
        body: jsonEncode({'status': status}),
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      final data = jsonDecode(resp.body);
      final st = data is Map ? data['status'] : null;
      return st is Map ? Map<String, dynamic>.from(st) : <String, dynamic>{};
    } catch (e) {
      _logger.w('setQuickStatus failed: $e');
      return null;
    }
  }

  /// [mine] → my own status; otherwise every friend's live one.
  Future<List<Map<String, dynamic>>> quickStatuses({bool mine = false}) async {
    try {
      final token = await _getToken();
      if (token == null) return [];
      final resp = await http.get(
        Uri.parse(mine
            ? '${await _baseUrl}/users/me/quick-status'
            : '${await _baseUrl}/users/friends/quick-statuses'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) return [];
      final data = jsonDecode(resp.body);
      if (data is! Map) return [];
      final raw = mine ? [data['status']] : data['statuses'];
      return raw is List
          ? raw
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList()
          : [];
    } catch (e) {
      _logger.w('quickStatuses failed: $e');
      return [];
    }
  }

  /// "Deliver at their morning": hold [content] for [friendId]'s next local
  /// 05:00 (sent when they first open Aluta). Returns {id, content,
  /// deliver_after} or null.
  Future<Map<String, dynamic>?> holdForMorning(
      int friendId, String content) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      // Sealed like any 1:1 text; the text itself stays on this phone.
      final sealed = await SealIngress.sealFor(friendId, content);
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/messages/hold-morning'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'receiver_id': friendId,
          'content': sealed == null ? content : '',
          ...?sealed,
        }),
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      final data = jsonDecode(resp.body);
      if (data is! Map) return null;
      final out = Map<String, dynamic>.from(data);
      if (sealed != null) {
        out['content'] = content;
        final id = out['id'];
        if (id is int) await SealIngress.rememberHeld(friendId, id, content);
      }
      return out;
    } catch (e) {
      _logger.w('holdForMorning failed: $e');
      return null;
    }
  }

  /// My messages to [friendId] still waiting for their morning.
  Future<List<Map<String, dynamic>>> heldFor(int friendId) async {
    try {
      final token = await _getToken();
      if (token == null) return [];
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/messages/held/$friendId'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) return [];
      final data = jsonDecode(resp.body);
      final list = data is Map ? data['held'] : null;
      if (list is! List) return [];
      final out = list
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
      for (final h in out) {
        if (h['e2ee'] == true) {
          h['content'] = await SealIngress.heldText(friendId, h['id']);
        }
      }
      return out;
    } catch (e) {
      _logger.w('heldFor failed: $e');
      return [];
    }
  }

  /// Cancel a held message (before it goes out). Returns its text, or null
  /// when it was already delivered / failed.
  Future<String?> cancelHeld(int id, {int? friendId}) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.delete(
        Uri.parse('${await _baseUrl}/messages/held/$id'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      final data = jsonDecode(resp.body);
      if (data is Map && data['e2ee'] == true && friendId != null) {
        return await SealIngress.heldText(friendId, id);
      }
      return data is Map ? (data['content'] ?? '').toString() : '';
    } catch (e) {
      _logger.w('cancelHeld failed: $e');
      return null;
    }
  }

  /// An account-backed setting blob ({rev, data}) — follows the user across a
  /// reinstall / new device. Null on failure (keep the local copy).
  Future<({int rev, Object? data})?> getSetting(String key) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/users/me/settings/$key'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      final d = jsonDecode(resp.body);
      if (d is! Map) return null;
      return (rev: (d['rev'] as num?)?.toInt() ?? 0, data: d['data']);
    } catch (e) {
      _logger.w('getSetting($key) failed: $e');
      return null;
    }
  }

  Future<bool> putSetting(String key, int rev, Object? data) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.put(
        Uri.parse('${await _baseUrl}/users/me/settings/$key'),
        headers: _authHeaders(token),
        body: jsonEncode({'rev': rev, 'data': data}),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.w('putSetting($key) failed: $e');
      return false;
    }
  }

  /// My bonded partner's top song titles over the last [days] (7 or 30) —
  /// only when they share their listening with me. Null on failure; an
  /// empty list when they don't share / have nothing.
  Future<List<String>?> partnerMusicTop(int friendId, {int days = 7}) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/users/$friendId/music-week?days=$days'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      final d = jsonDecode(resp.body);
      final top = d is Map ? d['top'] : null;
      return top is List
          ? [
              for (final e in top)
                if (e is Map && (e['title'] ?? '').toString().isNotEmpty)
                  e['title'].toString(),
            ]
          : <String>[];
    } catch (e) {
      _logger.w('partnerMusicTop failed: $e');
      return null;
    }
  }

  /// "Tell me when they play music": start (POST) or stop (DELETE) a
  /// one-shot watch on [friendId]. Returns 'watching', 'playing' (they're
  /// playing right now, so nothing stored), 'stopped', or null on failure.
  Future<String?> setPlayWatch(int friendId, bool on) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final uri = Uri.parse('${await _baseUrl}/users/$friendId/play-watch');
      final resp = on
          ? await http.post(uri, headers: _authHeaders(token))
          : await http.delete(uri, headers: _authHeaders(token));
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      if (!on) return 'stopped';
      final data = jsonDecode(resp.body);
      return (data is Map && data['playing'] == true) ? 'playing' : 'watching';
    } catch (e) {
      _logger.w('setPlayWatch failed: $e');
      return null;
    }
  }

  /// Friend ids I'm waiting on: to come online, which of those are to listen
  /// together, and whose next song I'm waiting for.
  Future<({Set<int> watching, Set<int> listen, Set<int> play})>
      onlineWatchState() async {
    const none = (watching: <int>{}, listen: <int>{}, play: <int>{});
    try {
      final token = await _getToken();
      if (token == null) return none;
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/users/me/online-watches'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        return none;
      }
      final data = jsonDecode(resp.body);
      Set<int> ids(Object? l) => l is List
          ? l.map((e) => (e as num).toInt()).toSet()
          : <int>{};
      return (
        watching: ids(data is Map ? data['watching'] : null),
        listen: ids(data is Map ? data['listen'] : null),
        play: ids(data is Map ? data['play'] : null),
      );
    } catch (e) {
      _logger.w('onlineWatchState failed: $e');
      return none;
    }
  }

  /// Friend ids I'm still waiting to hear are online.
  Future<Set<int>> onlineWatches() async {
    try {
      final token = await _getToken();
      if (token == null) return {};
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/users/me/online-watches'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) return {};
      final data = jsonDecode(resp.body);
      final list = data is Map ? data['watching'] : null;
      return list is List
          ? list.map((e) => (e as num).toInt()).toSet()
          : <int>{};
    } catch (e) {
      _logger.w('onlineWatches failed: $e');
      return {};
    }
  }

  /// Friends who are playing music right now — seeds the "Listening now" zone.
  /// Returns [{user_id, username, avatar_url, track:{title,artist}}].
  Future<List<Map<String, dynamic>>> friendsListening() async {
    try {
      final token = await _getToken();
      if (token == null) return [];
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/users/friends/listening'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = jsonDecode(resp.body);
        if (data is Map && data['listening'] is List) {
          return (data['listening'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
      }
      return [];
    } catch (e) {
      _logger.w('friendsListening failed: $e');
      return [];
    }
  }

  // ---------------------------------------------------------------------------
  // Monetization — the "Aluta Together" plan. Fail-soft (returns free defaults
  // if the backend isn't deployed yet).
  // ---------------------------------------------------------------------------

  /// Current plan: {tier, is_together, together_since, space_cap, benefits{...}}.
  Future<Map<String, dynamic>> getPlan() async {
    try {
      final token = await _getToken();
      if (token == null) return {'tier': 'free', 'is_together': false};
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/plan'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = jsonDecode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      return {'tier': 'free', 'is_together': false};
    } catch (e) {
      _logger.w('getPlan failed: $e');
      return {'tier': 'free', 'is_together': false};
    }
  }

  /// DEV/TRIAL: turn Together on (true) or off (false). Returns the new plan, or
  /// null on failure.
  /// Report a mobile-money payment (the transaction code from the payment
  /// message). It waits for the Aluta team to confirm it. Returns
  /// (ok, message to show).
  Future<(bool, String)> reportPayment({
    required String planCode,
    required int months,
    required String txnCode,
    String? payerPhone,
    int? spaceId,
  }) async {
    try {
      final token = await _getToken();
      if (token == null) return (false, 'Please sign in again');
      final resp = await http
          .post(
            Uri.parse('${await _baseUrl}/plan/pay'),
            headers: _authHeaders(token),
            body: jsonEncode({
              'plan_code': planCode,
              'months': months,
              'txn_code': txnCode,
              if (payerPhone != null && payerPhone.isNotEmpty)
                'payer_phone': payerPhone,
              'space_id': ?spaceId,
            }),
          )
          .timeout(const Duration(seconds: 20));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return (true, 'Sent — we’ll confirm it shortly 💛');
      }
      String msg = 'Couldn’t send it — try again';
      try {
        final d = jsonDecode(resp.body);
        if (d is Map && d['detail'] is String) msg = d['detail'] as String;
      } catch (_) {}
      return (false, msg);
    } catch (e) {
      _logger.w('reportPayment failed: $e');
      return (false, 'No connection — try again');
    }
  }

  /// Bigger Our Space for one of my Spaces: {active, until, cap_bytes,
  /// free_cap_bytes}; null on failure.
  /// Their usual wake time today, in MY local time (null = unknown / not
  /// allowed — the same rule as last seen).
  Future<DateTime?> usualWake(int userId) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http
          .get(Uri.parse('${await _baseUrl}/users/$userId/wake'),
              headers: _authHeaders(token))
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final m = (jsonDecode(resp.body) as Map?)?['utc_minute'];
        if (m is num) {
          final n = DateTime.now().toUtc();
          return DateTime.utc(n.year, n.month, n.day)
              .add(Duration(minutes: m.toInt()))
              .toLocal();
        }
      }
    } catch (e) {
      _logger.w('usualWake failed: $e');
    }
    return null;
  }

  /// Shared Harmony: whose plans (of these people) include Harmony.
  Future<Map<String, bool>> sharedHarmony(List<int> ids) async {
    if (ids.isEmpty) return const {};
    try {
      final token = await _getToken();
      if (token == null) return const {};
      final resp = await http
          .get(Uri.parse('${await _baseUrl}/plan/harmony?ids=${ids.join(',')}'),
              headers: _authHeaders(token))
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final d = jsonDecode(resp.body);
        if (d is Map) {
          return {for (final e in d.entries) '${e.key}': e.value == true};
        }
      }
    } catch (e) {
      _logger.w('sharedHarmony failed: $e');
    }
    return const {};
  }

  Future<Map<String, dynamic>?> getSpacePlan(int spaceId) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http
          .get(Uri.parse('${await _baseUrl}/plan/space/$spaceId'),
              headers: _authHeaders(token))
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final d = jsonDecode(resp.body);
        if (d is Map<String, dynamic>) return d;
      }
    } catch (e) {
      _logger.w('getSpacePlan failed: $e');
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // "Our Space" — pinned relationship profiles (bond-as-a-place). All calls are
  // best-effort and fail soft (null / empty / false) so the friend list never
  // breaks if the backend isn't deployed yet or the network drops.
  // ---------------------------------------------------------------------------

  /// My pinned Spaces (hero first). Light shape: id, name, theme, is_primary,
  /// members, close_since, moment_count.

  /// 🔒 Seal Our Space words for [spaceId]'s members (SealSpace). Plain only
  /// when a member's Aluta can't read sealed Our Space yet (or the Space is
  /// just you); throws when it should be sealed but can't be right now — the
  /// caller's request fails rather than send the words in the clear.
  Future<String?> _sealSpaceText(int spaceId, String? text) async {
    if (text == null || text.trim().isEmpty) return text;
    // Never save a 🔒 placeholder back over the real words.
    if (text.contains(SealSpace.waitingForKey) ||
        text.contains(SealSpace.unlockFailed)) {
      throw StateError('locked text');
    }
    if (SealSpace.instance.scopeOfSpace(spaceId) == null) {
      await getSpace(spaceId); // learns its members
    }
    if (SealSpace.instance.scopeOfSpace(spaceId) == null) return text;
    try {
      return await SealSpace.instance.sealForSpace(spaceId, text);
    } on SealSpaceNotReady {
      return text;
    }
  }

  /// 🔒 A reaction in Our Space: the emoji sealed for its members the same
  /// way every time, so the server can still toggle and count it without
  /// learning which emoji it is. Plain while the partner's Aluta can't read
  /// sealed Our Space (as for its words). An empty one (a toggle-off) stays.
  Future<String> _sealReaction(int spaceId, String emoji,
      {required String item}) async {
    if (emoji.trim().isEmpty || SealScope.isSealed(emoji)) return emoji;
    // Already mine: send it exactly as the server holds it (a ❤️ from
    // before sealing is plain), so the tap takes it off rather than adding
    // a second one.
    final held = SealSpace.myReactionAsHeld['$item|${emoji.trim()}'];
    if (held != null) return held;
    if (SealSpace.instance.scopeOfSpace(spaceId) == null) {
      await getSpace(spaceId); // learns its members
    }
    if (SealSpace.instance.scopeOfSpace(spaceId) == null) return emoji;
    try {
      return await SealSpace.instance
          .sealForSpace(spaceId, emoji.trim(), fixed: true);
    } on SealSpaceNotReady {
      return emoji;
    }
  }

  /// A song's reference for Our Space (a local path, or a sealed song's
  /// address WITH its key), sealed for its members. A key never goes plain:
  /// throws when it should be sealed and can't be (the caller fails).
  Future<String?> _sealSongRef(int spaceId, String? ref) async {
    if (ref == null || ref.isEmpty) return ref;
    final keyed = _keyedAddress.hasMatch(ref);
    final s = await _sealSpaceText(spaceId, ref);
    if (keyed && (s == null || !SealScope.isSealed(s))) {
      throw StateError('song key not sealed');
    }
    return s;
  }

  static final _keyedAddress =
      RegExp(r'/attachments/[A-Za-z0-9_-]+#ask=[A-Za-z0-9_-]+');

  /// [ref] with a sealed file's key taken out: (bare ref, the address WITH
  /// its key sealed for Space [spaceId]). A key never goes plain: throws
  /// when it can't be sealed.
  Future<(String?, String?)> _splitMediaKey(int spaceId, String? ref) async {
    if (ref == null) return (null, null);
    final m = _keyedAddress.firstMatch(ref);
    if (m == null) return (ref, null);
    final keyed = m.group(0)!;
    final sealed = await _sealSpaceText(spaceId, keyed);
    if (sealed == null || !SealScope.isSealed(sealed)) {
      throw StateError('media key not sealed');
    }
    return (ref.replaceFirst(keyed, SealMedia.bare(keyed)), sealed);
  }

  /// The members of Space [spaceId] as its sealing scope knows them.
  Future<List<int>?> _spaceMembers(int spaceId) async {
    if (SealSpace.instance.scopeOfSpace(spaceId) == null) {
      await getSpace(spaceId); // learns its members
    }
    final s = SealSpace.instance.scopeOfSpace(spaceId);
    if (s == null) return null;
    final ids = [for (final x in s.split(',')) int.tryParse(x)];
    return ids.contains(null) ? null : ids.cast<int>();
  }

  /// Whether a file kept in Space [spaceId] can go sealed: every device of
  /// every member opens sealed Our Space media (m2).
  Future<bool> spaceCanSealMedia(int spaceId) async {
    final members = await _spaceMembers(spaceId);
    if (members == null) return false;
    try {
      return await SealIngress.canSealForMembers(members);
    } on SealError {
      rethrow;
    } catch (_) {
      return false;
    }
  }

  /// 🔒 Upload a photo / voice / video / song for Our Space [spaceId]:
  /// locked on this phone when its members' Aluta can open it (the address
  /// then carries the key — [addMoment] seals it beside the moment). Null
  /// when the upload failed. Throws when it should be locked but can't be
  /// right now.
  Future<String?> uploadSpaceMedia(int spaceId, List<int> bytes,
      {required String filename,
      required String mime,
      required String kind,
      bool ephemeral = false}) async {
    final seal = await spaceCanSealMedia(spaceId);
    Uint8List? key;
    List<int> up = bytes;
    String? path;
    if (seal) {
      if (!kIsWeb && bytes.length > SealMedia.maxBytes) {
        final dir = await getTemporaryDirectory();
        final stamp = DateTime.now().microsecondsSinceEpoch;
        final plain = '${dir.path}/aluta_seal_$stamp.plain';
        path = '${dir.path}/aluta_seal_$stamp.locked';
        try {
          await File(plain).writeAsBytes(bytes, flush: true);
          key = await SealMedia.sealFile(plain, path);
          up = const <int>[];
        } finally {
          await _dropTemp(plain);
        }
      } else {
        final (locked, k) = await SealMedia.sealInBackground(bytes);
        up = locked;
        key = k;
      }
    }
    final u = await uploadMedia(
        bytes: up,
        filePath: path,
        filename: key != null ? 'sealed' : filename,
        mime: key != null ? SealMedia.uploadMime : mime,
        sealedKind: key != null ? kind : null,
        ephemeral: ephemeral);
    final url = u?['url'] as String?;
    if (url == null || url.isEmpty) return null;
    if (key == null) return url;
    final keyed = SealMedia.withKey(url, key);
    // My own copy opens at once.
    unawaited(MediaStore.instance
        .putBytes('${await _baseUrl}$keyed', Uint8List.fromList(bytes)));
    return keyed;
  }

  /// Same, for the bond with [partnerId] (you and them).
  Future<String?> _sealPairText(int partnerId, String? text,
      {bool fixed = false}) async {
    if (text == null || text.trim().isEmpty) return text;
    final me = await SealIngress.myUid();
    if (me == null) return text;
    try {
      return await SealSpace.instance
          .seal([me, partnerId], text, fixed: fixed);
    } on SealSpaceNotReady {
      return text;
    }
  }

  Future<List<Map<String, dynamic>>> listSpaces() =>
      _shareList('spaces', _listSpacesNow);

  Future<List<Map<String, dynamic>>> _listSpacesNow() async {
    try {
      final token = await _getToken();
      if (token == null) return [];
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/spaces'),
        headers: _authHeaders(token),
      ).timeout(const Duration(seconds: 15));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map && data['spaces'] is List) {
          return (data['spaces'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
      }
      return [];
    } catch (e) {
      _logger.w('listSpaces failed: $e');
      return [];
    }
  }

  /// Our Playlist (the bond's shared crate), newest first. [] on failure.
  Future<List<Map<String, dynamic>>> getPlaylist(int spaceId) async {
    try {
      final token = await _getToken();
      if (token == null) return [];
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/playlist'),
        headers: _authHeaders(token),
      ).timeout(const Duration(seconds: 15));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map && data['tracks'] is List) {
          return (data['tracks'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
      }
      return [];
    } catch (e) {
      _logger.w('getPlaylist failed: $e');
      return [];
    }
  }

  /// Pin a bond. On success returns the full Space. When the free-tier cap is
  /// hit the server answers 402 → returns {'error':'together_required', ...} so
  /// the caller can show an upsell instead of a generic failure. Other failures
  /// return null.
  Future<Map<String, dynamic>?> createSpace({
    required List<int> memberIds,
    String? name,
    String? theme,
  }) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      // 🔒 The name is sealed for the Space's members. A couple's key (the
      // two of you) can be made before the Space exists, so the name goes
      // sealed at once (the partner's invite carries it). A group Space's
      // key needs the Space: it's named, sealed, as soon as it exists.
      var nm = (name ?? '').trim();
      String? sentName;
      final me = await SealIngress.myUid();
      if (nm.isNotEmpty && memberIds.length == 1 && me != null) {
        try {
          sentName = await SealSpace.instance.seal([me, memberIds.first], nm);
        } on SealSpaceNotReady {
          sentName = nm; // their Aluta can't read sealed Spaces yet
        }
        nm = ''; // nothing left to name afterwards
      }
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/spaces'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'member_ids': memberIds,
          'name': ?sentName,
          'theme': ?theme,
        }),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) {
          final sid = (data['id'] as num?)?.toInt();
          if (nm.isNotEmpty && sid != null) {
            final named = await updateSpace(sid, name: nm);
            if (named != null) return named;
            data['name'] = nm;
          }
          return data;
        }
        return null;
      }
      if (resp.statusCode == 402 || resp.statusCode == 409) {
        String detail = resp.statusCode == 409
            ? 'You already have a Space with this person.'
            : 'Upgrade to Together to pin more Spaces.';
        try {
          final d = await SealSpace.instance.decode(resp.body);
          if (d is Map && d['detail'] is String) detail = d['detail'];
        } catch (_) {}
        return {
          'error': resp.statusCode == 409 ? 'duplicate' : 'together_required',
          'detail': detail,
        };
      }
      return null;
    } catch (e) {
      _logger.w('createSpace failed: $e');
      return null;
    }
  }

  /// Send a bond request to a friend. Nothing is created until they accept.
  /// Returns the request map on success; on 402/409 returns {'error', 'detail'}
  /// so the caller can upsell / explain; null on other failures.
  Future<Map<String, dynamic>?> requestBond({
    required int memberId,
    String? name,
  }) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/spaces/request'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'member_id': memberId,
          'name': ?name,
        }),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) return data;
        return null;
      }
      if (resp.statusCode == 402 || resp.statusCode == 409) {
        String detail = 'Could not send that request.';
        try {
          final d = await SealSpace.instance.decode(resp.body);
          if (d is Map && d['detail'] is String) detail = d['detail'];
        } catch (_) {}
        return {
          'error': resp.statusCode == 402 ? 'together_required' : 'conflict',
          'detail': detail,
        };
      }
      return null;
    } catch (e) {
      _logger.w('requestBond failed: $e');
      return null;
    }
  }

  /// Pending bond requests: {'incoming': [...], 'outgoing': [...]}.
  Future<Map<String, dynamic>> listBondRequests() async {
    try {
      final token = await _getToken();
      if (token == null) return {'incoming': [], 'outgoing': []};
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/spaces/requests'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      return {'incoming': [], 'outgoing': []};
    } catch (e) {
      _logger.w('listBondRequests failed: $e');
      return {'incoming': [], 'outgoing': []};
    }
  }

  /// Accept a bond request → the Space is created for both. Returns the full
  /// Space on success, or {'error','detail'} on 402/409.
  Future<Map<String, dynamic>?> acceptBondRequest(int requestId) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/spaces/requests/$requestId/accept'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) return data;
        return null;
      }
      if (resp.statusCode == 402 || resp.statusCode == 409) {
        String detail = 'Could not accept that request.';
        try {
          final d = await SealSpace.instance.decode(resp.body);
          if (d is Map && d['detail'] is String) detail = d['detail'];
        } catch (_) {}
        return {
          'error': resp.statusCode == 402 ? 'together_required' : 'conflict',
          'detail': detail,
        };
      }
      return null;
    } catch (e) {
      _logger.w('acceptBondRequest failed: $e');
      return null;
    }
  }

  /// Decline a bond request (recipient).
  Future<bool> declineBondRequest(int requestId) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/spaces/requests/$requestId/decline'),
        headers: _authHeaders(token),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.w('declineBondRequest failed: $e');
      return false;
    }
  }

  /// Withdraw a bond request you sent (requester).
  Future<bool> cancelBondRequest(int requestId) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/spaces/requests/$requestId/cancel'),
        headers: _authHeaders(token),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.w('cancelBondRequest failed: $e');
      return false;
    }
  }

  /// Full detail for one Space: members, stats, moments.
  // A space read already on its way is joined, not repeated: one live event
  // reloads the open Our Space page AND an open memory, each asking for the
  // same full space at the same moment. Each caller gets its own copy.
  static final Map<int, Future<Map<String, dynamic>?>> _spaceReads = {};

  Future<Map<String, dynamic>?> getSpace(int id) async {
    final f = _spaceReads[id] ??= _getSpaceNow(id).whenComplete(() {
      _spaceReads.remove(id);
    });
    final m = await f;
    return m == null ? null : _copyMap(m);
  }

  Future<Map<String, dynamic>?> _getSpaceNow(int id) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/spaces/$id'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      return null;
    } catch (e) {
      _logger.w('getSpace failed: $e');
      return null;
    }
  }

  /// Edit a Space's name / theme / primary flag. Returns the updated Space.
  Future<Map<String, dynamic>?> updateSpace(
    int id, {
    String? name,
    String? theme,
    bool? isPrimary,
    String? backgroundUrl,
    String? backgroundStyle, // 'default' | 'motif' | 'watermark' (no photo)
  }) async {
    try {
      // 🔒 A Space's name is sealed for its members (like its words).
      if (name != null && name.trim().isNotEmpty) {
        name = await _sealSpaceText(id, name.trim());
      }
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.patch(
        Uri.parse('${await _baseUrl}/spaces/$id'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'name': ?name,
          'theme': ?theme,
          'is_primary': ?isPrimary,
          'background_url': ?backgroundUrl,
          'background_style': ?backgroundStyle,
        }),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      return null;
    } catch (e) {
      _logger.w('updateSpace failed: $e');
      return null;
    }
  }

  /// Unpin a Space.
  Future<bool> deleteSpace(int id) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.delete(
        Uri.parse('${await _baseUrl}/spaces/$id'),
        headers: _authHeaders(token),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.w('deleteSpace failed: $e');
      return false;
    }
  }

  /// Pin a moment (dedication|voice|photo|song|note) into a Space.
  /// Resolve whether the caller is bonded (Our Space) with [partnerId], and if
  /// so the caller's own Space id for that bond — so a chat can gate the
  /// "Keepsake" action and deep-link into Our Space. Returns null on failure.
  Future<Map<String, dynamic>?> getBondWith(int partnerId) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/spaces/with/$partnerId'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      return null;
    } catch (e) {
      _logger.w('getBondWith failed: $e');
      return null;
    }
  }

  /// Save a listen-together session as a `listen` moment in the caller's bond
  /// space with [partnerId]. Resolves the bond server-side; null if not bonded
  /// (409) or on error.
  Future<Map<String, dynamic>?> saveListenMoment(
    int partnerId, {
    required String caption,
    String? ref,
  }) async {
    try {
      // 🔒 Our Space words are sealed for its members.
      caption = (await _sealPairText(partnerId, caption))!;
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/spaces/with/$partnerId/moments'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'kind': 'listen',
          'ref': ?ref,
          'caption': caption,
        }),
      );
      if (resp.statusCode == 413) SessionEvents.instance.markSpaceFull();
      if (resp.statusCode == 402) SessionEvents.instance.markSpaceReadOnly();
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      return null;
    } catch (e) {
      _logger.w('saveListenMoment failed: $e');
      return null;
    }
  }

  Future<Map<String, dynamic>?> addMoment(
    int spaceId, {
    required String kind,
    String? ref,
    String? caption,
  }) async {
    try {
      // 🔒 Our Space words are sealed for its members.
      caption = await _sealSpaceText(spaceId, caption);
      // A kept heart carries its words inside its ref (the snapshot).
      String? refKey;
      // A kept heart carries its words inside its ref; a kept song its title
      // (🔒 sealed whole, like the heart — its address inside included).
      if (kind == 'heart' || kind == 'song' || kind == 'dedication') {
        final keyed = ref != null && _keyedAddress.hasMatch(ref);
        ref = await _sealSpaceText(spaceId, ref);
        // A sealed file's key inside the snapshot never goes plain.
        if (keyed && !SealScope.isSealed(ref)) return null;
      } else {
        // A sealed photo / voice / song: the key travels sealed beside it.
        (ref, refKey) = await _splitMediaKey(spaceId, ref);
      }
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/moments'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'kind': kind,
          'ref': ?ref,
          'ref_key': ?refKey,
          'caption': ?caption,
        }),
      );
      if (resp.statusCode == 413) SessionEvents.instance.markSpaceFull();
      if (resp.statusCode == 402) SessionEvents.instance.markSpaceReadOnly();
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      return null;
    } catch (e) {
      _logger.w('addMoment failed: $e');
      return null;
    }
  }

  /// Self-heal a kept moment's [ref] (e.g. a heart's snapshot once the chat
  /// message is gone). Either partner may. true on success.
  Future<bool> healMomentRef(int spaceId, int momentId, String ref) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      // 🔒 A kept heart's snapshot carries its words: sealed like the rest.
      String? refKey;
      if (ref.contains('"snap"')) {
        ref = (await _sealSpaceText(spaceId, ref))!;
      } else {
        final split = await _splitMediaKey(spaceId, ref);
        ref = split.$1 ?? ref;
        refKey = split.$2;
      }
      final resp = await http.patch(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/moments/$momentId/ref'),
        headers: _authHeaders(token),
        body: jsonEncode({'ref': ref, 'ref_key': ?refKey}),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.w('healMomentRef failed: $e');
      return false;
    }
  }

  /// React to a moment with an emoji (a heart). Sending the same one again — or
  /// an empty string — toggles it off. Returns the server's `my_reaction`
  /// (emoji or null) on success, or null on failure.
  Future<Map<String, dynamic>?> reactMoment(
      int spaceId, int momentId, String emoji) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/moments/$momentId/react'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'emoji': await _sealReaction(spaceId, emoji, item: 'm$momentId')
        }),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      return null;
    } catch (e) {
      _logger.w('reactMoment failed: $e');
      return null;
    }
  }

  /// Comments on a pinned moment (mirrors the diary threads).
  Future<List<Map<String, dynamic>>> getMomentComments(
      int spaceId, int momentId) async {
    try {
      final token = await _getToken();
      if (token == null) return const [];
      final resp = await http.get(
        Uri.parse(
            '${await _baseUrl}/spaces/$spaceId/moments/$momentId/comments'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        final list = (data is Map ? data['comments'] : data) as List?;
        return (list ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
      return const [];
    } catch (e) {
      _logger.w('getMomentComments failed: $e');
      return const [];
    }
  }

  Future<Map<String, dynamic>?> addMomentComment(
      int spaceId, int momentId, String body) async {
    try {
      // 🔒 Our Space words are sealed for its members.
      body = (await _sealSpaceText(spaceId, body))!;
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse(
            '${await _baseUrl}/spaces/$spaceId/moments/$momentId/comments'),
        headers: _authHeaders(token),
        body: jsonEncode({'body': body}),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      return null;
    } catch (e) {
      _logger.w('addMomentComment failed: $e');
      return null;
    }
  }

  Future<Map<String, dynamic>?> editMomentComment(
      int spaceId, int momentId, int commentId, String body) async {
    try {
      // 🔒 Our Space words are sealed for its members.
      body = (await _sealSpaceText(spaceId, body))!;
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.patch(
        Uri.parse(
            '${await _baseUrl}/spaces/$spaceId/moments/$momentId/comments/$commentId'),
        headers: _authHeaders(token),
        body: jsonEncode({'body': body}),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      return null;
    } catch (e) {
      _logger.w('editMomentComment failed: $e');
      return null;
    }
  }

  Future<bool> deleteMomentComment(
      int spaceId, int momentId, int commentId) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.delete(
        Uri.parse(
            '${await _baseUrl}/spaces/$spaceId/moments/$momentId/comments/$commentId'),
        headers: _authHeaders(token),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.w('deleteMomentComment failed: $e');
      return false;
    }
  }

  /// Decline a ringing call from the notification while the app is closed
  /// (server relays `call_decline` to the caller). True when accepted.
  Future<bool> declineCallFromShade(int callerId) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http
          .post(
            Uri.parse('${await _baseUrl}/calls/decline'),
            headers: _authHeaders(token),
            body: jsonEncode({'caller_id': callerId}),
          )
          .timeout(const Duration(seconds: 10));
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.w('declineCallFromShade failed: $e');
      return false;
    }
  }

  /// "Thinking of you" — a one-tap ping to the bond's partner (no payload).
  /// [ok] when the server accepted it (delivery beyond is best-effort);
  /// otherwise [msg] says why in plain words, and [retry] whether trying again
  /// could help (connection / server blips, not a missing partner).
  Future<({bool ok, bool retry, String msg})> nudgePartner(int spaceId) async {
    try {
      final token = await _getToken();
      if (token == null) {
        return (ok: false, retry: false, msg: 'Please sign in again to send it');
      }
      final resp = await http
          .post(
            Uri.parse('${await _baseUrl}/spaces/$spaceId/nudge'),
            headers: _authHeaders(token),
          )
          .timeout(const Duration(seconds: 12));
      final code = resp.statusCode;
      if (code >= 200 && code < 300) return (ok: true, retry: false, msg: '');
      String? detail;
      try {
        final d = await SealSpace.instance.decode(resp.body);
        if (d is Map && d['detail'] is String) detail = d['detail'] as String;
      } catch (_) {
        // Not JSON — fall back to the generic wording below.
      }
      if (code == 401 || code == 403) {
        return (ok: false, retry: false, msg: 'Your session expired — sign in again');
      }
      if (code == 404) {
        return (
          ok: false,
          retry: false,
          msg: "This Space isn't on the server anymore — reopen Our Space"
        );
      }
      if (code >= 400 && code < 500) {
        return (ok: false, retry: false, msg: detail ?? 'Could not send it');
      }
      return (
        ok: false,
        retry: true,
        msg: 'Ozily is busy right now — try again in a moment'
      );
    } on TimeoutException {
      return (
        ok: false,
        retry: true,
        msg: 'Your connection is slow — it timed out, try again'
      );
    } catch (e) {
      _logger.w('nudgePartner failed: $e');
      return (
        ok: false,
        retry: true,
        msg: "Couldn't reach Ozily — check your internet"
      );
    }
  }

  /// Point a soundtrack song at a freshly re-shared copy (self-heal).
  Future<bool> healTrackAudio(int spaceId, int trackId, String url) async {
    try {
      // 🔒 A sealed fresh copy: its key sealed beside the address.
      final (bare, key) = await _splitMediaKey(spaceId, url);
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.patch(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/playlist/$trackId/audio'),
        headers: _authHeaders(token),
        body: jsonEncode({'audio_url': bare, 'audio_url_key': ?key}),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.w('healTrackAudio failed: $e');
      return false;
    }
  }

  /// Add a song to "Our Playlist" (the shared crate). Returns the created track
  /// map on success, or null on failure.
  Future<Map<String, dynamic>?> addTrack(
    int spaceId, {
    required String title,
    String? artist,
    String? ref,
    String? memo,
    String? source,
    String? audioUrl,
  }) async {
    try {
      // 🔒 Our Space words are sealed for its members; so is the adder's
      // file reference, and a sealed song copy's key goes sealed beside its
      // address (the title stays readable: it's how the playlist finds the
      // same song twice — said in the policy).
      memo = await _sealSpaceText(spaceId, memo);
      ref = await _sealSongRef(spaceId, ref);
      String? audioKey;
      (audioUrl, audioKey) = await _splitMediaKey(spaceId, audioUrl);
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/playlist'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'title': title,
          'artist': ?artist,
          'ref': ?ref,
          'memo': ?memo,
          'source': ?source,
          'audio_url': ?audioUrl,
          'audio_url_key': ?audioKey,
        }),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      return null;
    } catch (e) {
      _logger.w('addTrack failed: $e');
      return null;
    }
  }

  /// Remove a track from the shared crate.
  /// Remove a crate track. Returns the HTTP status code (or -1 on a network/
  /// exception) so the caller can surface a precise reason.
  Future<int> removeTrack(int spaceId, int trackId) async {
    try {
      final token = await _getToken();
      if (token == null) return 401;
      final resp = await http.delete(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/playlist/$trackId'),
        headers: _authHeaders(token),
      );
      _logger.w('removeTrack status ${resp.statusCode}: ${resp.body}');
      return resp.statusCode;
    } catch (e) {
      _logger.w('removeTrack failed: $e');
      return -1;
    }
  }

  /// Attach / edit the one-line memory on a soundtrack track. Pass an empty
  /// string to clear it. Returns the updated track map, or null on failure.
  Future<Map<String, dynamic>?> annotateTrack(
      int spaceId, int trackId, String? memo) async {
    try {
      // 🔒 Our Space words are sealed for its members.
      memo = await _sealSpaceText(spaceId, memo);
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.patch(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/playlist/$trackId'),
        headers: _authHeaders(token),
        body: jsonEncode({'memo': memo ?? ''}),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      return null;
    } catch (e) {
      _logger.w('annotateTrack failed: $e');
      return null;
    }
  }

  /// Heartbeat tap — a wordless "thinking of you" to the partner of this
  /// Space. Returns true when sent (false = too soon / offline).
  Future<bool> sendHeartbeat(int spaceId) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/heartbeat'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) return false;
      final d = await SealSpace.instance.decode(resp.body);
      return d is Map && d['sent'] == true;
    } catch (e) {
      _logger.w('sendHeartbeat failed: $e');
      return false;
    }
  }

  /// Today's "Us" question for this bond (prompt + my/partner answers).
  /// The bond's "In tune" streak: current/longest days, stage, next milestone,
  /// earned unlocks, and any freshly-granted ones (new_unlocks).
  Future<Map<String, dynamic>?> getStreak(int spaceId) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/streak'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final d = await SealSpace.instance.decode(resp.body);
        if (d is Map<String, dynamic>) return d;
      }
      return null;
    } catch (e) {
      _logger.w('getStreak failed: $e');
      return null;
    }
  }

  /// Is my bond partner on an older Aluta? {behind, partner_version,
  /// latest, note, nudged} — or null (offline / not a live bond).
  /// A real cover for an untagged song: the URL, '' when nothing matched
  /// closely enough, or null when the server couldn't be reached (retry).
  Future<String?> coverFor({required String title, required String artist}) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final uri = Uri.parse('${await _baseUrl}/music/cover').replace(
          queryParameters: {'title': title, 'artist': artist});
      final resp = await http
          .get(uri, headers: _authHeaders(token))
          .timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200) return null;
      final d = jsonDecode(resp.body);
      final u = d is Map ? d['url'] : null;
      return u is String ? u : '';
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> getPartnerApp(int spaceId) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http
          .get(
            Uri.parse('${await _baseUrl}/spaces/$spaceId/partner-app'),
            headers: _authHeaders(token),
          )
          .timeout(const Duration(seconds: 12));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final d = await SealSpace.instance.decode(resp.body);
        if (d is Map<String, dynamic>) return d;
      }
      return null;
    } catch (e) {
      _logger.w('getPartnerApp failed: $e');
      return null;
    }
  }

  /// The update card's "💞 they're already on 1.0.9": my accepted, mutual
  /// bond partners who already run [version] ({user_id, name, phone,
  /// version, since}). Empty on any failure — it's only a warm extra.
  Future<List<Map<String, dynamic>>> getPartnersOn(String version) async {
    try {
      final token = await _getToken();
      if (token == null) return const [];
      final resp = await http
          .get(
            Uri.parse('${await _baseUrl}/spaces/partners-on'
                '?version=${Uri.encodeQueryComponent(version)}'),
            headers: _authHeaders(token),
          )
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final d = await SealSpace.instance.decode(resp.body);
        final list = d is Map ? d['partners'] : null;
        if (list is List) {
          return [
            for (final m in list)
              if (m is Map) Map<String, dynamic>.from(m),
          ];
        }
      }
      return const [];
    } catch (e) {
      _logger.w('getPartnersOn failed: $e');
      return const [];
    }
  }

  /// "Bring them along" — invite my partner to the newest Aluta (once per
  /// version). [msg] says why it didn't go, in plain words.
  Future<({bool ok, String msg})> sendUpdateNudge(int spaceId) async {
    try {
      final token = await _getToken();
      if (token == null) {
        return (ok: false, msg: 'Please sign in again to send it');
      }
      final resp = await http
          .post(
            Uri.parse('${await _baseUrl}/spaces/$spaceId/update-nudge'),
            headers: _authHeaders(token),
          )
          .timeout(const Duration(seconds: 12));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return (ok: true, msg: '');
      }
      String? detail;
      try {
        final d = await SealSpace.instance.decode(resp.body);
        if (d is Map && d['detail'] is String) detail = d['detail'] as String;
      } catch (_) {
        // Not JSON — the generic wording below.
      }
      return (ok: false, msg: detail ?? 'Couldn’t send it — try again');
    } catch (e) {
      _logger.w('sendUpdateNudge failed: $e');
      return (ok: false, msg: "Couldn't reach Ozily — check your internet");
    }
  }

  /// "This month in your words": counts of the pair's own warm phrases
  /// this month ({month, items: [{phrase, me, them, total}]}), or null.
  Future<Map<String, dynamic>?> getSpaceWords(int spaceId) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/words'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final d = await SealSpace.instance.decode(resp.body);
        if (d is Map<String, dynamic>) return d;
      }
      return null;
    } catch (e) {
      _logger.w('getSpaceWords failed: $e');
      return null;
    }
  }

  /// The full, playable Monthly Mixtape recap for a calendar month (YYYY-MM).
  Future<Map<String, dynamic>?> getRecap(int spaceId, String month) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/recap/$month'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final d = await SealSpace.instance.decode(resp.body);
        if (d is Map<String, dynamic>) return d;
      }
      return null;
    } catch (e) {
      _logger.w('getRecap failed: $e');
      return null;
    }
  }

  /// Months (last ~12) that have shared content + `latest_ready` (the finished
  /// month the dashboard card offers).
  Future<Map<String, dynamic>?> listRecaps(int spaceId) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/recaps'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final d = await SealSpace.instance.decode(resp.body);
        if (d is Map<String, dynamic>) return d;
      }
      return null;
    } catch (e) {
      _logger.w('listRecaps failed: $e');
      return null;
    }
  }

  Future<Map<String, dynamic>?> getQuestion(int spaceId) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/question'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final d = await SealSpace.instance.decode(resp.body);
        if (d is Map<String, dynamic>) return d;
      }
      return null;
    } catch (e) {
      _logger.w('getQuestion failed: $e');
      return null;
    }
  }

  /// Answer today's question (text or a song). Returns the new question state.
  Future<Map<String, dynamic>?> answerQuestion(
    int spaceId, {
    String? answerText,
    String? trackTitle,
    String? trackArtist,
    String? trackRef,
    String? mood,
  }) async {
    try {
      // 🔒 Our Space words are sealed for its members — and so is the song's
      // reference (a local path, or a sealed song's address WITH its key).
      answerText = await _sealSpaceText(spaceId, answerText);
      trackRef = await _sealSongRef(spaceId, trackRef);
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/question'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'answer_text': ?answerText,
          'track_title': ?trackTitle,
          'track_artist': ?trackArtist,
          'track_ref': ?trackRef,
          'mood': ?mood,
        }),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final d = await SealSpace.instance.decode(resp.body);
        if (d is Map<String, dynamic>) return d;
      }
      return null;
    } catch (e) {
      _logger.w('answerQuestion failed: $e');
      return null;
    }
  }

  /// Past questions this bond both answered, newest first.
  Future<Map<String, dynamic>?> getQuestionArchive(int spaceId) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/question/archive'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final d = await SealSpace.instance.decode(resp.body);
        if (d is Map<String, dynamic>) return d;
      }
      return null;
    } catch (e) {
      _logger.w('getQuestionArchive failed: $e');
      return null;
    }
  }

  /// Send a dedication (song + mood + line). Returns the created dedication.
  Future<Map<String, dynamic>?> createDedication(
    int spaceId, {
    required String title,
    String? artist,
    String? ref,
    String? mood,
    String? note,
    String? voiceNoteUrl,
  }) async {
    try {
      // 🔒 Our Space words are sealed for its members; so is the song's
      // reference (it can be a sealed song's address WITH its key — that
      // went plain before), and a sealed voice note's key goes sealed beside
      // its address.
      note = await _sealSpaceText(spaceId, note);
      ref = await _sealSongRef(spaceId, ref);
      String? voiceKey;
      (voiceNoteUrl, voiceKey) = await _splitMediaKey(spaceId, voiceNoteUrl);
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/dedications'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'track_title': title,
          'track_artist': ?artist,
          'track_ref': ?ref,
          'mood': ?mood,
          'note': ?note,
          'voice_note_url': ?voiceNoteUrl,
          'voice_note_url_key': ?voiceKey,
        }),
      );
      if (resp.statusCode == 413) SessionEvents.instance.markSpaceFull();
      if (resp.statusCode == 402) SessionEvents.instance.markSpaceReadOnly();
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final d = await SealSpace.instance.decode(resp.body);
        if (d is Map<String, dynamic>) return d;
      }
      return null;
    } catch (e) {
      _logger.w('createDedication failed: $e');
      return null;
    }
  }

  /// All love capsules in this bond (sealed + opened), soonest-unlock first.
  Future<List<Map<String, dynamic>>> getCapsules(int spaceId) async {
    try {
      final token = await _getToken();
      if (token == null) return const [];
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/capsules'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        final list = (data is Map ? data['capsules'] : data) as List?;
        return (list ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
      return const [];
    } catch (e) {
      _logger.w('getCapsules failed: $e');
      return const [];
    }
  }

  /// Seal a love capsule to unlock at [unlockAtIso] (ISO-8601, future).
  Future<Map<String, dynamic>?> createCapsule(
    int spaceId, {
    String? trackTitle,
    String? trackArtist,
    String? trackRef,
    String? message,
    String? mediaUrl,
    required String unlockAtIso,
    String mode = 'message',
  }) async {
    try {
      // 🔒 Our Space words are sealed for its members — and so is the song's
      // reference (a local path, or a sealed song's address WITH its key).
      message = await _sealSpaceText(spaceId, message);
      trackRef = await _sealSongRef(spaceId, trackRef);
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/capsules'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'track_title': ?trackTitle,
          'track_artist': ?trackArtist,
          'track_ref': ?trackRef,
          'message': ?message,
          'media_url': ?mediaUrl,
          'unlock_at': unlockAtIso,
          'mode': mode,
        }),
      );
      if (resp.statusCode == 413) SessionEvents.instance.markSpaceFull();
      if (resp.statusCode == 402) SessionEvents.instance.markSpaceReadOnly();
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final d = await SealSpace.instance.decode(resp.body);
        if (d is Map<String, dynamic>) return d;
      }
      return null;
    } catch (e) {
      _logger.w('createCapsule failed: $e');
      return null;
    }
  }

  /// Open a capsule once it has unlocked (server refuses while still sealed).
  Future<Map<String, dynamic>?> openCapsule(int spaceId, int capsuleId) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/capsules/$capsuleId/open'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final d = await SealSpace.instance.decode(resp.body);
        if (d is Map<String, dynamic>) return d;
      }
      return null;
    } catch (e) {
      _logger.w('openCapsule failed: $e');
      return null;
    }
  }

  /// Cancel a still-sealed capsule (creator only).
  Future<bool> deleteCapsule(int spaceId, int capsuleId) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.delete(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/capsules/$capsuleId'),
        headers: _authHeaders(token),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.w('deleteCapsule failed: $e');
      return false;
    }
  }

  /// All dedications in this bond (sent + received), newest first.
  Future<Map<String, dynamic>?> getDedications(int spaceId) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/dedications'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final d = await SealSpace.instance.decode(resp.body);
        if (d is Map<String, dynamic>) return d;
      }
      return null;
    } catch (e) {
      _logger.w('getDedications failed: $e');
      return null;
    }
  }

  /// Mark a received dedication as opened.
  Future<Map<String, dynamic>?> openDedication(
      int spaceId, int dedicationId) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse(
            '${await _baseUrl}/spaces/$spaceId/dedications/$dedicationId/open'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final d = await SealSpace.instance.decode(resp.body);
        if (d is Map<String, dynamic>) return d;
      }
      return null;
    } catch (e) {
      _logger.w('openDedication failed: $e');
      return null;
    }
  }

  // ── Our Diary (shared notebook: memories + plans) ──────────────────────────
  /// Fetch the shared diary for a space (plans-first, soonest upcoming). Returns
  /// the list of entry maps, or an empty list on failure.
  Future<List<Map<String, dynamic>>> getDiary(int spaceId) async {
    try {
      final token = await _getToken();
      if (token == null) return const [];
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/diary'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        final list = (data is Map ? data['entries'] : data) as List?;
        return (list ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
      return const [];
    } catch (e) {
      _logger.w('getDiary failed: $e');
      return const [];
    }
  }

  /// Write a diary entry. [kind] is 'memory' or 'plan'; [planDate] ('YYYY-MM-DD')
  /// and [pinned] apply to plans. Returns the created entry map, or null.
  Future<Map<String, dynamic>?> addDiaryEntry(
    int spaceId, {
    required String kind,
    required String body,
    String? title,
    String? planDate,
    bool pinned = false,
    String? font,
    int? sourceMomentId,
    String? sourceThumb,
  }) async {
    try {
      // 🔒 Our Space words are sealed for its members.
      body = (await _sealSpaceText(spaceId, body))!;
      title = await _sealSpaceText(spaceId, title);
      // A sealed moment's photo address carries its key: sealed too (never
      // plain — left out when it can't be).
      if (sourceThumb != null && SealMedia.isSealed(sourceThumb)) {
        final s = await _sealSpaceText(spaceId, sourceThumb);
        sourceThumb = s != null && SealScope.isSealed(s) ? s : null;
      }
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/diary'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'kind': kind,
          'body': body,
          'title': ?title,
          'plan_date': ?planDate,
          'pinned': pinned,
          'font': ?font,
          'source_moment_id': ?sourceMomentId,
          'source_thumb': ?sourceThumb,
        }),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      return null;
    } catch (e) {
      _logger.w('addDiaryEntry failed: $e');
      return null;
    }
  }

  /// Edit a diary entry — only the fields you pass change. Pass an empty
  /// [planDate] to clear a plan's date. Returns the updated entry map, or null.
  Future<Map<String, dynamic>?> editDiaryEntry(
    int spaceId,
    int entryId, {
    String? kind,
    String? body,
    String? title,
    String? planDate,
    bool? pinned,
    String? font,
  }) async {
    try {
      // 🔒 Our Space words are sealed for its members.
      body = await _sealSpaceText(spaceId, body);
      title = await _sealSpaceText(spaceId, title);
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.patch(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/diary/$entryId'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'kind': ?kind,
          'body': ?body,
          'title': ?title,
          'plan_date': ?planDate,
          'pinned': ?pinned,
          'font': ?font,
        }),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      return null;
    } catch (e) {
      _logger.w('editDiaryEntry failed: $e');
      return null;
    }
  }

  /// Remove a diary entry (either partner can prune the shared notebook).
  Future<bool> deleteDiaryEntry(int spaceId, int entryId) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.delete(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/diary/$entryId'),
        headers: _authHeaders(token),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.w('deleteDiaryEntry failed: $e');
      return false;
    }
  }

  /// Toggle an emoji reaction on a diary entry. Returns the refreshed entry map
  /// (with updated reactions/my_reactions), or null on failure.
  Future<Map<String, dynamic>?> reactDiaryEntry(
      int spaceId, int entryId, String emoji) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/diary/$entryId/react'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'emoji': await _sealReaction(spaceId, emoji, item: 'd$entryId')
        }),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      return null;
    } catch (e) {
      _logger.w('reactDiaryEntry failed: $e');
      return null;
    }
  }

  /// The comment thread under a diary entry (oldest-first).
  Future<List<Map<String, dynamic>>> getDiaryComments(
      int spaceId, int entryId) async {
    try {
      final token = await _getToken();
      if (token == null) return const [];
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/diary/$entryId/comments'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        final list = (data is Map ? data['comments'] : data) as List?;
        return (list ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
      return const [];
    } catch (e) {
      _logger.w('getDiaryComments failed: $e');
      return const [];
    }
  }

  /// Add a comment to a diary entry's thread. Returns the created comment, or null.
  Future<Map<String, dynamic>?> addDiaryComment(
      int spaceId, int entryId, String body) async {
    try {
      // 🔒 Our Space words are sealed for its members.
      body = (await _sealSpaceText(spaceId, body))!;
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/diary/$entryId/comments'),
        headers: _authHeaders(token),
        body: jsonEncode({'body': body}),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      return null;
    } catch (e) {
      _logger.w('addDiaryComment failed: $e');
      return null;
    }
  }

  /// Edit one of your own diary comments; returns the updated comment or null.
  Future<Map<String, dynamic>?> editDiaryComment(
      int spaceId, int entryId, int commentId, String body) async {
    try {
      // 🔒 Our Space words are sealed for its members.
      body = (await _sealSpaceText(spaceId, body))!;
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.patch(
        Uri.parse(
            '${await _baseUrl}/spaces/$spaceId/diary/$entryId/comments/$commentId'),
        headers: _authHeaders(token),
        body: jsonEncode({'body': body}),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      return null;
    } catch (e) {
      _logger.w('editDiaryComment failed: $e');
      return null;
    }
  }

  /// Delete one of your own diary comments.
  Future<bool> deleteDiaryComment(
      int spaceId, int entryId, int commentId) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.delete(
        Uri.parse(
            '${await _baseUrl}/spaces/$spaceId/diary/$entryId/comments/$commentId'),
        headers: _authHeaders(token),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.w('deleteDiaryComment failed: $e');
      return false;
    }
  }

  /// Remove a pinned moment.
  Future<bool> deleteMoment(int spaceId, int momentId) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.delete(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/moments/$momentId'),
        headers: _authHeaders(token),
      );
      final ok = resp.statusCode >= 200 && resp.statusCode < 300;
      if (ok) {
        // 🔒 A sealed photo / voice / song: its opened copy leaves this
        // device too (as a deleted chat message's does).
        try {
          final d = await SealSpace.instance.decode(resp.body);
          final hit = d is Map
              ? _keyedAddress.firstMatch('${d['ref'] ?? ''}')
              : null;
          final key = hit == null ? null : SealMedia.keyOf(hit.group(0));
          if (key != null) unawaited(MediaStore.instance.removeSealed(key));
        } catch (_) {}
      }
      return ok;
    } catch (e) {
      _logger.w('deleteMoment failed: $e');
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Group conversations (DMs keep using the legacy /messages endpoints above)
  // ---------------------------------------------------------------------------

  /// All my conversations (groups + DMs) with last-message + unread, newest
  /// first. Returns raw maps (see ConversationOut on the server).
  Future<List<Map<String, dynamic>>> listConversations() =>
      _shareList('conversations', _listConversationsNow);

  Future<List<Map<String, dynamic>>> _listConversationsNow() async {
    try {
      final token = await _getToken();
      if (token == null) return [];
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/conversations'),
        headers: _authHeaders(token),
      ).timeout(const Duration(seconds: 15));
      if (resp.statusCode == 200) {
        final body = jsonDecode(resp.body);
        if (body is List) {
          final rows = body.whereType<Map<String, dynamic>>().toList();
          // 🔒 Sealed group names / photos, and last messages, read with
          // each group's key.
          final asked = <String>{};
          for (final r in rows) {
            await SealIngress.openGroupMeta(r, asked: asked);
          }
          await SealIngress.groupPreviews(rows);
          return rows;
        }
      }
      return [];
    } catch (e) {
      _logger.e('listConversations exception: $e');
      return [];
    }
  }

  /// Create a group. Returns the created conversation map, or null.
  /// Why the last group create / member add was refused, in the server's
  /// words ("A group holds up to 1024 people — room for 3 more"); null when
  /// it wasn't (or it just couldn't get through).
  static String? lastGroupRefusal;

  static String? _refusalOf(http.Response resp) {
    if (resp.statusCode != 400) return null;
    try {
      final d = jsonDecode(resp.body);
      final s = d is Map ? d['detail'] : null;
      return s is String && s.isNotEmpty && s.length < 160 ? s : null;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> createGroup(
    String title,
    List<int> memberIds, {
    String? avatarUrl,
  }) async {
    lastGroupRefusal = null;
    // (at most 200 letters — what a sealed name may be, plain alike)
    title = title.trim();
    if (title.runes.length > 200) {
      title = String.fromCharCodes(title.runes.take(200));
    }
    try {
      final token = await _getToken();
      if (token == null) return null;
      // 🔒 When every member's Aluta can open a sealed group name, the
      // server only ever sees "Group": the real name is sealed for the
      // members as soon as the group exists (its key needs the group).
      final me = await SealIngress.myUid();
      var sealName = false;
      if (me != null) {
        try {
          final all = {me, ...memberIds}.toList();
          // A group of more than 32 gets its own named key once it exists:
          // try sealing its name then (it's named plainly if it can't be).
          sealName = all.length > SealIngress.groupMaxMembers ||
              await SealIngress.canSealForMembers(all);
        } catch (_) {
          sealName = false; // can't tell now: named as before
        }
      }
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/conversations/group'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'title': sealName ? 'Group' : title,
          'member_ids': memberIds,
          'avatar_url': ?avatarUrl,
        }),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = jsonDecode(resp.body);
        if (data is Map<String, dynamic>) {
          final cid = (data['id'] as num?)?.toInt();
          if (sealName && cid != null) {
            forgetGroupMembers(cid);
            if (!await updateGroup(cid, title: title)) {
              // Couldn't seal it after all (keys not reachable just now):
              // named as before rather than left as "Group" for everyone.
              _logger.w('createGroup: sealed name not set — named plainly');
              await _convAction('PATCH', '/conversations/$cid',
                  body: {'title': title});
            }
          }
          data['title'] = title;
          return data;
        }
      }
      _logger.w('createGroup failed: ${resp.statusCode} ${resp.body}');
      lastGroupRefusal = _refusalOf(resp);
      return null;
    } catch (e) {
      _logger.e('createGroup exception: $e');
      return null;
    }
  }

  // 🔒 A group's members as last fetched (a sealed group message is locked
  // for exactly them). Kept briefly: a member just added must not miss
  // what's sent next.
  static final Map<int, (DateTime, List<int>)> _groupMembersCache = {};

  /// A group's members changed (socket event): look them up afresh.
  static void forgetGroupMembers(Object? cid) {
    final id = cid is int ? cid : int.tryParse('$cid');
    if (id != null) _groupMembersCache.remove(id);
  }

  /// The members of group [cid] (me included), or null when unknown right
  /// now (or it isn't a group).
  Future<List<int>?> groupMembers(int cid) async {
    final c = _groupMembersCache[cid];
    if (c != null && DateTime.now().difference(c.$1).inSeconds < 10) {
      return c.$2;
    }
    final conv = await getConversation(cid);
    if (conv == null || conv['is_group'] != true) return null;
    final ids = <int>[
      for (final m in (conv['members'] as List? ?? const []))
        if (m is Map && (m['user_id'] as num?) != null)
          (m['user_id'] as num).toInt()
    ];
    if (ids.length < 2) return null;
    _groupMembersCache[cid] = (DateTime.now(), ids);
    return ids;
  }

  /// One conversation's details (members, title, my role, …).
  Future<Map<String, dynamic>?> getConversation(int cid,
      {bool raw = false}) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/conversations/$cid'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body);
        if (data is Map<String, dynamic>) {
          // 🔒 Its sealed name / photo opened (raw: as the server has them).
          if (!raw) await SealIngress.openGroupMeta(data);
          return data;
        }
      }
      return null;
    } catch (e) {
      _logger.e('getConversation exception: $e');
      return null;
    }
  }

  /// Whether a GROUP call is currently active in [cid] (a member is in the
  /// room). Used to show the "call in progress · Join" banner when a group is
  /// opened, so someone who missed/declined the ring can still reconnect.
  /// Returns {'active': bool, 'title': String, 'count': int} or null on error.
  Future<Map<String, dynamic>?> getGroupCallState(int cid) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/conversations/$cid/call'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body);
        if (data is Map<String, dynamic>) {
          await SealIngress.openGroupMeta(data); // 🔒 its sealed name
          return data;
        }
      }
      return null;
    } catch (e) {
      _logger.e('getGroupCallState exception: $e');
      return null;
    }
  }

  /// Decline a "listen together" invite: stops the server re-delivering it to us
  /// and notifies the host so they can end or keep waiting. Best-effort.
  Future<void> declineLiveSession(String sessionId, {String? reason}) async {
    try {
      final token = await _getToken();
      if (token == null) return;
      final q = reason == null ? '' : '?reason=${Uri.encodeQueryComponent(reason)}';
      await http.post(
        Uri.parse('${await _baseUrl}/live/sessions/$sessionId/decline$q'),
        headers: _authHeaders(token),
      );
    } catch (e) {
      _logger.w('declineLiveSession exception: $e');
    }
  }

  /// A page of a conversation's messages (same shape as DM messages).
  /// Search the user's messages (DMs + groups) by content. Returns recent
  /// matches first, each enriched with the thread it belongs to.
  /// Global search. [kind] (media · link · voice · song · file) may run
  /// with an empty [q] (browse that kind); [sender] 'me' | 'others';
  /// [conversationId] / [friendId] = only that chat; [chatKind] 'group' |
  /// 'dm' = only that kind of chat; [sinceDays], or a custom period
  /// [since] (inclusive) – [until] (exclusive).
  Future<List<Map<String, dynamic>>> searchMessages(String q,
      {int limit = 40,
      String? kind,
      String? sender,
      int? conversationId,
      int? friendId,
      String? chatKind,
      int? sinceDays,
      DateTime? since,
      DateTime? until}) async {
    final term = q.trim();
    if (term.length < 2 && kind == null) return [];
    try {
      final token = await _getToken();
      if (token == null) return [];
      final params = <String, String>{
        'q': term,
        'limit': '$limit',
        'kind': ?kind,
        'sender': ?sender,
        if (conversationId != null) 'conversation_id': '$conversationId',
        if (friendId != null) 'friend_id': '$friendId',
        if (sinceDays != null) 'since_days': '$sinceDays',
        'chat_kind': ?chatKind,
        if (since != null) 'since': since.toUtc().toIso8601String(),
        if (until != null) 'until': until.toUtc().toIso8601String(),
      };
      final uri = Uri.parse('${await _baseUrl}/messages/search')
          .replace(queryParameters: params);
      final resp = await http.get(uri, headers: _authHeaders(token));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final body = jsonDecode(resp.body);
        if (body is List) {
          final rows =
              body.map((e) => Map<String, dynamic>.from(e as Map)).toList();
          final asked = <String>{};
          for (final r in rows) {
            await SealIngress.openGroupMeta(r, asked: asked);
          }
          return rows;
        }
      }
    } catch (e) {
      _logger.e('searchMessages exception: $e');
    }
    return [];
  }

  Future<List<Map<String, dynamic>>> fetchConversationMessages(
    int cid, {
    int skip = 0,
    int limit = 60,
    // Throw instead of returning [] when the server refuses, so the chat can
    // say "couldn't refresh" instead of silently showing only this device's
    // copy (which looked like messages never arrived).
    bool throwOnError = false,
  }) async {
    try {
      final token = await _getToken();
      if (token == null) return [];
      final uri = Uri.parse('${await _baseUrl}/conversations/$cid/messages')
          .replace(queryParameters: {
        'skip': skip.toString(),
        'limit': limit.toString(),
      });
      final resp = await http.get(uri, headers: _authHeaders(token));
      if (resp.statusCode == 200) {
        final body = jsonDecode(resp.body);
        if (body is List) {
          return await SealIngress.openAll(
            body.whereType<Map<String, dynamic>>().toList());
        }
      }
      _logger.w('fetchConversationMessages($cid) HTTP ${resp.statusCode}: '
          '${resp.body.length > 300 ? resp.body.substring(0, 300) : resp.body}');
      if (throwOnError) throw Exception('HTTP ${resp.statusCode}');
      return [];
    } catch (e) {
      _logger.e('fetchConversationMessages exception: $e');
      if (throwOnError) rethrow;
      return [];
    }
  }

  /// Mark a conversation read (up to a message id, or all).
  Future<void> markConversationRead(int cid, {int? messageId}) async {
    try {
      final token = await _getToken();
      if (token == null) return;
      await http.patch(
        Uri.parse('${await _baseUrl}/conversations/$cid/read'),
        headers: _authHeaders(token),
        body: jsonEncode({'message_id': ?messageId}),
      );
    } catch (e) {
      _logger.e('markConversationRead exception: $e');
    }
  }

  /// Store-and-forward: tell the server this device has locally cached a
  /// chat's history up to [upTo], so it may purge messages both devices hold.
  /// Best-effort and silent.
  Future<void> ackChatCached(
      {int? friendId, int? conversationId, required int upTo}) async {
    if (upTo <= 0) return;
    try {
      final token = await _getToken();
      if (token == null) return;
      final String? path = conversationId != null
          ? '/conversations/$conversationId/cached?up_to=$upTo'
          : (friendId != null ? '/messages/$friendId/cached?up_to=$upTo' : null);
      if (path == null) return;
      await http.post(
        Uri.parse('${await _baseUrl}$path'),
        headers: _authHeaders(token),
      );
    } catch (_) {}
  }

  /// Who has read a given group message (for a 'seen by' sheet).
  Future<List<Map<String, dynamic>>> conversationSeenBy(
      int cid, int messageId) async {
    try {
      final token = await _getToken();
      if (token == null) return [];
      final resp = await http.get(
        Uri.parse(
            '${await _baseUrl}/conversations/$cid/messages/$messageId/seen'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode == 200) {
        final body = jsonDecode(resp.body);
        if (body is List) return body.whereType<Map<String, dynamic>>().toList();
      }
      return [];
    } catch (e) {
      _logger.e('conversationSeenBy exception: $e');
      return [];
    }
  }

  /// Shazam-style recognition: upload a short mic clip; the backend asks AudD to
  /// identify it and returns {matched, title, artist, album, artwork, links…}.
  /// Returns {matched:false, error:'not_configured'} if the server has no key,
  /// or null on a transport failure.
  Future<Map<String, dynamic>?> recognizeSong({
    required List<int> bytes,
    String filename = 'clip.m4a',
    String mime = 'audio/mp4',
  }) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final uri = Uri.parse('${await _baseUrl}/recognize');
      final req = http.MultipartRequest('POST', uri)
        ..headers['Authorization'] = 'Bearer $token'
        ..files.add(http.MultipartFile.fromBytes(
          'file',
          bytes,
          filename: filename,
          contentType: MediaType.parse(mime),
        ));
      final streamed = await req.send();
      final resp = await http.responseFrom(streamed);
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = jsonDecode(resp.body);
        if (data is Map<String, dynamic>) return data;
        return {'matched': false};
      }
      if (resp.statusCode == 503) {
        return {'matched': false, 'error': 'not_configured'};
      }
      if (resp.statusCode == 429) {
        // Today's recognitions for my plan are used up.
        var detail = 'You’ve used today’s song recognitions';
        try {
          final d = jsonDecode(resp.body);
          if (d is Map && d['detail'] is String) detail = d['detail'] as String;
        } catch (_) {}
        return {'matched': false, 'error': 'limit', 'detail': detail};
      }
      return null;
    } catch (e) {
      _logger.e('recognizeSong exception: $e');
      http.noteNetError(e);
      return null;
    }
  }

  /// WhatsApp-style message info: three buckets (read / delivered / sent) of the
  /// group's other members for one sent message. Returns null on failure.
  Future<Map<String, dynamic>?> messageInfo(int cid, int messageId) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.get(
        Uri.parse(
            '${await _baseUrl}/conversations/$cid/messages/$messageId/info'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode == 200) {
        final body = jsonDecode(resp.body);
        if (body is Map<String, dynamic>) return body;
      }
      return null;
    } catch (e) {
      _logger.e('messageInfo exception: $e');
      return null;
    }
  }

  Future<bool> addGroupMembers(int cid, List<int> userIds) async {
    lastGroupRefusal = null;
    return _convAction('POST', '/conversations/$cid/members', refusal: true,
        body: {'user_ids': userIds});
  }

  Future<bool> removeGroupMember(int cid, int userId) async {
    return _convAction('DELETE', '/conversations/$cid/members/$userId');
  }

  Future<bool> leaveConversation(int cid) async {
    return _convAction('POST', '/conversations/$cid/leave');
  }

  Future<bool> renameGroup(int cid, String title) =>
      updateGroup(cid, title: title);

  /// Update group settings (name, avatar, admins-only posting). Admin only
  /// (server-enforced).
  Future<bool> updateGroup(int cid,
      {String? title,
      String? avatarUrl,
      String? avatarAsset,
      bool? adminsOnly,
      bool? shareHistory,
      bool keyRetry = false}) async {
    final asked = (title: title, avatarUrl: avatarUrl);
    // 🔒 A new name / photo address sealed with the members' key when every
    // member's Aluta can open it. A sealed photo's address carries its key:
    // it never goes plain (the change fails instead).
    if (title != null || avatarUrl != null) {
      try {
        // (a name of at most 200 letters — what the server takes sealed)
        final t0 = title?.trim();
        title = t0 == null
            ? null
            : await _groupMeta(
                cid,
                t0.runes.length <= 200
                    ? t0
                    : String.fromCharCodes(t0.runes.take(200)));
        final a = avatarUrl == null ? null : await _groupMeta(cid, avatarUrl);
        if (a != null && SealMedia.isSealed(a)) return false;
        avatarUrl = a;
      } catch (e) {
        _logger.w('updateGroup: can\'t seal right now: $e');
        return false;
      }
    }
    _lastConvStatus = 0;
    final ok = await _convAction('PATCH', '/conversations/$cid', body: {
      'title': ?title,
      'avatar_url': ?avatarUrl,
      'avatar_asset': ?avatarAsset,
      'admins_only': ?adminsOnly,
      'share_history': ?shareHistory,
    });
    // 🔒 Sealed for members who changed since this phone last looked (or
    // a big group's key moved on): look again and seal once more.
    if (!ok && _lastConvStatus == 409 && !keyRetry) {
      forgetGroupMembers(cid);
      SealSpace.instance.forgetScope(SealScope.group(cid));
      return updateGroup(cid,
          title: asked.title,
          avatarUrl: asked.avatarUrl,
          avatarAsset: avatarAsset,
          adminsOnly: adminsOnly,
          shareHistory: shareHistory,
          keyRetry: true);
    }
    return ok;
  }

  /// [value] (a group's name / photo address) sealed for group [cid]'s
  /// members — or as it is while one of their Aluta can't open it.
  Future<String> _groupMeta(int cid, String value) async {
    if (value.isEmpty || SealScope.isSealed(value)) return value;
    final me = await SealIngress.myUid();
    final members = await groupMembers(cid);
    if (me == null || members == null) {
      throw SealError('group members unknown right now');
    }
    final stay = await SealIngress.groupSealedBefore(me, cid);
    if (!await SealIngress.canSealGroupMedia(cid, members, cap: 'm2')) {
      return value;
    }
    try {
      return await SealSpace.instance
          .sealGroup(cid, members, value, stay: stay);
    } on SealSpaceNotReady {
      return value;
    }
  }

  /// 🔒 A new group photo: locked on this phone when the members' Aluta can
  /// open a sealed photo, its address (with the key) sealed for them.
  Future<bool> setGroupPhoto(int cid, Uint8List bytes, String name) async {
    try {
      final me = await SealIngress.myUid();
      final members = await groupMembers(cid);
      if (me == null || members == null) return false;
      final seal =
          await SealIngress.canSealGroupMedia(cid, members, cap: 'm2');
      Uint8List? key;
      List<int> up = bytes;
      if (seal) {
        final (locked, k) = await SealMedia.sealInBackground(bytes);
        up = locked;
        key = k;
      }
      final u = await uploadMedia(
          bytes: up,
          filename: key != null ? 'sealed' : name,
          mime: key != null ? SealMedia.uploadMime : 'image/jpeg',
          sealedKind: key != null ? 'image' : null);
      final url = u?['url'] as String?;
      if (url == null || url.isEmpty) return false;
      final shown = key == null ? url : SealMedia.withKey(url, key);
      if (key != null) {
        unawaited(MediaStore.instance.putBytes(
            '${await _baseUrl}$shown', Uint8List.fromList(bytes)));
      }
      return await updateGroup(cid, avatarUrl: shown, avatarAsset: url);
    } catch (e) {
      _logger.w('setGroupPhoto failed: $e');
      return false;
    }
  }

  /// 🔒 After members join, a group's sealed name and photo are sealed again
  /// for exactly the new members (an admin's phone does it), so newcomers
  /// can read them.
  Future<void> resealGroupMeta(int cid) async {
    try {
      forgetGroupMembers(cid);
      final rawConv = await getConversation(cid, raw: true);
      if (rawConv == null) return;
      final t = rawConv['title'];
      final a = rawConv['avatar_url'];
      if (!SealScope.isSealed(t) && !SealScope.isSealed(a)) return;
      final opened = Map<String, dynamic>.from(rawConv);
      // Only what this phone could open is sealed again (never "Group" over
      // the real name).
      final failed = await SealIngress.openGroupMeta(opened);
      final title = SealScope.isSealed(t) && !failed.contains('title')
          ? opened['title'] as String?
          : null;
      final photo = SealScope.isSealed(a) && !failed.contains('avatar_url')
          ? opened['avatar_url'] as String?
          : null;
      if (title == null && photo == null) return;
      await updateGroup(cid, title: title, avatarUrl: photo);
    } catch (e) {
      _logger.w('resealGroupMeta failed: $e');
    }
  }

  /// Make a group member an admin ('admin') or step them down ('member').
  Future<bool> setGroupMemberRole(int cid, int userId, String role) =>
      _convAction('PATCH', '/conversations/$cid/members/$userId/role',
          body: {'role': role});

  /// Vote on a group poll ([] retracts). Returns the poll JSON, or null.
  Future<String?> votePoll(int cid, int messageId, List<int> options) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse(
            '${await _baseUrl}/conversations/$cid/messages/$messageId/vote'),
        headers: _authHeaders(token),
        body: jsonEncode({'options': options}),
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      final d = jsonDecode(resp.body);
      return d is Map ? d['poll']?.toString() : null;
    } catch (e) {
      _logger.e('votePoll exception: $e');
      return null;
    }
  }

  /// The jam's starter starts its countdown [minutes] from now.
  Future<String?> startPollCountdown(
      int cid, int messageId, int minutes) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/conversations/$cid/messages/'
            '$messageId/countdown'),
        headers: _authHeaders(token),
        body: jsonEncode({'minutes': minutes}),
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      final d = jsonDecode(resp.body);
      return d is Map ? d['poll']?.toString() : null;
    } catch (e) {
      _logger.e('startPollCountdown exception: $e');
      return null;
    }
  }

  // The last [_convAction]'s status (0: it didn't get through).
  static int _lastConvStatus = 0;

  /// [refusal]: keep a 400's reason in [lastGroupRefusal].
  Future<bool> _convAction(String method, String path,
      {Map<String, dynamic>? body, bool refusal = false}) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final uri = Uri.parse('${await _baseUrl}$path');
      final headers = _authHeaders(token);
      final encoded = body == null ? null : jsonEncode(body);
      late final http.Response resp;
      switch (method) {
        case 'POST':
          resp = await http.post(uri, headers: headers, body: encoded);
          break;
        case 'PATCH':
          resp = await http.patch(uri, headers: headers, body: encoded);
          break;
        case 'DELETE':
          resp = await http.delete(uri, headers: headers, body: encoded);
          break;
        default:
          resp = await http.get(uri, headers: headers);
      }
      if (refusal) lastGroupRefusal = _refusalOf(resp);
      _lastConvStatus = resp.statusCode;
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.e('_convAction $method $path exception: $e');
      return false;
    }
  }

  /// Upload a chat attachment (image / file / voice note). Returns the server's
  /// response: `{url: /attachments/<id>, name, mime, size}`, or null on failure.
  ///
  /// Pass `ephemeral: true` for a shared song: the server marks the bytes for
  /// early purge (removed once the recipient caches the file locally and acks
  /// via [ackAttachmentCached], or after a 7-day TTL), keeping only a reference.
  /// 🔒 Upload [bytes] and send them to [receiverId] as a photo / video /
  /// voice note / file — locked on this phone first when their Aluta can
  /// open it (the same rule as the chat composer). For the shortcuts that
  /// send media outside the chat screen (a voice reply from the banner, a
  /// status duo). Throws when it should be locked but can't be right now.
  Future<Map<String, dynamic>?> sendMediaTo(
    int receiverId,
    List<int> bytes, {
    required String type,
    required String filename,
    required String mime,
    String content = '',
    int? durationMs,
    String? meta,
    int? conversationId,
  }) async {
    final sealedUp = await sealForChat(
        receiverId: receiverId,
        conversationId: conversationId,
        type: type,
        bytes: bytes);
    final key = sealedUp.key;
    final u = await uploadMedia(
      bytes: sealedUp.bytes,
      filePath: sealedUp.path,
      filename: key != null ? 'sealed' : filename,
      mime: key != null ? SealMedia.uploadMime : mime,
      sealedKind: key != null ? type : null,
      // A song is purged from the server once the receiver has it.
      ephemeral: type == 'song',
    );
    final url = u?['url'] as String?;
    if (url == null || url.isEmpty) return null;
    // A song I send plays from my own bubble even after the server lets it
    // go: my cache gets the bytes I already hold.
    if (type == 'song') {
      final aid = SongCache.assetId(url);
      if (aid != null) {
        unawaited(SongCache.putBytes(aid, bytes,
            filename: filename, mime: mime, sealedKey: key));
      }
    }
    final sent = await sendMessage(
      receiverId,
      content,
      messageType: type,
      mediaUrl: url,
      mediaName: key != null ? filename : (u?['name'] ?? filename) as String?,
      mediaMime: key != null ? mime : (u?['mime'] ?? mime) as String?,
      mediaSize: key != null
          ? bytes.length
          : (u?['size'] as num?)?.toInt() ?? bytes.length,
      mediaDuration: durationMs,
      conversationId: conversationId,
      meta: meta,
      mediaKey: key,
    );
    // My own copy opens at once from what I already hold.
    final mu = sent?['media_url'];
    if (key != null && mu is String) {
      final full = mu.startsWith('http') ? mu : '${await _baseUrl}$mu';
      unawaited(
          MediaStore.instance.putBytes(full, Uint8List.fromList(bytes)));
    }
    return sent;
  }

  Future<Map<String, dynamic>?> uploadMedia({
    required List<int> bytes,
    required String filename,
    required String mime,
    bool ephemeral = false,
    void Function(int sent, int total)? onProgress,
    // 🔒 Locked bytes (SealMedia): the real kind, for the server's size cap.
    String? sealedKind,
    // A big locked file waiting on disk ([sealForChat]): streamed up from
    // there (then removed) instead of [bytes].
    String? filePath,
  }) async {
    try {
      final token = await _getToken();
      if (token == null) throw Exception('No access token');

      var uri = Uri.parse('${await _baseUrl}/upload/media');
      if (ephemeral || sealedKind != null) {
        uri = uri.replace(queryParameters: {
          if (ephemeral) 'ephemeral': 'true',
          'kind': ?sealedKind,
        });
      }
      final req = http.MultipartRequest('POST', uri)
        ..headers['Authorization'] = 'Bearer $token'
        ..files.add(filePath != null
            ? await http.MultipartFile.fromPath('file', filePath,
                filename: filename,
                contentType: MediaType.parse(
                    mime.isNotEmpty ? mime : 'application/octet-stream'))
            : http.MultipartFile.fromBytes(
                'file',
                bytes,
                filename: filename,
                contentType: MediaType.parse(
                    mime.isNotEmpty ? mime : 'application/octet-stream'),
              ));

      http.StreamedResponse streamed;
      if (onProgress == null) {
        streamed = await req.send();
      } else {
        // Wrap the finalized multipart body so we can report how many bytes
        // have been pushed up — drives the in-bubble upload percentage.
        // IMPORTANT: finalize() FIRST — that's what stamps the
        // `content-type: multipart/form-data; boundary=…` header on the
        // request. Copy headers only AFTER, or the server gets a body it
        // can't parse (upload reaches 100% then fails).
        final body = req.finalize();
        final total = req.contentLength;
        var sent = 0;
        final sreq = http.StreamedRequest(req.method, req.url)
          ..headers.addAll(req.headers)
          ..contentLength = total;
        body.listen(
          (chunk) {
            sent += chunk.length;
            onProgress(sent, total);
            sreq.sink.add(chunk);
          },
          onError: sreq.sink.addError,
          onDone: sreq.sink.close,
          cancelOnError: true,
        );
        streamed = await http.Client().send(sreq);
      }
      final resp = await http.responseFrom(streamed);
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = jsonDecode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
      _logger.w('Upload media failed: ${resp.statusCode} ${resp.body}');
      return null;
    } catch (e) {
      _logger.e('Upload media exception: $e');
      http.noteNetError(e);
      return null;
    } finally {
      if (filePath != null) unawaited(_dropTemp(filePath));
    }
  }

  /// A sealed song to my bonded partner: its title for Our Playlist.
  Future<void> _soundtrackShare(Object? messageId, String title) async {
    try {
      final id = int.tryParse('${messageId ?? ''}');
      final token = await _getToken();
      if (id == null || token == null) return;
      await http.post(
          Uri.parse('${await _baseUrl}/messages/$id/soundtrack'),
          headers: _authHeaders(token),
          body: jsonEncode({'title': title}));
    } catch (_) {}
  }

  static Future<void> _dropTemp(String path) async {
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  /// 🔒 Lock a chat file on this phone before it leaves, when every device
  /// that will get it (theirs, the members', my other ones) can open it —
  /// the one rule for every place that sends a photo, video, voice note,
  /// file or song. Not sealable (an older Aluta somewhere, a kind that
  /// isn't locked): `key` is null and the bytes go as before. Throws
  /// ([SealError] / [SealPeerAway]) when it should be locked but can't be
  /// right now — the send then fails rather than go unlocked.
  ///
  /// A file over [SealMedia.maxBytes] on a phone / computer is locked piece
  /// by piece into a temporary file (`path`, for [uploadMedia]'s
  /// `filePath`), so it never sits in memory twice.
  Future<({List<int> bytes, String? path, Uint8List? key})> sealForChat({
    required int receiverId,
    int? conversationId,
    required String type,
    required List<int> bytes,
  }) async {
    final cap = SealMedia.capFor(type, bytes.length);
    final can = SealMedia.kinds.contains(type) &&
        (conversationId == null
            ? await SealIngress.canSealMedia(receiverId, cap: cap)
            // (a group: its members' Aluta must open sealed group messages
            // — "m2"; 1.0.19 opened sealed 1:1 photos but not a group's)
            : await SealIngress.canSealGroupMedia(
                conversationId, await groupMembers(conversationId),
                cap: 'm2'));
    if (!can) return (bytes: bytes, path: null, key: null);
    if (!kIsWeb && bytes.length > SealMedia.maxBytes) {
      final dir = await getTemporaryDirectory();
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final plain = '${dir.path}/aluta_seal_$stamp.plain';
      final locked = '${dir.path}/aluta_seal_$stamp.locked';
      try {
        await File(plain).writeAsBytes(bytes, flush: true);
        final key = await SealMedia.sealFile(plain, locked);
        return (bytes: const <int>[], path: locked, key: key);
      } catch (e) {
        await _dropTemp(locked);
        rethrow;
      } finally {
        await _dropTemp(plain);
      }
    }
    final (locked, key) = await SealMedia.sealInBackground(bytes);
    return (bytes: locked, path: null, key: key);
  }

  /// Upload a custom photo background for the caller's Our Space view. Returns
  /// the updated space map (with the new background_url) or null on failure.
  Future<Map<String, dynamic>?> uploadSpaceBackground(
      int spaceId, Uint8List bytes,
      {String filename = 'background.jpg', String mime = 'image/jpeg'}) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      // 🔒 Locked on this phone when the Space's members' Aluta can open
      // it; its key goes sealed beside it.
      List<int> up = bytes;
      String? sealedKey;
      Uint8List? key;
      if (await spaceCanSealMedia(spaceId)) {
        final (locked, k) = await SealMedia.sealInBackground(bytes);
        final s = await _sealSpaceText(spaceId,
            '${SealMedia.fragment}${base64Url.encode(k).replaceAll('=', '')}');
        if (s == null || !SealScope.isSealed(s)) return null;
        up = locked;
        key = k;
        sealedKey = s;
      }
      final req = http.MultipartRequest(
          'POST', Uri.parse('${await _baseUrl}/spaces/$spaceId/background'))
        ..headers['Authorization'] = 'Bearer $token'
        ..fields.addAll({'key': ?sealedKey})
        ..files.add(http.MultipartFile.fromBytes(
          'file',
          up,
          filename: key != null ? 'sealed' : filename,
          contentType: MediaType.parse(key != null
              ? SealMedia.uploadMime
              : (mime.isNotEmpty ? mime : 'image/jpeg')),
        ));
      final streamed = await req.send();
      final resp = await http.responseFrom(streamed);
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await SealSpace.instance.decode(resp.body);
        if (data is Map<String, dynamic>) {
          // My own copy opens at once.
          final bg = data['background_url'];
          if (key != null && bg is String && SealMedia.isSealed(bg)) {
            unawaited(
                MediaStore.instance.putBytes('${await _baseUrl}$bg', bytes));
          }
          return data;
        }
      }
      _logger.w('Space background upload failed: ${resp.statusCode}');
    } catch (e) {
      _logger.e('uploadSpaceBackground exception: $e');
      http.noteNetError(e);
    }
    return null;
  }

  /// Remove the caller's custom background (back to the default motif theme).
  Future<Map<String, dynamic>?> clearSpaceBackground(int spaceId) async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final res = await http.delete(
        Uri.parse('${await _baseUrl}/spaces/$spaceId/background'),
        headers: _authHeaders(token),
      );
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final data = await SealSpace.instance.decode(res.body);
        if (data is Map<String, dynamic>) return data;
      }
    } catch (e) {
      _logger.e('clearSpaceBackground exception: $e');
    }
    return null;
  }

  /// Tell the server that an ephemeral shared song (`/attachments/<id>`) is now
  /// cached on this device. The server purges its copy of the bytes and keeps
  /// only the reference row. Idempotent + best-effort — returns true on success.
  Future<bool> ackAttachmentCached(String assetId) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/attachments/$assetId/cached'),
        headers: _authHeaders(token),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.e('ackAttachmentCached exception: $e');
      return false;
    }
  }

  // MARK AS DELIVERED
  Future<void> markMessageAsDelivered(int messageId) async {
    final token = await getToken();
    if (token == null || token.isEmpty) return;

    try {
      await http.put(
        Uri.parse('${await _baseUrl}/messages/$messageId/delivered'),
        headers: _authHeaders(token),
      );
    } catch (e) {
      _logger.e('markMessageAsDelivered exception: $e');
    }
  }

  // ── Secret hearts (server: my_aluta_api/hearts.py) ─────────────────────────

  /// Tell the sender I opened their heart (first open only; idempotent).
  Future<Map<String, dynamic>?> heartOpened(int messageId) =>
      _heartPost(messageId, 'opened');

  /// Ask for a timed heart whose moment has passed. Null while still sealed
  /// (HTTP 423) or on error; otherwise the message with its note.
  Future<Map<String, dynamic>?> heartUnseal(int messageId) =>
      _heartPost(messageId, 'unseal');

  Future<Map<String, dynamic>?> _heartPost(int id, String action) async {
    final token = await _getToken();
    if (token == null) return null;
    try {
      final r = await http.post(
        Uri.parse('${await _baseUrl}/messages/$id/heart/$action'),
        headers: _authHeaders(token),
      );
      if (r.statusCode >= 200 && r.statusCode < 300) {
        final d = jsonDecode(r.body);
        if (d is Map<String, dynamic>) {
          // 🔒 A sealed heart's note; an answered unseal means its moment
          // has come (by the server's clock, not this phone's).
          if (action == 'unseal') d['__due'] = true;
          await SealIngress.open(d);
          return d;
        }
      }
    } catch (e) {
      _logger.e('heart $action exception: $e');
    }
    return null;
  }

  /// Every secret heart between me and [peerId], newest first (love letters).
  Future<List<Map<String, dynamic>>> loveLetters(int peerId) async {
    final token = await _getToken();
    if (token == null) return [];
    try {
      final r = await http.get(
        Uri.parse('${await _baseUrl}/messages/hearts/$peerId'),
        headers: _authHeaders(token),
      );
      if (r.statusCode >= 200 && r.statusCode < 300) {
        final d = jsonDecode(r.body);
        if (d is List) {
          // 🔒 Sealed hearts' notes open on this phone.
          return await SealIngress.openAll(d
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList());
        }
      }
    } catch (e) {
      _logger.e('loveLetters exception: $e');
    }
    return [];
  }

  // MARK AS READ
  Future<void> markMessagesAsReadPatch(int senderId) async {
    final token = await _getToken();
    if (token == null) return;

    try {
      await http.patch(
        Uri.parse('${await _baseUrl}/messages/$senderId/read'),
        headers: _authHeaders(token),
      );
    } catch (e) {
      _logger.e('Mark messages as read exception: $e');
    }
  }

  // FRIEND STATUS
  Future<Map<String, dynamic>> fetchFriendStatus(int friendId) async {
    // No person behind id 0 (a group chat, a not-yet-loaded id): nothing to
    // ask — it only ever came back 404.
    if (friendId <= 0) return {};
    try {
      final token = await _getToken();
      if (token == null) return {};

      final response = await http.get(
        Uri.parse('${await _baseUrl}/users/$friendId/status'),
        headers: _authHeaders(token),
      );

      if (response.statusCode >= 200 && response.statusCode < 300) {
        final data = jsonDecode(response.body);
        final bool isOnline = data['is_online'] ?? false;
        // Return the RAW server timestamp untouched. The UI formats it with
        // parseServerTime()/formatLastSeen(), which correctly treats a naive
        // string as UTC and converts to the device's local zone. Formatting
        // here with DateTime.parse().toLocal() was the 3-hour-off bug: a
        // tz-less string parses as *local*, so toLocal() did nothing and the
        // raw UTC value was shown as if local (−3h in EAT). It also caused a
        // double-format when formatLastSeen re-parsed the pretty string.
        final String? lastSeen = data['last_seen'];

        return {
          'is_online': isOnline,
          'last_seen': lastSeen,
          'phone': data['phone'],
          // Their last song, when offline and they let me see it.
          'last_track': data['last_track'],
          // Their clock (UTC offset, minutes), when they let me see it.
          'tz_offset': data['tz_offset'],
        };
      }
      return {};
    } catch (e) {
      _logger.e('Fetch friend status exception: $e');
      return {};
    }
  }

  Future<bool> isUserOnline(int friendId) async {
    final status = await fetchFriendStatus(friendId);
    return status['is_online'] ?? false;
  }

  // UNREAD COUNT
  Future<int> getUnreadMessagesCount(int friendId) async {
    try {
      final token = await _getToken();
      if (token == null) return 0;

      final response = await http.get(
        Uri.parse('${await _baseUrl}/messages/$friendId/unread_count'),
        headers: _authHeaders(token),
      );

      if (response.statusCode == 200) {
        return int.tryParse(response.body) ?? 0;
      }
      return 0;
    } catch (_) {
      return 0;
    }
  }

  // DELETE
  Future<void> deleteChatWith(int friendId) async {
    final token = await getToken();
    final response = await http.delete(
      Uri.parse('${await _baseUrl}/messages/$friendId'),
      headers: _authHeaders(token ?? ''),
    );
    if (response.statusCode != 200) {
      throw Exception('Failed to delete chat');
    }
    await SealIngress.forgetChat(friendId); // 🔒 its unlocked texts too
  }

  Future<void> deleteMessagesWithFriend(
    int userId,
    int friendId, {
    required bool deleteForAll,
  }) async {
    final token = await getToken();
    final response = await http.delete(
      Uri.parse('${await _baseUrl}/messages/$friendId?delete_for_all=$deleteForAll'),
      headers: _authHeaders(token ?? ''),
    );
    if (response.statusCode != 200) {
      throw Exception('Failed to delete messages');
    }
    await SealIngress.forgetChat(friendId); // 🔒 its unlocked texts too
  }

  Future<void> deleteSingleMessage(
    int messageId, {
    required bool deleteForAll,
  }) async {
    final token = await getToken();
    final response = await http.delete(
      Uri.parse(
        '${await _baseUrl}/messages/$messageId/delete?delete_for_all=$deleteForAll',
      ),
      headers: _authHeaders(token ?? ''),
    );
    if (response.statusCode != 200) {
      throw Exception('Failed to delete message');
    }
    await SealIngress.forget([messageId]); // 🔒 its unlocked text too
  }

  // REACT TO MESSAGE — put my reaction ([remove] false) or take mine off
  // ([remove] true), whatever the server holds: never a toggle that a
  // stale view could misread. Returns the new reactions JSON string
  // ({"<uid>":"<emoji>"}) or null.
  Future<String?> reactToMessage(int messageId, String emoji,
      {bool remove = false}) async {
    final token = await getToken();
    final response = await http.post(
      Uri.parse(
        '${await _baseUrl}/messages/$messageId/react'
        '?emoji=${Uri.encodeQueryComponent(emoji)}'
        '&mode=${remove ? 'remove' : 'set'}',
      ),
      headers: _authHeaders(token ?? ''),
    );
    if (response.statusCode == 409 && response.body.contains('key_moved_on')) {
      throw KeyMovedOn();
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('Failed to react');
    }
    try {
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      return data['reactions'] as String?;
    } catch (_) {
      return null;
    }
  }

  // EDIT MESSAGE — sender-only, text messages. Returns the updated message map.
  /// Edit my message. [sealedFor]: the friend's id when the message is
  /// end-to-end encrypted — the new text is sealed again.
  Future<Map<String, dynamic>?> editMessage(int messageId, String content,
      {int? sealedFor, int? sealedGroup, bool keyRetry = false}) async {
    final token = await getToken();
    Map<String, dynamic> body = {'content': content};
    if (sealedGroup != null) {
      // 🔒 A sealed group message is edited sealed (for today's members).
      final members = await groupMembers(sealedGroup);
      if (members == null) throw Exception('Failed to edit message');
      body = {
        'content': await SealSpace.instance
            .sealGroup(sealedGroup, members, content, stay: true),
      };
    }
    if (sealedFor != null) {
      final sealed = await SealIngress.sealFor(sealedFor, content);
      if (sealed == null) throw Exception('Failed to edit message');
      body = {'envelopes': sealed['envelopes']};
    }
    final response = await http.patch(
      Uri.parse('${await _baseUrl}/messages/$messageId/edit'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer ${token ?? ''}',
      },
      body: jsonEncode(body),
    );
    // 🔒 The group's members changed since this phone looked: once more.
    if (response.statusCode == 409 &&
        sealedGroup != null &&
        !keyRetry &&
        response.body.contains('key_moved_on')) {
      forgetGroupMembers(sealedGroup);
      SealSpace.instance.forgetScope(SealScope.group(sealedGroup));
      return editMessage(messageId, content,
          sealedGroup: sealedGroup, keyRetry: true);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('Failed to edit message');
    }
    try {
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (sealedGroup != null) {
        data['content'] = content;
        data['e2ee_group'] = 1;
      }
      if (sealedFor != null) {
        data['content'] = content;
        await SealIngress.sent(sealedFor, data, content);
      }
      return data;
    } catch (_) {
      return null;
    }
  }

  // MUTE / BLOCK
  Future<bool> toggleMute(int friendId) async {
    final token = await getToken();
    final response = await http.post(
      Uri.parse('${await _baseUrl}/users/$friendId/mute'),
      headers: _authHeaders(token ?? ''),
    );
    if (response.statusCode == 200) {
      return (jsonDecode(response.body) as Map)['muted'] as bool;
    }
    throw Exception('Failed to toggle mute');
  }

  Future<bool> toggleBlock(int userId) async {
    final token = await getToken();
    final response = await http.post(
      Uri.parse('${await _baseUrl}/block/$userId'),
      headers: _authHeaders(token ?? ''),
    );
    if (response.statusCode == 200) {
      return jsonDecode(response.body) as bool;
    }
    throw Exception('Failed to toggle block');
  }

  /// The people I've blocked (id, username, phone, avatar_url). [] on error.
  Future<List<Map<String, dynamic>>> getBlockedUsers(int myId) async {
    try {
      final token = await getToken();
      if (token == null) return [];
      final res = await http.get(
        Uri.parse('${await _baseUrl}/users/$myId/friends/blocked'),
        headers: _authHeaders(token),
      );
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        if (data is List) {
          return data.whereType<Map>().map((m) => m.cast<String, dynamic>())
              .toList();
        }
      }
    } catch (_) {}
    return [];
  }

  Future<bool> isUserMuted(int userId) async {
    final token = await getToken();
    final response = await http.get(
      Uri.parse('${await _baseUrl}/users/$userId/muted'),
      headers: _authHeaders(token ?? ''),
    );
    if (response.statusCode == 200) {
      return (jsonDecode(response.body) as Map)['muted'] ?? false;
    }
    throw Exception('Failed to check mute status');
  }

  Future<bool> isUserBlocked(int userId) async {
    final token = await getToken();
    final response = await http.get(
      Uri.parse('${await _baseUrl}/block/$userId'),
      headers: _authHeaders(token ?? ''),
    );
    if (response.statusCode == 200) return jsonDecode(response.body) as bool;
    throw Exception('Failed to check block status');
  }

  Future<List<Map<String, dynamic>>> getFriendsList(String token) async {
    final response = await http.get(
      Uri.parse('${await _baseUrl}/users/friends'),
      headers: _authHeaders(token),
    );
    if (response.statusCode == 200) {
      return List<Map<String, dynamic>>.from(jsonDecode(response.body));
    }
    return [];
  }

  // ── Stories (ephemeral 24h) ────────────────────────────────────────────────

  /// My + friends' active stories, grouped by author. Returns the raw group
  /// maps ([] on failure); the UI parses them into StoryGroup models.
  Future<List<Map<String, dynamic>>> fetchStoriesFeed() =>
      _shareList('stories', _fetchStoriesFeedNow);

  Future<List<Map<String, dynamic>>> _fetchStoriesFeedNow() async {
    try {
      final token = await _getToken();
      if (token == null) return [];
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/stories/feed'),
        headers: _authHeaders(token),
      ).timeout(const Duration(seconds: 15));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = jsonDecode(resp.body);
        if (data is Map && data['groups'] is List) {
          final groups = (data['groups'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          // 🔒 Sealed statuses opened with each author's Stories key (their
          // photo / video / song keys go back on the addresses).
          if (resp.body.contains(SealScope.prefix)) {
            for (final g in groups) {
              for (final s in (g['stories'] as List? ?? const [])) {
                if (s is Map<String, dynamic> &&
                    s.values.any(SealScope.isSealed)) {
                  s['sealed'] = true;
                }
              }
            }
            await SealSpace.instance.openJson(groups);
            for (final g in groups) {
              for (final s in (g['stories'] as List? ?? const [])) {
                if (s is Map<String, dynamic>) _storyLockNotes(s);
              }
            }
          }
          return groups;
        }
      }
      return [];
    } catch (e) {
      _logger.w('fetchStoriesFeed failed: $e');
      return [];
    }
  }

  // ── Legal consent (Privacy Policy + Terms) ────────────────────────────────

  /// The signed-in user's consent status: whether they must (re-)accept the
  /// current Privacy Policy + Terms, the current version, the doc URLs and a
  /// short "what changed" summary. Returns null on any failure so the caller
  /// fails OPEN — a network hiccup must never lock the user out of the app.
  Future<Map<String, dynamic>?> fetchPolicyStatus() async {
    try {
      final token = await _getToken();
      if (token == null) return null;
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/policy'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = jsonDecode(resp.body);
        if (data is Map) return Map<String, dynamic>.from(data);
      }
      return null;
    } catch (e) {
      _logger.w('fetchPolicyStatus failed: $e');
      return null;
    }
  }

  /// Record that the user has read and agreed to the current documents. The
  /// server stamps its own current version regardless of [version]. Returns
  /// true on success.
  Future<bool> acceptPolicy(int version) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/policy/accept'),
        headers: _authHeaders(token),
        body: jsonEncode({'version': version}),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.w('acceptPolicy failed: $e');
      return false;
    }
  }

  /// Upload a story's photo/video bytes and return its asset id (or null).
  /// Reuses the ephemeral media store; the story then references this id.
  ///
  /// 🔒 Locked on this phone when everyone who may see my status can open a
  /// sealed one ([_storiesSealable]); its key waits here for [createStory].
  ///
  /// [duo]: for a duo status (shown to my partner's audience too) — goes as
  /// before.
  Future<String?> uploadStoryMedia({
    required List<int> bytes,
    required String filename,
    required String mime,
    bool duo = false,
    int? coAuthorId,
  }) async {
    Uint8List? key;
    List<int> up = bytes;
    bool seal;
    try {
      // A duo too, when I hold my person's Stories key (its key is sealed
      // for both audiences in createStory); without it, plain as before —
      // their older Aluta's viewers couldn't open it.
      seal = await _storiesSealable() &&
          (!duo ||
              (coAuthorId != null &&
                  await SealSpace.instance
                      .holdsNamedAsReader(SealScope.story(coAuthorId))));
    } on SealTooMany {
      _tooManyForStatus();
      return null;
    } catch (e) {
      // Can't tell right now whether it should go sealed: not uploaded
      // (try again), never plain instead.
      _logger.w('uploadStoryMedia: can\'t tell if sealed: $e');
      return null;
    }
    if (seal) {
      final (locked, k) = await SealMedia.sealInBackground(bytes);
      up = locked;
      key = k;
    }
    final kind = mime.startsWith('video/')
        ? 'video'
        : mime.startsWith('audio/')
            ? 'audio'
            : 'image';
    final res = await uploadMedia(
        bytes: up,
        filename: key != null ? 'sealed' : filename,
        mime: key != null ? SealMedia.uploadMime : mime,
        sealedKind: key != null ? kind : null,
        ephemeral: true);
    final url = res?['url'];
    if (url is String && url.isNotEmpty) {
      // url is "/attachments/<id>" — the story only wants the <id>.
      final idx = url.lastIndexOf('/');
      final id = idx >= 0 ? url.substring(idx + 1) : url;
      if (key != null) {
        _storyMediaKeys[id] = key;
        // My own copy opens at once from what I hold.
        unawaited(MediaStore.instance.putBytes(
            SealMedia.withKey('${await _baseUrl}/stories/media/$id', key),
            Uint8List.fromList(bytes)));
      }
      return id;
    }
    return null;
  }

  // Keys of story media locked on this phone, by asset id (until posted).
  static final Map<String, Uint8List> _storyMediaKeys = {};
  // Whether my statuses can go sealed right now (asked at most every 30 s;
  // per account).
  static (int, DateTime, bool)? _storiesReady;

  /// 🔒 Whether my statuses can go sealed: every device of everyone who may
  /// see them opens sealed Stories (m3). Throws [SealError] when it can't
  /// be told right now.
  Future<bool> _storiesSealable() async {
    final me = await SealIngress.myUid();
    if (me == null) return false;
    final c = _storiesReady;
    if (c != null &&
        c.$1 == me &&
        DateTime.now().difference(c.$2).inSeconds < 30) {
      return c.$3;
    }
    final ok = await SealSpace.instance
        .namedReady(SealScope.story(me), {'m3'}, skipKeyless: true);
    _storiesReady = (me, DateTime.now(), ok);
    return ok;
  }

  /// 🔒 A status is never posted plain for being seen by many: when more
  /// people may see it than one key is made for, say so (once, wherever the
  /// post started) instead.
  static void _tooManyForStatus() {
    // (the app's root overlay: the navigator's own context sits above it)
    final overlay = navigatorKey.currentState?.overlay;
    final ctx = overlay?.context;
    if (overlay == null || ctx == null || !ctx.mounted) return;
    showToast(
        ctx,
        'Too many people can see your status to keep it end-to-end '
        'encrypted. Choose “Bonds” or hide some friends in “Who can see '
        'my status”, then post again.',
        type: ToastType.error,
        duration: const Duration(seconds: 7),
        overlay: overlay,
        hold: true);
  }

  /// A sealed status this phone couldn't open: quiet notes, never a lock
  /// note dressed up as a caption or a song title.
  static void _storyLockNotes(Map<String, dynamic> s) {
    for (final k in const ['caption', 'music_title', 'music_artist',
        'song_title', 'thumb']) {
      final v = s[k];
      if (v is String &&
          (v == SealSpace.waitingForKey ||
              v == SealSpace.unlockFailed ||
              SealScope.isSealed(v))) {
        s[k] = k == 'caption' ? '🔒' : null;
      }
    }
  }

  /// Post a story (photo/video/music). Returns the created story map, or null.
  Future<Map<String, dynamic>?> createStory({
    required String kind,
    String? mediaAssetId,
    String? mediaMime,
    String? caption,
    String? musicTitle,
    String? musicArtist,
    String? musicArtUrl,
    String? background,
    String? thumb, // video: tiny JPEG data URI for the status list
    String? songAssetId, // a song moment's clip (uploadStoryMedia)
    String? songTitle,
    int? songStartMs,
    int? coAuthorId, // a duo status with my person
  }) async {
    // Every post shows on "Your story" (posting ring → Posted ✓) and makes
    // Home refetch statuses — see StoryPosting.
    StoryPosting.instance.begin();
    var ok = false;
    try {
      final token = await _getToken();
      if (token == null) return null;
      // 🔒 Sealed with my Stories key when everyone who may see it can open
      // it. A duo also carries its caption and photo key sealed with my
      // person's Stories key (I hold it as one of their viewers), for the
      // people who see it under them. Locked media never goes without its
      // key sealed beside it.
      final mediaKey =
          mediaAssetId == null ? null : _storyMediaKeys[mediaAssetId];
      final songKey =
          songAssetId == null ? null : _storyMediaKeys[songAssetId];
      String? mediaUrlKey, songUrlKey, captionCo, mediaUrlKeyCo;
      final me = await SealIngress.myUid();
      // A duo goes sealed only when I hold my person's Stories key (their
      // Aluta shares it from 1.0.26); otherwise plain, as before — unless
      // its photo already went up sealed (then it can't be posted).
      final coReady = coAuthorId == null ||
          await SealSpace.instance
              .holdsNamedAsReader(SealScope.story(coAuthorId));
      if (!coReady && mediaKey != null) {
        _logger.w('createStory: sealed duo photo, no co-author key');
        return null;
      }
      final seal = me != null &&
          coReady &&
          (mediaKey != null || songKey != null || await _storiesSealable());
      if (seal && coAuthorId != null) {
        // Their viewers must open it too: never a duo only half sealed.
        final co = SealScope.story(coAuthorId);
        String frag(Uint8List k) =>
            '${SealMedia.fragment}${base64Url.encode(k).replaceAll('=', '')}';
        try {
          if (caption != null && caption.isNotEmpty) {
            captionCo =
                await SealSpace.instance.sealNamedAsReader(co, caption);
          }
          if (mediaKey != null) {
            mediaUrlKeyCo =
                await SealSpace.instance.sealNamedAsReader(co, frag(mediaKey));
          }
        } on SealError {
          _logger.w('createStory: no copy of the co-author\'s key');
          return null;
        }
      }
      if (seal) {
        final scope = SealScope.story(me);
        Future<String?> s(String? v) async => v == null || v.isEmpty
            ? v
            : await SealSpace.instance.sealNamed(scope, v);
        caption = await s(caption);
        musicTitle = await s(musicTitle);
        musicArtist = await s(musicArtist);
        // (cut to what the server keeps of a plain one first)
        final st = songTitle?.trim();
        songTitle = await s(st == null || st.length <= 200
            ? st
            : String.fromCharCodes(st.runes.take(200)));
        thumb = await s(thumb);
        // A sticker / GIF status's picture (the phone checks the address
        // when it opens it).
        if (kind == 'sticker') musicArtUrl = await s(musicArtUrl);
        String frag(Uint8List k) =>
            '${SealMedia.fragment}${base64Url.encode(k).replaceAll('=', '')}';
        if (mediaKey != null) mediaUrlKey = await s(frag(mediaKey));
        if (songKey != null) songUrlKey = await s(frag(songKey));
      } else if (mediaKey != null || songKey != null) {
        return null; // locked media can't go without its key
      }
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/stories'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'kind': kind,
          'media_asset_id': ?mediaAssetId,
          'media_mime': ?mediaMime,
          if (caption != null && caption.isNotEmpty) 'caption': caption,
          'music_title': ?musicTitle,
          'music_artist': ?musicArtist,
          'music_art_url': ?musicArtUrl,
          'background': ?background,
          'thumb': ?thumb,
          'song_asset_id': ?songAssetId,
          'song_title': ?songTitle,
          'song_start_ms': ?songStartMs,
          'co_author_id': ?coAuthorId,
          'media_url_key': ?mediaUrlKey,
          'song_url_key': ?songUrlKey,
          'caption_co': ?captionCo,
          'media_url_key_co': ?mediaUrlKeyCo,
        }),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final raw = _tryDecode(resp.body);
        final out =
            raw == null ? null : await SealSpace.instance.openJson(raw);
        // (as the feed marks it: its words quoted only into sealed chats)
        if (seal && out is Map<String, dynamic>) out['sealed'] = true;
        if (mediaAssetId != null) _storyMediaKeys.remove(mediaAssetId);
        if (songAssetId != null) _storyMediaKeys.remove(songAssetId);
        ok = out != null;
        return out;
      }
      _logger.w('createStory failed: ${resp.statusCode} ${resp.body}');
      return null;
    } on SealTooMany {
      _tooManyForStatus();
      return null;
    } catch (e) {
      _logger.e('createStory exception: $e');
      return null;
    } finally {
      StoryPosting.instance.end(ok: ok);
    }
  }

  /// Mark a story as viewed (idempotent, best-effort).
  Future<void> markStoryViewed(String storyId) async {
    try {
      final token = await _getToken();
      if (token == null) return;
      await http.post(
        Uri.parse('${await _baseUrl}/stories/$storyId/view'),
        headers: _authHeaders(token),
      );
    } catch (_) {/* best-effort */}
  }

  /// Who viewed my story (author only). Raw maps; [] on failure.
  Future<List<Map<String, dynamic>>> fetchStoryViewers(String storyId) async {
    try {
      final token = await _getToken();
      if (token == null) return [];
      final resp = await http.get(
        Uri.parse('${await _baseUrl}/stories/$storyId/viewers'),
        headers: _authHeaders(token),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        // 🔒 Reactions to a sealed status are sealed: opened here.
        final data = await SealSpace.instance.decode(resp.body);
        if (data is List) {
          return data
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
      }
      return [];
    } catch (e) {
      _logger.w('fetchStoryViewers failed: $e');
      return [];
    }
  }

  /// Note my quick reaction on a story (shows in the author's "Viewed by").
  /// 🔒 A sealed status's reaction goes sealed with the Stories key of
  /// [underId] — whose list I saw it in (its author, or a duo's co-author);
  /// when it can't be sealed, it isn't noted at all (the reaction still
  /// reaches them in our chat).
  Future<void> reactToStory(String storyId, String emoji,
      {bool sealed = false, int? underId}) async {
    try {
      if (sealed) {
        if (underId == null) return;
        try {
          emoji = await SealSpace.instance
              .sealNamedAsReader(SealScope.story(underId), emoji);
        } on SealError {
          return;
        }
        if (!SealScope.isSealed(emoji)) return;
      }
      final token = await _getToken();
      if (token == null) return;
      await http.post(
        Uri.parse('${await _baseUrl}/stories/$storyId/react'),
        headers: _authHeaders(token),
        body: jsonEncode({'emoji': emoji}),
      );
    } catch (_) {/* best-effort */}
  }

  /// Keep a bonded partner's status in our Space (a pinned moment).
  /// Returns null on success, else a short reason to show.
  /// 🔒 Its words become Our Space words: sealed for the two of you, like
  /// every other moment (the status itself expires).
  Future<String?> keepStoryInSpace(String storyId,
      {int? authorId,
      String? caption,
      String? mediaUrl,
      String? musicTitle,
      String? musicArtist,
      String? artUrl}) async {
    try {
      String? sealed;
      // 🔒 A sticker's picture / a song's title and artist become Our Space
      // words: sealed for the two of you (older servers ignore 'ref').
      String? pairRef;
      if (authorId != null) {
        final raw = artUrl != null && artUrl.isNotEmpty
            ? artUrl
            : (musicTitle != null && musicTitle.isNotEmpty
                ? jsonEncode({'title': musicTitle, 'artist': musicArtist ?? ''})
                : null);
        if (raw != null) {
          try {
            // Sealed the same way each time: the server knows a status
            // kept twice (it matches the ref) without reading it.
            final s = await _sealPairText(authorId, raw, fixed: true);
            if (s != null && SealScope.isSealed(s)) pairRef = s;
          } catch (_) {
            return 'Couldn\'t keep it — check your connection';
          }
        }
      }
      // 🔒 A sealed photo / video: its address-with-key sealed for the two
      // of you (the kept moment opens like any sealed one).
      String? refKey;
      final key = SealMedia.keyOf(mediaUrl);
      if (key != null && authorId != null) {
        final asset = SealMedia.bare(mediaUrl!).split('/').last;
        try {
          refKey = await _sealPairText(
              authorId, SealMedia.withKey('/attachments/$asset', key));
        } catch (_) {
          return 'Couldn\'t keep it — check your connection';
        }
        if (refKey == null || !SealScope.isSealed(refKey)) {
          return 'Couldn\'t keep it — try again';
        }
      }
      if (authorId != null && (caption ?? '').trim().isNotEmpty) {
        try {
          sealed = await _sealPairText(authorId, caption);
        } catch (_) {
          return 'Couldn\'t keep it — check your connection';
        }
        if (sealed == caption) sealed = null; // they can't read sealed yet
      }
      final token = await _getToken();
      if (token == null) return 'Please sign in again';
      final resp = await http.post(
        Uri.parse('${await _baseUrl}/stories/$storyId/keep'),
        headers: _authHeaders(token),
        body: jsonEncode({
          'caption': ?sealed,
          'ref_key': ?refKey,
          'ref': ?pairRef,
          // A song's title plain only when it couldn't go sealed (an older
          // partner): never both.
          if (pairRef == null) 'title': ?musicTitle,
          if (pairRef == null) 'artist': ?musicArtist,
        }),
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) return null;
      try {
        final d = jsonDecode(resp.body);
        if (d is Map && d['detail'] is String) return d['detail'] as String;
      } catch (_) {}
      return 'Couldn\'t keep it — try again';
    } catch (e) {
      _logger.w('keepStoryInSpace failed: $e');
      return 'Couldn\'t keep it — check your connection';
    }
  }

  /// Delete my own story.
  Future<bool> deleteStory(String storyId) async {
    try {
      final token = await _getToken();
      if (token == null) return false;
      final resp = await http.delete(
        Uri.parse('${await _baseUrl}/stories/$storyId'),
        headers: _authHeaders(token),
      );
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (e) {
      _logger.w('deleteStory failed: $e');
      return false;
    }
  }

  Map<String, dynamic>? _tryDecode(String body) {
    try {
      return jsonDecode(body) as Map<String, dynamic>?;
    } catch (_) {
      return null;
    }
  }

  // ignore: unused_field
  static final _unused = debugPrint; // suppress unused import warning
}
