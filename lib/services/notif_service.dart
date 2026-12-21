import 'dart:convert';
import 'dart:ui' show Color, DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:timezone/data/latest.dart' as tzdata;

import 'package:shared_preferences/shared_preferences.dart';

import '../screens/api_service.dart';
import 'group_meta.dart' show GroupMeta;
import 'quiet_hours.dart';
import 'web_notify_stub.dart'
    if (dart.library.js_interop) 'web_notify_web.dart';
import 'inline_reply_bridge_stub.dart'
    if (dart.library.isolate) 'inline_reply_bridge_io.dart';

/// Native bridge (see android MainActivity) for OS state the notification
/// plugin can't report — currently the full-screen-intent grant.
const MethodChannel _reliabilityChannel = MethodChannel('aluta/reliability');

/// Whether the app may currently show full-screen incoming-call intents (ring
/// over the lock screen). True on non-Android and pre-Android-14 (not gated);
/// on Android 14+ it reflects the real user-controlled grant. This is a genuine
/// OS query, unlike the notification plugin which can only *request* it.
Future<bool> fullScreenIntentAllowed() async {
  if (kIsWeb) return true;
  try {
    final ok =
        await _reliabilityChannel.invokeMethod<bool>('canUseFullScreenIntent');
    return ok ?? true;
  } catch (_) {
    // iOS / channel not registered / older OS → treat as allowed.
    return true;
  }
}

/// The device manufacturer (Build.MANUFACTURER), lowercased. Used to show the
/// OEM-specific "Autostart" steps on phones that need them (Xiaomi, Oppo…).
Future<String> deviceManufacturer() async {
  if (kIsWeb) return '';
  try {
    final m = await _reliabilityChannel.invokeMethod<String>('manufacturer');
    return (m ?? '').toLowerCase();
  } catch (_) {
    return '';
  }
}

/// Open the OEM "Autostart / Auto-launch" settings screen (falls back to the
/// app details page if the manufacturer screen can't be found).
Future<void> openAutostartSettings() async {
  if (kIsWeb) return;
  try {
    await _reliabilityChannel.invokeMethod('openAutostartSettings');
  } catch (_) {}
}

/// Open the "Display pop-up / show over lock screen" permission screen (MIUI
/// "Other permissions"; falls back to app details elsewhere).
Future<void> openPopupPermissionSettings() async {
  if (kIsWeb) return;
  try {
    await _reliabilityChannel.invokeMethod('openPopupPermissionSettings');
  } catch (_) {}
}

/// Thin wrapper around flutter_local_notifications for showing new-message
/// alerts + incoming-call rings while the app is backgrounded / killed. All
/// calls are best-effort / guarded.
final FlutterLocalNotificationsPlugin _fln = FlutterLocalNotificationsPlugin();
bool _ready = false;

// Action-button ids on the ringing call notification.
const String kCallAccept = 'call_accept';
const String kCallDecline = 'call_decline';

/// Wired by the app (home) so tapping Accept / Decline on the ringing
/// notification routes into the live call engine — this is what gives the
/// receiver working call controls even when the app is only in the background
/// (not actively on screen). `payload` is the JSON we attached to the
/// notification (caller id, group flag). Null while the app process isn't
/// running (killed) — that path is handled via [consumeCallLaunchAction].
void Function(String actionId, Map<String, dynamic> payload)? onCallAction;

/// Set by the home screen: tapping a MESSAGE notification (app alive/backgrounded)
/// routes here so we can open the sender's thread directly instead of just
/// landing on the chat list. `payload` carries `friend_id` + `sender_name`. The
/// killed-app (cold start) equivalent is [consumeMessageLaunchAction].
/// A tap that lands before home has wired this up is kept and handed over the
/// moment it is set, so a tap is never silently lost.
void Function(Map<String, dynamic> payload)? _onMessageTap;
Map<String, dynamic>? _pendingMessageTap;
void Function(Map<String, dynamic> payload)? get onMessageTap => _onMessageTap;
set onMessageTap(void Function(Map<String, dynamic> payload)? fn) {
  _onMessageTap = fn;
  final p = _pendingMessageTap;
  if (fn != null && p != null) {
    _pendingMessageTap = null;
    fn(p);
  }
}

/// Inline "Reply" action on message notifications (type a reply in the shade).
const String kMsgReply = 'msg_reply';
// "🎤 Voice" on a message notification → open that chat with the recorder on.
const String kMsgVoice = 'msg_voice';

/// Set to a thread key (`s<friendId>` / `c<conversationId>`) when the chat
/// should start recording a voice reply as soon as it's open (the 🎤 Voice
/// notification action, or the in-app reply banner's mic). The chat clears it.
final ValueNotifier<String?> pendingVoiceReply = ValueNotifier<String?>(null);

/// Set to a thread key (`s<friendId>`) when that chat should start Listen
/// Together as soon as it's open (the "Listen together" button on a "they
/// wanted to listen along" note). The chat clears it.
final ValueNotifier<String?> pendingListenTogether =
    ValueNotifier<String?>(null);

/// The song that Listen Together should start with (e.g. "Listen together"
/// on a friend's music status). Read once by the chat that starts it.
String? pendingListenTitle;

// ── Aluta notifications (everything that isn't a chat message or a call) ────
// Listen Together invites, tune-in requests, Our Space moments, reactions and
// Aluta-team replies. Each lives on its own channel (so it can be muted on
// its own in Android settings), can carry action buttons, and taps route to
// the home screen through [onAlutaTap] (or [consumeAlutaLaunchAction] on a
// cold start). Payload: {'type': 'aluta', 'kind': ..., ...}.
const String kLiveJoin = 'live_join';
const String kLiveLater = 'live_later';
const String kTuneLet = 'tune_let';
const String kTuneNo = 'tune_no';
const String kSongSend = 'song_send';
const String kSongNo = 'song_no';
const String kTuneAsk = 'tune_ask';
const String kListenBack = 'listen_back';
const String kOpen = 'open';

const String alutaListenChannel = 'aluta_listen';
const String alutaSpaceChannel = 'aluta_space';
const String alutaReactionChannel = 'aluta_reactions';
const String alutaTeamChannel = 'aluta_team';
const String alutaWalletChannel = 'aluta_wallet';

void Function(String? actionId, Map<String, dynamic> payload)? _onAlutaTap;
({String? a, Map<String, dynamic> p})? _pendingAlutaTap;
set onAlutaTap(void Function(String? actionId, Map<String, dynamic> p)? fn) {
  _onAlutaTap = fn;
  final pend = _pendingAlutaTap;
  if (fn != null && pend != null) {
    _pendingAlutaTap = null;
    fn(pend.a, pend.p);
  }
}

/// The per-person bundle key: everything from one friend (messages, invites,
/// reactions, Our Space) stacks under their name in the shade.
String personGroupKey(String personKey) => 'aluta_p_$personKey';

int _personSummaryId(String personKey) =>
    950000 + (personKey.hashCode.abs() % 40000);

/// The bundle header for one person. Some phones (Xiaomi / HyperOS) show it as
/// a card of its own, so it carries the LATEST line ("📞 Missed call", the last
/// message) and the same tap target — never a vague "New from …".
Future<void> _showPersonSummary(
    String personKey, String personName, String channel,
    {String? body, String? payload}) async {
  try {
    await _fln.show(
      id: _personSummaryId(personKey),
      title: personName,
      body: (body == null || body.trim().isEmpty) ? personName : body,
      payload: payload,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          channel,
          _channelNames[channel] ?? 'Ozily',
          icon: '@drawable/ic_stat_ozily',
          groupKey: personGroupKey(personKey),
          setAsGroupSummary: true,
          onlyAlertOnce: true,
        ),
      ),
    );
  } catch (_) {}
}

const Map<String, String> _channelNames = {
  'aluta_messages': 'Messages',
  alutaListenChannel: 'Listen Together',
  alutaSpaceChannel: 'Our Space',
  alutaReactionChannel: 'Reactions',
  alutaTeamChannel: 'Ozily team',
  alutaWalletChannel: 'Our Wallet Diary',
};

/// Show an Aluta notification (see the block comment above).
Future<void> showAlutaNotification({
  required String channel,
  required String title,
  required String body,
  required int id,
  required Map<String, dynamic> payload,
  List<(String id, String label)> actions = const [],
  Uint8List? picture,
  List<String>? lines,
  String? personKey,
  String? personName,
  bool silent = false,
}) async {
  if (kIsWeb) {
    _webNotify(title, body,
        payload: jsonEncode({'type': 'aluta', ...payload}),
        tag: personKey ?? 'aluta-$id');
    return;
  }
  try {
    if (!_ready) await initNotifications();
    final p = {'type': 'aluta', ...payload};
    final group =
        personKey == null ? _msgGroupKey : personGroupKey(personKey);
    // Quiet hours: music + Our Space alerts land silently in the shade.
    final hush = silent ||
        ((channel == alutaListenChannel || channel == alutaSpaceChannel) &&
            await QuietHours.isNow());
    await _fln.show(
      id: id,
      title: title,
      body: body,
      payload: jsonEncode(p),
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          channel,
          _channelNames[channel] ?? 'Ozily',
          importance: hush ? Importance.low : Importance.high,
          priority: hush ? Priority.low : Priority.high,
          silent: hush,
          icon: '@drawable/ic_stat_ozily',
          groupKey: group,
          styleInformation: picture != null
              ? BigPictureStyleInformation(
                  ByteArrayAndroidBitmap(picture),
                  contentTitle: title,
                  summaryText: body,
                  hideExpandedLargeIcon: true,
                )
              : (lines != null && lines.length > 1
                  ? InboxStyleInformation(lines,
                      contentTitle: title,
                      summaryText: '${lines.length} reactions')
                  : BigTextStyleInformation(body)),
          largeIcon: picture != null ? ByteArrayAndroidBitmap(picture) : null,
          actions: [
            for (final a in actions)
              AndroidNotificationAction(
                a.$1,
                a.$2,
                // "Not now" style answers don't need the app open.
                showsUserInterface:
                    a.$1 != kLiveLater && a.$1 != kTuneNo && a.$1 != kSongNo,
                cancelNotification: true,
              ),
          ],
        ),
      ),
    );
    if (personKey != null && personName != null) {
      await _showPersonSummary(personKey, personName, channel,
          body: body, payload: jsonEncode(p));
    }
  } catch (_) {/* best-effort */}
}

Future<void> cancelAlutaNotification(int id) async {
  if (kIsWeb) return;
  try {
    if (!_ready) await initNotifications();
    await _fln.cancel(id: id);
    await _tidyPersonSummaries();
  } catch (_) {}
}

/// Sign-out: nothing of this account stays in the notification shade
/// (banners hold unlocked words and media labels).
Future<void> cancelAllAlutaNotifications() async {
  if (kIsWeb) return;
  try {
    if (!_ready) await initNotifications();
    await _fln.cancelAll();
  } catch (_) {}
}

/// Public: tidy the shade's per-person headers (called when Aluta comes back
/// to the front — a tapped banner auto-clears but its header would stay).
Future<void> tidyNotificationBundles() async {
  if (kIsWeb) return;
  await _tidyPersonSummaries();
}

/// The same, once Android has really taken the tapped one away.
Future<void> _tidySoon() async {
  await Future.delayed(const Duration(milliseconds: 400));
  await _tidyPersonSummaries();
}

/// Is this one still in the shade? (True when Android can't tell.)
Future<bool> notifUp(int id) async {
  try {
    final active = await _android?.getActiveNotifications();
    if (active == null) return true;
    return active.any((n) => n.id == id);
  } catch (_) {
    return true;
  }
}

/// This Ozily is up to date: "Ozily … is ready" has nothing to say any more
/// (ours, and the one Android showed by itself from the push).
Future<void> clearUpdateNotices() async {
  try {
    final ours = alutaNotifId('app_update', '0');
    final active = await _android?.getActiveNotifications();
    if (active == null) return;
    for (final n in active) {
      final id = n.id;
      if (id == null || (id != ours && n.tag != 'app_update')) continue;
      await _fln.cancel(id: id, tag: n.tag);
    }
  } catch (_) {}
}

/// Drop any person bundle header whose notifications are all gone — the
/// header otherwise lingers on its own (opened chat, answered call…).
Future<void> _tidyPersonSummaries() async {
  try {
    final active = await _android?.getActiveNotifications();
    if (active == null) return;
    final summaryIds = <int, String>{};
    final childGroups = <String>{};
    for (final n in active) {
      final g = n.groupKey;
      if (g == null || !g.startsWith('aluta_p_')) continue;
      final pk = g.substring('aluta_p_'.length);
      if (n.id == _personSummaryId(pk)) {
        summaryIds[n.id ?? 0] = g;
      } else {
        childGroups.add(g);
      }
    }
    for (final e in summaryIds.entries) {
      if (!childGroups.contains(e.value)) await _fln.cancel(id: e.key);
    }
  } catch (_) {}
}

/// Stable slots: one per (kind, person) so a newer one replaces the older.
int alutaNotifId(String kind, String key) =>
    4000000 + ('$kind:$key'.hashCode.abs() % 900000);

/// One slot per friend for their music moments — a tune-in ask, the "wanted
/// to listen along" note it turns into, "they're playing now", a song ask.
/// The newest replaces the older one instead of stacking a pile of banners.
int musicNotifId(String friendId) => alutaNotifId('music', friendId);

/// Cold start from an Aluta notification (or one of its buttons).
Future<({String? actionId, Map<String, dynamic> payload})?>
    consumeAlutaLaunchAction() async {
  if (kIsWeb) return null;
  try {
    final details = await _fln.getNotificationAppLaunchDetails();
    if (details == null || !details.didNotificationLaunchApp) return null;
    final r = details.notificationResponse;
    final p = _decodePayload(r?.payload);
    if (p['type'] != 'aluta') return null;
    return (actionId: r?.actionId, payload: p);
  } catch (_) {
    return null;
  }
}

Map<String, dynamic> _decodePayload(String? raw) {
  if (raw == null || raw.isEmpty) return const {};
  try {
    final v = jsonDecode(raw);
    return v is Map<String, dynamic> ? v : const {};
  } catch (_) {
    return const {};
  }
}

/// Foreground / app-alive tap handler. A tapped Accept/Decline action (or the
/// notification body) lands here; we hand call actions to [onCallAction].
/// Web: the browser's own notification, only while the Aluta tab is in the
/// background (an open tab shows its in-app banners). A click focuses the
/// tab and routes exactly like tapping a phone notification.
void _webNotify(String title, String body,
    {String? payload, String? tag}) {
  if (!webTabHidden) return;
  webNotifyShow(
    title: title,
    body: body,
    tag: tag,
    onClick: payload == null
        ? null
        : () => _onNotifResponse(NotificationResponse(
              notificationResponseType:
                  NotificationResponseType.selectedNotification,
              payload: payload,
            )),
  );
}

/// Ask the browser for notification permission (web only; a no-op elsewhere).
/// Returns 'granted' / 'denied' / 'default' / 'unsupported'.
Future<String> requestWebNotifications() => webNotifyRequest();

/// The browser's current notification permission (web only).
String get webNotificationsPermission => webNotifyPermission;

void _onNotifResponse(NotificationResponse r) {
  final a = r.actionId;
  if (a == kCallAccept || a == kCallDecline) {
    onCallAction?.call(a!, _decodePayload(r.payload));
    return;
  }
  final p = _decodePayload(r.payload);
  // Inline reply typed in the notification → send it, no app needed.
  if (a == kMsgReply) {
    _sendInlineReply(p, r.input);
    return;
  }
  // 🎤 Voice → open the thread with the recorder on.
  if (a == kMsgVoice && p['type'] == 'message') {
    final vp = {...p, 'voice': true};
    final fn = _onMessageTap;
    if (fn != null) {
      fn(vp);
    } else {
      _pendingMessageTap = vp;
    }
    return;
  }
  // Listen Together / tune-in / Our Space / team → home routes it.
  if (p['type'] == 'aluta') {
    if (a == kLiveLater || a == kTuneNo || a == kSongNo) _tidySoon();
    if (a == kLiveLater) {
      _declineLiveFromShade(p);
      return;
    }
    // The asker's wait simply times out (they can ask again).
    if (a == kTuneNo || a == kSongNo) return;
    final fn = _onAlutaTap;
    if (fn != null) {
      fn(a, p);
    } else {
      _pendingAlutaTap = (a: a, p: p);
    }
    return;
  }
  // Tapping a message notification's body → open that thread.
  if (p['type'] == 'message') {
    final fn = _onMessageTap;
    if (fn != null) {
      fn(p);
    } else {
      _pendingMessageTap = p; // home not wired yet → hand over when it is
    }
  }
}

/// Fired (main isolate, app alive) after a notification inline reply was
/// sent — Home refreshes that card ("✓ You: …", unread cleared).
void Function(int? friendId, int? conversationId)? onInlineReplySent;

/// APP isolate (once, at start-up): send inline replies typed while Aluta
/// runs in the background here, not from the notification's isolate.
void listenForInlineRepliesHere() => listenForInlineReplies(_sendInlineReply);

/// Send what was typed into a notification's Reply box to that DM / group,
/// mark the thread read, and clear the banner. Works from the background
/// isolate too (app closed). On failure the banner says so — tap opens chat.
Future<void> _sendInlineReply(Map<String, dynamic> p, String? input) async {
  final text = (input ?? '').trim();
  if (text.isEmpty) return;
  final fid = int.tryParse((p['friend_id'] ?? '').toString());
  final cid = int.tryParse((p['conversation_id'] ?? '').toString());
  if (fid == null && cid == null) return;
  final notifId = messageNotifId(
      senderId: p['friend_id']?.toString(),
      conversationId: p['conversation_id']?.toString());
  final api = ApiService();
  Future<Map<String, dynamic>?> send() =>
      api.sendMessage(fid ?? 0, text, conversationId: cid);
  var sent = await send();
  // A closed app's access token may have expired — refresh once, retry.
  if (sent == null && await api.refreshAccessToken()) sent = await send();
  try {
    if (!_ready) await initNotifications();
    if (sent != null) {
      // Clear the banner THE MOMENT it's sent — Android keeps the Reply
      // button spinning until the notification is updated/removed, so doing
      // the read-receipt calls first (they can be slow) left it "sending…"
      // long after the message was delivered.
      await _fln.cancel(id: notifId);
      await _tidyPersonSummaries();
      onInlineReplySent?.call(fid, cid);
      // Then mark the thread read (best-effort, never holds anything up).
      try {
        if (cid != null) {
          await api
              .markConversationRead(cid)
              .timeout(const Duration(seconds: 8));
        } else if (fid != null) {
          await api
              .markMessagesAsReadPatch(fid)
              .timeout(const Duration(seconds: 8));
        }
      } catch (_) {}
    } else {
      await _fln.show(
        id: notifId,
        title: (p['group_title'] ?? p['sender_name'] ?? 'Ozily').toString(),
        body: "Couldn't send your reply — tap to open the chat",
        payload: jsonEncode(p),
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            _channelId,
            _channelName,
            importance: Importance.high,
            priority: Priority.high,
            icon: '@drawable/ic_stat_ozily',
            groupKey: _msgGroupKey,
          ),
        ),
      );
    }
  } catch (_) {/* best-effort */}
}

/// "Not now" on a Listen Together invite: tell the host, without opening Aluta.
Future<void> _declineLiveFromShade(Map<String, dynamic> p) async {
  final sid = (p['session_id'] ?? '').toString();
  if (sid.isEmpty) return;
  // A group jam is an open room, not a personal invite — "Not now" just
  // dismisses; the host isn't told anyone declined.
  if ((p['conversation_id'] ?? '').toString().isNotEmpty) return;
  try {
    await ApiService().declineLiveSession(sid);
  } catch (_) {}
}

/// Background isolate tap handler (app killed). Must be a top-level, AOT entry.
/// We can't touch app state here; declining just lets the notification cancel
/// itself (cancelNotification: true) and the caller times out. Accept is picked
/// up on next launch via [consumeCallLaunchAction].
@pragma('vm:entry-point')
Future<void> _onNotifBgResponse(NotificationResponse r) async {
  // Decline on a ringing call while Aluta is closed: tell the caller through
  // the server, so their screen ends now instead of ringing out 45 s. An
  // inline message reply typed while the app is closed is sent from here,
  // and so is "Not now" on a Listen Together invite.
  if (r.actionId == kCallDecline) {
    try {
      DartPluginRegistrant.ensureInitialized();
    } catch (_) {}
    final p = _decodePayload(r.payload);
    final cid = int.tryParse('${p['caller_id'] ?? ''}');
    if (cid != null && p['group'] != true) {
      final api = ApiService();
      var ok = await api.declineCallFromShade(cid);
      if (!ok && await api.refreshAccessToken()) {
        await api.declineCallFromShade(cid);
      }
    }
    return;
  }
  // "Not now": the banner went with the tap, its person's header goes too
  // (some phones show that one as a card of its own).
  if (r.actionId == kLiveLater ||
      r.actionId == kTuneNo ||
      r.actionId == kSongNo) {
    try {
      DartPluginRegistrant.ensureInitialized();
    } catch (_) {}
    await _tidySoon();
    if (r.actionId == kLiveLater) {
      await _declineLiveFromShade(_decodePayload(r.payload));
    }
    return;
  }
  if (r.actionId != kMsgReply) return;
  try {
    DartPluginRegistrant.ensureInitialized(); // secure storage + prefs here
  } catch (_) {}
  final p = _decodePayload(r.payload);
  // 🔒 Aluta running in the background: it sends the reply itself (one
  // encrypted session, one sender at a time). Closed: send it from here.
  if (await handInlineReplyToApp(p, r.input)) return;
  await _sendInlineReply(p, r.input);
}

/// On cold start, returns the call action the user tapped in the notification
/// that launched the app (e.g. Accept from a killed state), or null. The app
/// uses this to reconnect and auto-answer. Safe to call once at startup.
/// [actionId] is the tapped action (kCallAccept / kCallDecline) or null when the
/// user tapped the notification BODY (they expect the full-screen call UI).
Future<({String? actionId, Map<String, dynamic> payload})?>
    consumeCallLaunchAction() async {
  if (kIsWeb) return null;
  try {
    final details = await _fln.getNotificationAppLaunchDetails();
    if (details == null || !details.didNotificationLaunchApp) return null;
    final resp = details.notificationResponse;
    final a = resp?.actionId;
    final payload = _decodePayload(resp?.payload);
    // A call notification carries caller_id (1:1) or group=true. Return it
    // whether the user tapped Accept/Decline OR just the notification body —
    // a body tap dismisses the notification, so the app must show the call UI.
    final isCall = payload.containsKey('caller_id') || payload['group'] == true;
    if (a == kCallAccept || a == kCallDecline || isCall) {
      return (actionId: a, payload: payload);
    }
    return null;
  } catch (_) {
    return null;
  }
}

const _channelId = 'aluta_messages';
const _channelName = 'Messages';

// Incoming-call channel. NB the id is versioned (_v2): a channel's sound,
// vibration and importance are LOCKED at creation and Android ignores later
// changes to the same id. Bumping the id is the only way to ship the new
// ringtone-style config to devices that already created the old 'aluta_calls'
// channel (with a plain notification ding). The old one is deleted below.
const _callChannelId = 'aluta_calls_v2';
const _callChannelName = 'Incoming calls';
const _callNotifId = 2001;

// The phone's own ringtone (whatever the user set for incoming calls). Using
// this URI + the RINGTONE audio usage makes an Aluta call ring on the ring
// stream, at ring volume, with the same tone as a normal/WhatsApp call —
// instead of the short message notification sound.
const _systemRingtoneUri = 'content://settings/system/ringtone';

const _diaryChannelId = 'aluta_diary_plans';
const _diaryChannelName = 'Diary plan reminders';
// Notification-id namespace for scheduled diary-plan reminders, so they can be
// reconciled (cancelled/rescheduled) without touching message/call ids. A plan
// with entry id E schedules at (_diaryNotifBase + E).
const int _diaryNotifBase = 3000000;
const int _diaryNotifMax = 3999999;

bool _tzReady = false;
void _ensureTimeZones() {
  if (_tzReady) return;
  try {
    tzdata.initializeTimeZones();
    _tzReady = true;
  } catch (_) {/* best-effort — scheduling just no-ops if this fails */}
}

Future<void> initNotifications() async {
  if (_ready || kIsWeb) return;
  try {
    _ensureTimeZones();
    const android =
        AndroidInitializationSettings('@drawable/ic_stat_ozily');
    await _fln.initialize(
      settings: const InitializationSettings(android: android),
      onDidReceiveNotificationResponse: _onNotifResponse,
      onDidReceiveBackgroundNotificationResponse: _onNotifBgResponse,
    );
    final android_ = _fln.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    await android_?.requestNotificationsPermission();
    // Android 14+ (API 34) gates full-screen intents behind a dedicated
    // permission that isn't granted by default — without it a `call_offer`
    // push can't wake/turn on the screen, it just lands quietly in the shade.
    // Best-effort: on older Androids this is a no-op.
    try {
      await android_?.requestFullScreenIntentPermission();
    } catch (_) {/* not available on this OS/plugin path */}
    // Retire the old call channel (plain ding) so only the ringtone one remains.
    try {
      await android_?.deleteNotificationChannel(channelId: 'aluta_calls');
    } catch (_) {/* fine if it never existed */}
    await android_?.createNotificationChannel(
      const AndroidNotificationChannel(
        _channelId,
        _channelName,
        description: 'New chat messages',
        importance: Importance.high,
      ),
    );
    await android_?.createNotificationChannel(
      AndroidNotificationChannel(
        _callChannelId,
        _callChannelName,
        description: 'Incoming voice calls',
        importance: Importance.max,
        playSound: true,
        // Ring with the phone's set ringtone, on the ringtone stream.
        sound: const UriAndroidNotificationSound(_systemRingtoneUri),
        audioAttributesUsage: AudioAttributesUsage.notificationRingtone,
        enableVibration: true,
        vibrationPattern:
            Int64List.fromList(<int>[0, 1000, 800, 1000, 800, 1000]),
      ),
    );
    // One channel per kind of Aluta alert, so each can be muted on its own.
    for (final ch in const [
      (alutaListenChannel, 'Listen Together',
          'Invites to listen together and tune-in requests', Importance.high),
      (alutaSpaceChannel, 'Our Space',
          'Moments, dedications and notes from your partner', Importance.high),
      (alutaReactionChannel, 'Reactions',
          'Emoji reactions to your messages', Importance.defaultImportance),
      (alutaTeamChannel, 'Ozily team',
          'Replies to your feedback and help requests',
          Importance.defaultImportance),
      (alutaWalletChannel, 'Our Wallet Diary',
          'Entries, confirmations and join requests in your shared wallets',
          Importance.defaultImportance),
    ]) {
      await android_?.createNotificationChannel(AndroidNotificationChannel(
          ch.$1, ch.$2,
          description: ch.$3, importance: ch.$4));
    }
    // Gentle, low-key channel for Our Diary plan reminders (a warm nudge, not a
    // ring). Default importance so it lands quietly in the shade.
    await android_?.createNotificationChannel(
      const AndroidNotificationChannel(
        _diaryChannelId,
        _diaryChannelName,
        description: 'Reminders for plans you pinned in Our Diary',
        importance: Importance.defaultImportance,
      ),
    );
    _ready = true;
  } catch (_) {/* best-effort */}
}

// ── Our Diary: pinned-plan reminders ─────────────────────────────────────────

/// A plan the couple pinned for a reminder. [id] is the diary entry id (used to
/// derive a stable notification id so a reschedule replaces the old one).
class PlanReminder {
  final int id;
  final String title; // what to show (plan title, else a snippet of the body)
  final DateTime date; // the plan's day (local); reminder fires that morning
  const PlanReminder({required this.id, required this.title, required this.date});
}

int _diaryNotifId(int entryId) {
  final v = _diaryNotifBase + entryId;
  return v > _diaryNotifMax ? _diaryNotifBase + (entryId % 1000000) : v;
}

/// The exact instant a reminder should fire for [day]: 9:00am on that calendar
/// day in the DEVICE's local wall-clock, expressed as a UTC-anchored TZDateTime
/// (so it fires at 9am local regardless of the tz database's default location —
/// we don't need to know the device's IANA zone name). Null if that instant is
/// already in the past.
tz.TZDateTime? _reminderInstant(DateTime day) {
  // 9am on the plan's day, in local wall-clock; toUtc() applies the device's
  // real offset to get the correct absolute instant.
  final localNine = DateTime(day.year, day.month, day.day, 9, 0);
  final utc = localNine.toUtc();
  final when = tz.TZDateTime.from(utc, tz.UTC);
  final now = tz.TZDateTime.now(tz.UTC);
  if (!when.isAfter(now)) {
    // Same-day-but-past (e.g. pinned in the afternoon for today): nudge shortly
    // so a plan for "today" still reminds. A truly past day → skip.
    if (day.year == now.toLocal().year &&
        day.month == now.toLocal().month &&
        day.day == now.toLocal().day) {
      return now.add(const Duration(minutes: 1));
    }
    return null;
  }
  return when;
}

Future<void> _scheduleDiaryReminder(PlanReminder p) async {
  final when = _reminderInstant(p.date);
  if (when == null) return;
  final title = p.title.trim().isEmpty ? 'A plan for today 💛' : p.title.trim();
  try {
    await _fln.zonedSchedule(
      id: _diaryNotifId(p.id),
      title: 'Upcoming plan 💛',
      body: title,
      scheduledDate: when,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          _diaryChannelId,
          _diaryChannelName,
          channelDescription: 'Reminders for plans you pinned in Our Diary',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
          icon: '@drawable/ic_stat_ozily',
        ),
      ),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      payload: '{"type":"diary_plan"}',
    );
  } catch (_) {/* best-effort — exact-alarm perms etc. */}
}

// My Wallet Diary's evening reminders ("log today's money"): the next few
// evenings, re-planned by the Wallet Diary as it changes (pochi
// services/reminders.dart). Their own id namespace and channel.
const _walletChannelId = 'aluta_wallet_reminders';
const _walletChannelName = 'Wallet Diary reminders';
const int _walletNotifBase = 4100000;
const int _walletNotifMax = 4100099;

/// Schedules the Wallet Diary's evening reminders at exactly [at] (local
/// times), replacing any scheduled before; [at] empty: none. Tapped → the
/// Wallet Diary. Best-effort; a no-op on web and where scheduling isn't
/// supported.
Future<void> syncWalletReminders(List<DateTime> at, String title, String body) async {
  if (kIsWeb) return;
  try {
    if (!_ready) await initNotifications();
    _ensureTimeZones();
    try {
      final pending = await _fln.pendingNotificationRequests();
      for (final req in pending) {
        if (req.id >= _walletNotifBase && req.id <= _walletNotifMax) {
          await _fln.cancel(id: req.id);
        }
      }
    } catch (_) {/* listing not supported: cancel our ids one by one */
      for (var i = _walletNotifBase; i < _walletNotifBase + 14; i++) {
        try {
          await _fln.cancel(id: i);
        } catch (_) {}
      }
    }
    final now = tz.TZDateTime.now(tz.UTC);
    var i = 0;
    for (final local in at) {
      // Local wall-clock → its absolute instant (as _reminderInstant does).
      final when = tz.TZDateTime.from(local.toUtc(), tz.UTC);
      if (!when.isAfter(now) || _walletNotifBase + i > _walletNotifMax) continue;
      try {
        await _fln.zonedSchedule(
          id: _walletNotifBase + i++,
          title: title,
          body: body,
          scheduledDate: when,
          notificationDetails: const NotificationDetails(
            android: AndroidNotificationDetails(
              _walletChannelId,
              _walletChannelName,
              channelDescription: 'The evening reminder to log the day in My Wallet Diary',
              importance: Importance.defaultImportance,
              priority: Priority.defaultPriority,
              icon: '@drawable/ic_stat_ozily',
            ),
          ),
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          payload: '{"type":"aluta","kind":"wallet_day"}',
        );
      } catch (_) {/* best-effort — exact-alarm perms etc. */}
    }
  } catch (_) {}
}

const int _walletNoteBase = 4100100;
const int _walletNoteMax = 4100199;

/// My Wallet Diary's one-off notifications, each its own words (a loan due
/// today, or still unpaid three days on): replaces the ones scheduled
/// before. Tapped → the Wallet Diary. Best-effort; not on the web.
Future<void> syncWalletNotes(List<({DateTime at, String title, String body})> notes) async {
  if (kIsWeb) return;
  try {
    if (!_ready) await initNotifications();
    _ensureTimeZones();
    try {
      final pending = await _fln.pendingNotificationRequests();
      for (final req in pending) {
        if (req.id >= _walletNoteBase && req.id <= _walletNoteMax) {
          await _fln.cancel(id: req.id);
        }
      }
    } catch (_) {
      for (var i = _walletNoteBase; i <= _walletNoteMax; i++) {
        try {
          await _fln.cancel(id: i);
        } catch (_) {}
      }
    }
    final now = tz.TZDateTime.now(tz.UTC);
    var i = 0;
    for (final n in notes) {
      final when = tz.TZDateTime.from(n.at.toUtc(), tz.UTC);
      if (!when.isAfter(now) || _walletNoteBase + i > _walletNoteMax) continue;
      try {
        await _fln.zonedSchedule(
          id: _walletNoteBase + i++,
          title: n.title,
          body: n.body,
          scheduledDate: when,
          notificationDetails: const NotificationDetails(
            android: AndroidNotificationDetails(
              _walletChannelId,
              _walletChannelName,
              channelDescription: 'Reminders from My Wallet Diary (the evening log, loans due)',
              importance: Importance.defaultImportance,
              priority: Priority.defaultPriority,
              icon: '@drawable/ic_stat_ozily',
            ),
          ),
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          payload: '{"type":"aluta","kind":"wallet_day"}',
        );
      } catch (_) {/* best-effort */}
    }
  } catch (_) {}
}

/// Reconcile the OS's scheduled diary reminders to exactly [plans]: schedule the
/// ones that should exist, and cancel any previously-scheduled diary reminder
/// (in our id namespace) that's no longer pinned — so unpinning on either
/// partner's device clears the reminder here on the next space open. Idempotent
/// and best-effort; a no-op on web.
Future<void> syncDiaryReminders(List<PlanReminder> plans) async {
  if (kIsWeb) return;
  try {
    if (!_ready) await initNotifications();
    _ensureTimeZones();
    final wantIds = <int>{for (final p in plans) _diaryNotifId(p.id)};
    // Cancel stale ones still pending in our namespace.
    try {
      final pending = await _fln.pendingNotificationRequests();
      for (final req in pending) {
        if (req.id >= _diaryNotifBase &&
            req.id <= _diaryNotifMax &&
            !wantIds.contains(req.id)) {
          await _fln.cancel(id: req.id);
        }
      }
    } catch (_) {/* listing not supported → skip the prune */}
    // (Re)schedule the desired set (same id replaces any existing one).
    for (final p in plans) {
      await _scheduleDiaryReminder(p);
    }
  } catch (_) {/* best-effort */}
}

/// Cancel a single diary reminder immediately (e.g. the user just unpinned or
/// deleted the plan) without waiting for the next reconcile.
Future<void> cancelDiaryReminder(int entryId) async {
  if (kIsWeb) return;
  try {
    await _fln.cancel(id: _diaryNotifId(entryId));
  } catch (_) {/* best-effort */}
}

const _msgGroupKey = 'aluta_messages_group';

/// A stable per-conversation notification id. Keeps ONE banner per chat (a new
/// message from the same sender replaces the old instead of piling up),
/// prevents different chats from clobbering each other (they used to share a
/// fixed id), and lets a chat's banner be cancelled when you open it.
int messageNotifId({String? senderId, String? conversationId}) {
  final key = (conversationId != null && conversationId.isNotEmpty)
      ? 'c:$conversationId'
      : 's:${senderId ?? ''}';
  return 100000 + (key.hashCode.abs() % 800000);
}

/// Cancel the banner for one conversation — called when the user opens it, so a
/// message they're now reading stops showing in the shade.
Future<void> cancelConversationNotifications(
    {String? senderId, String? conversationId}) async {
  if (kIsWeb) return;
  try {
    if (!_ready) await initNotifications();
    await _fln.cancel(
        id: messageNotifId(senderId: senderId, conversationId: conversationId));
    // What else pointed at this chat: reactions to my messages, a heartbeat,
    // "they're online". Seen by being here.
    final group = conversationId != null && conversationId.isNotEmpty;
    await _fln.cancel(
        id: alutaNotifId('react', group ? 'c$conversationId' : 's$senderId'));
    if (!group) {
      await _fln.cancel(id: alutaNotifId('beat', '$senderId'));
      await _fln.cancel(id: alutaNotifId('online', '$senderId'));
    }
    await _tidyPersonSummaries();
  } catch (_) {/* best-effort */}
}

Future<void> showMessageNotification({
  required String title,
  required String body,
  int id = 1001,
  // When set, tapping the notification opens this sender's DM thread (both
  // while the app is alive and on cold start) instead of just the chat list.
  String? senderId,
  String? senderName,
  // When set, this is a GROUP message: tapping opens the group thread
  // (conversation) rather than a DM with the sender.
  String? conversationId,
  String? groupTitle,
  // When set, tapping scrolls to + highlights this exact message in the thread.
  String? messageId,
  // A personal @-mention: shown even when the group is muted.
  bool bypassMute = false,
  // Not a message (a heartbeat, "they're online"): quiet hours hush it.
  bool hushable = false,
  // Sent while I sleep (after a good night): shown without sound.
  bool quiet = false,
  // [id] is a place of its own: never on top of this chat's unread message.
  bool ownSlot = false,
}) async {
  // A group the user muted stays quiet (except a mention of me).
  final gid = int.tryParse(conversationId ?? '');
  if (!bypassMute && gid != null && await GroupMeta.isMutedStored(gid)) {
    return;
  }
  if (kIsWeb) {
    final hasGroup = conversationId != null && conversationId.isNotEmpty;
    final hasSender = senderId != null && senderId.isNotEmpty;
    _webNotify(title, body,
        payload: (hasGroup || hasSender)
            ? jsonEncode({
                'type': 'message',
                if (hasSender) 'friend_id': senderId,
                'sender_name': senderName ?? title,
                if (hasGroup) 'conversation_id': conversationId,
                if (hasGroup && groupTitle != null && groupTitle.isNotEmpty)
                  'group_title': groupTitle,
                if (messageId != null && messageId.isNotEmpty)
                  'message_id': messageId,
              })
            : null,
        tag: hasGroup ? 'c$conversationId' : (hasSender ? 's$senderId' : null));
    return;
  }
  try {
    if (!_ready) await initNotifications();
    String? payload;
    final hasGroup = conversationId != null && conversationId.isNotEmpty;
    final hasSender = senderId != null && senderId.isNotEmpty;
    if (hasGroup || hasSender) {
      payload = jsonEncode({
        'type': 'message',
        if (hasSender) 'friend_id': senderId,
        'sender_name': senderName ?? title,
        if (hasGroup) 'conversation_id': conversationId,
        if (hasGroup && groupTitle != null && groupTitle.isNotEmpty)
          'group_title': groupTitle,
        if (messageId != null && messageId.isNotEmpty) 'message_id': messageId,
      });
    }
    final notifId = !ownSlot && (hasGroup || hasSender)
        ? messageNotifId(senderId: senderId, conversationId: conversationId)
        : id;
    // One bundle per person / group: their messages, invites, reactions and
    // Our Space alerts stack under one name instead of a pile of "Aluta".
    final personKey = hasGroup
        ? 'c$conversationId'
        : (hasSender ? 's$senderId' : null);
    final hush = quiet || (hushable && await QuietHours.isNow());
    await _fln.show(
      id: notifId,
      title: title,
      body: body,
      payload: payload,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          importance: hush ? Importance.low : Importance.high,
          priority: hush ? Priority.low : Priority.high,
          silent: hush,
          icon: '@drawable/ic_stat_ozily',
          // Bundled per person (see personKey); the per-conversation id keeps
          // one banner per sender.
          groupKey:
              personKey == null ? _msgGroupKey : personGroupKey(personKey),
          // A chat banner gets an inline Reply box (answer without opening).
          actions: payload == null
              ? null
              : const [
                  AndroidNotificationAction(
                    kMsgReply,
                    'Reply',
                    inputs: [
                      AndroidNotificationActionInput(label: 'Write a reply…'),
                    ],
                    showsUserInterface: false,
                    cancelNotification: false,
                    // Lets Android offer its quick-reply suggestions and use
                    // its full reply handling (some phones' send arrow only
                    // reacts on such replies).
                    allowGeneratedReplies: true,
                  ),
                  // A voice reply: opens the chat with the recorder running.
                  AndroidNotificationAction(
                    kMsgVoice,
                    '🎤 Voice',
                    showsUserInterface: true,
                    cancelNotification: true,
                  ),
                ],
        ),
      ),
    );
    if (personKey != null) {
      await _showPersonSummary(personKey,
          (hasGroup ? groupTitle : senderName) ?? title, _channelId,
          body: body, payload: payload);
    }
  } catch (_) {/* best-effort */}
}

/// On cold start, returns the message-notification payload the user tapped to
/// launch the app (so home can open that thread), or null. Mirrors
/// [consumeCallLaunchAction] but for `type: 'message'` payloads.
Future<Map<String, dynamic>?> consumeMessageLaunchAction() async {
  if (kIsWeb) return null;
  try {
    final details = await _fln.getNotificationAppLaunchDetails();
    if (details == null || !details.didNotificationLaunchApp) return null;
    final resp = details.notificationResponse;
    final p = _decodePayload(resp?.payload);
    if (p['type'] != 'message') return null;
    return resp?.actionId == kMsgVoice ? {...p, 'voice': true} : p;
  } catch (_) {
    return null;
  }
}

/// Show a ringing incoming-call notification (from an FCM `call_offer` push).
/// Rings with the phone's ringtone on the max-importance call channel, loops
/// until answered/dismissed (FLAG_INSISTENT), and uses a full-screen intent so
/// it surfaces the call over the lock screen. Auto-clears after 45s so a lost
/// dismiss can never ring forever. Tapping it opens the app.
Future<void> showCallNotification({
  required String caller,
  String? callerId,
  bool isGroup = false,
  int? room,
  int id = _callNotifId,
}) async {
  if (kIsWeb) {
    // The in-app ringing screen is already up — this just pulls me back to
    // the Aluta tab.
    _webNotify(
        isGroup ? '📞 $caller' : '📞 $caller is calling',
        isGroup
            ? 'Group call on Ozily — tap to answer'
            : 'Ozily call — tap to answer',
        tag: 'aluta-call');
    return;
  }
  try {
    if (!_ready) await initNotifications();
    // Attach who's calling so the Accept/Decline actions (and a cold-start
    // launch) can route back to the right caller / group room.
    final payloadMap = <String, dynamic>{'group': isGroup, 'caller_name': caller};
    if (callerId != null) payloadMap['caller_id'] = callerId;
    if (room != null) payloadMap['room'] = room;
    final payload = jsonEncode(payloadMap);
    await _fln.show(
      id: id,
      title: 'Incoming call',
      body: '$caller is calling…',
      payload: payload,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          _callChannelId,
          _callChannelName,
          importance: Importance.max,
          priority: Priority.max,
          category: AndroidNotificationCategory.call,
          fullScreenIntent: true,
          ongoing: true,
          autoCancel: false,
          playSound: true,
          sound: const UriAndroidNotificationSound(_systemRingtoneUri),
          audioAttributesUsage: AudioAttributesUsage.notificationRingtone,
          enableVibration: true,
          vibrationPattern:
              Int64List.fromList(<int>[0, 1000, 800, 1000, 800, 1000]),
          // FLAG_INSISTENT (0x4): keep ringing/vibrating until the notification
          // is answered or dismissed — that's what makes it behave like a call
          // rather than a one-shot ding.
          additionalFlags: Int32List.fromList(<int>[4]),
          // Safety net: if the "call ended" dismiss never arrives (e.g. the
          // callee's app was killed and the dismiss push was lost), stop after
          // the 45s ring window instead of ringing forever.
          timeoutAfter: 45000,
          visibility: NotificationVisibility.public,
          ticker: 'Incoming call',
          icon: '@drawable/ic_stat_ozily',
          // The whole point of this change: give the receiver working call
          // controls right on the notification, even when the app isn't on
          // screen. Decline cancels the ring locally; Accept brings the app
          // up to answer.
          actions: <AndroidNotificationAction>[
            const AndroidNotificationAction(
              kCallDecline,
              '✕  Decline',
              cancelNotification: true,
              titleColor: Color(0xFFE53935),
            ),
            const AndroidNotificationAction(
              kCallAccept,
              '📞  Accept',
              showsUserInterface: true,
              cancelNotification: true,
              titleColor: Color(0xFF2E7D32),
            ),
          ],
        ),
      ),
    );
  } catch (_) {/* best-effort */}
}

/// Stop/clear the ringing call notification (call answered, declined, or the
/// caller cancelled). Safe to call even if nothing is showing.
Future<void> cancelCallNotification() async {
  if (kIsWeb) return;
  _callRingOver = DateTime.now().millisecondsSinceEpoch;
  try {
    await _fln.cancel(id: _callNotifId);
  } catch (_) {/* best-effort */}
  // Tell a re-ringing loop in ANOTHER isolate (the push handler of a closed
  // app) that this call is over, so it never brings the banner back.
  try {
    final p = await SharedPreferences.getInstance();
    await p.setInt(_kCallOverKey, _callRingOver);
  } catch (_) {}
}

const _kCallOverKey = 'call_ring_over_at_v1';
int _callRingOver = 0;

/// Keep an incoming call in sight for the whole ring: Android shrinks a
/// heads-up banner away after a few seconds, so while the call is still
/// ringing the banner (with Accept / Decline) is posted again every 9 s —
/// until it's answered, declined, cancelled by the caller, or 45 s pass.
/// Safe to run from the push isolate of a closed app.
///
/// [since]: when this call started ringing (taken BEFORE the first banner),
/// so an answer/cancel that lands in between is never missed. [quietWhile]:
/// skip a re-post while it returns true (Aluta itself is on screen).
Future<void> keepCallBannerUp({
  required String caller,
  String? callerId,
  bool isGroup = false,
  int? room,
  int? since,
  bool Function()? quietWhile,
}) async {
  if (kIsWeb) return;
  final started = since ?? DateTime.now().millisecondsSinceEpoch;
  for (var i = 0; i < 4; i++) {
    await Future<void>.delayed(const Duration(seconds: 9));
    if (_callRingOver >= started) return;
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      if ((p.getInt(_kCallOverKey) ?? 0) >= started) return;
    } catch (_) {}
    if (quietWhile?.call() ?? false) continue;
    await showCallNotification(
        caller: caller, callerId: callerId, isGroup: isGroup, room: room);
  }
}

// ── Permission helpers (used by the Call reliability screen) ─────────────────

AndroidFlutterLocalNotificationsPlugin? get _android =>
    _fln.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();

/// Are notifications enabled for the app? (null-safe → true on non-Android.)
Future<bool> notificationsEnabled() async {
  if (kIsWeb) return true;
  try {
    return await _android?.areNotificationsEnabled() ?? true;
  } catch (_) {
    return true;
  }
}

/// Ask for the POST_NOTIFICATIONS runtime permission (Android 13+).
Future<void> askNotificationsPermission() async {
  if (kIsWeb) return;
  try {
    await initNotifications();
    await _android?.requestNotificationsPermission();
  } catch (_) {/* best-effort */}
}

/// Ask for the Android-14 full-screen-intent permission (opens its settings
/// screen). Returns whether it's granted where the plugin can tell.
Future<bool?> askFullScreenIntentPermission() async {
  if (kIsWeb) return true;
  try {
    await initNotifications();
    return await _android?.requestFullScreenIntentPermission();
  } catch (_) {
    return null;
  }
}

// ── Attachment downloads (DownloadManager) ──────────────────────────────────
// A quiet, ongoing progress notification while a file downloads in the
// background, so the user sees it keep going after leaving the chat or
// turning the screen off; it turns into "Downloaded" when done.

const String _dlChannelId = 'aluta_downloads';

/// Stable id per download (derived from the url).
/// Below 100000, where the messages' ids begin.
int downloadNotifId(String key) => 70000 + (key.hashCode.abs() % 29000);

/// [open]: where a tap goes, as on a message (see [showMessageNotification]).
Future<void> showDownloadProgress(String key, String name, int? percent,
    {Map<String, dynamic>? open}) async {
  if (kIsWeb) return;
  try {
    await initNotifications();
    await _fln.show(
      id: downloadNotifId(key),
      title: name,
      body: percent == null ? 'Downloading…' : 'Downloading · $percent%',
      payload: open == null ? null : jsonEncode(open),
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          _dlChannelId,
          'Downloads',
          channelDescription: 'Files downloading from your chats',
          importance: Importance.low,
          priority: Priority.low,
          onlyAlertOnce: true,
          ongoing: true,
          autoCancel: false,
          showProgress: true,
          indeterminate: percent == null,
          maxProgress: 100,
          progress: percent ?? 0,
          icon: '@drawable/ic_stat_ozily',
        ),
      ),
    );
  } catch (_) {}
}

Future<void> finishDownloadNotif(String key, String name, bool ok,
    {Map<String, dynamic>? open}) async {
  if (kIsWeb) return;
  try {
    await _fln.show(
      id: downloadNotifId(key),
      title: name,
      body: ok
          ? (open == null
              ? 'Downloaded · open it from the chat'
              : 'Downloaded · tap to see it in the chat')
          : kDownloadPaused,
      payload: open == null ? null : jsonEncode(open),
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          _dlChannelId,
          'Downloads',
          channelDescription: 'Files downloading from your chats',
          importance: Importance.low,
          priority: Priority.low,
          onlyAlertOnce: true,
          autoCancel: true,
          icon: '@drawable/ic_stat_ozily',
        ),
      ),
    );
  } catch (_) {}
}

const String kDownloadPaused =
    'Paused · continues by itself when the network is better';

/// By its channel; Android 7 and older have none: by its id.
bool _isDownload(int? id, String? channel) => channel == null
    ? id != null && id >= 70000 && id < 99000
    : channel == _dlChannelId;

/// Is this download's notice still in the shade? (True when Android can't
/// tell.)
Future<bool> downloadNotifUp(String key) async {
  try {
    final active = await _android?.getActiveNotifications();
    if (active == null) return true;
    return active.any(
        (n) => n.id == downloadNotifId(key) && _isDownload(n.id, n.channelId));
  } catch (_) {
    return true;
  }
}

/// At start: "Downloading…" / "Paused" notices of an earlier run, which no
/// download looks after any more. A "Downloaded" stays until it's tapped.
Future<void> clearUnfinishedDownloadNotifs() async {
  try {
    final active = await _android?.getActiveNotifications();
    if (active == null) return;
    for (final n in active) {
      final id = n.id;
      if (id == null || !_isDownload(id, n.channelId)) continue;
      if ((n.body ?? '').startsWith('Downloaded')) continue;
      await _fln.cancel(id: id);
    }
  } catch (_) {}
}

Future<void> cancelDownloadNotif(String key) async {
  if (kIsWeb) return;
  try {
    await _fln.cancel(id: downloadNotifId(key));
  } catch (_) {}
}
