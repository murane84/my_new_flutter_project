import 'package:flutter/foundation.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'contact_names.dart';
import 'group_meta.dart';
import 'heartbeat_log.dart';
import 'app_updater.dart';
import 'live_session_service.dart' show activeLiveSession;
import 'notif_service.dart';
import '../widgets/reply_banner.dart';
import '../screens/api_service.dart';
import '../screens/token_helper.dart' show getToken, mySessionId;
import '../utils/app_config.dart';
import '../utils/session_events.dart';
import '../e2ee/seal_ingress.dart';

/// A small picture for an Our Space photo alert (best-effort, ~3 s).
Future<Uint8List?> _fetchPicture(String ref) async {
  if (ref.isEmpty) return null;
  try {
    final url = ref.startsWith('http') ? ref : '${await AppConfig.baseUrl}$ref';
    final token = await getToken();
    final r = await http.get(Uri.parse(url), headers: {
      if (token != null) 'Authorization': 'Bearer $token',
    }).timeout(const Duration(seconds: 3));
    if (r.statusCode == 200 && r.bodyBytes.isNotEmpty &&
        r.bodyBytes.length < 4 * 1024 * 1024) {
      return r.bodyBytes;
    }
  } catch (_) {}
  return null;
}

/// Reactions on one chat collapse into one notification: the last few lines
/// are kept on the device (fresh within 6 h) and shown as a list.
/// Seen or swiped away → the next one starts a new list: what's been seen
/// never comes back as "(+3 more)".
Future<List<String>> _reactionLines(String key, String line) async {
  try {
    final p = await SharedPreferences.getInstance();
    final up = await notifUp(alutaNotifId('react', key));
    final raw = up ? p.getString('rx_lines_$key') : null;
    var lines = <String>[];
    if (raw != null) {
      final d = jsonDecode(raw);
      if (d is Map &&
          DateTime.now().millisecondsSinceEpoch - ((d['at'] as num?) ?? 0) <
              6 * 3600 * 1000) {
        lines = [for (final x in (d['lines'] as List? ?? const [])) '$x'];
      }
    }
    lines = [line, ...lines].take(6).toList();
    await p.setString('rx_lines_$key',
        jsonEncode({'at': DateTime.now().millisecondsSinceEpoch, 'lines': lines}));
    return lines;
  } catch (_) {
    return [line];
  }
}

/// Whether Firebase Cloud Messaging is supported on this platform. FCM only has
/// an Android/iOS implementation in this app — on web / Windows / Linux every
/// call is a no-op (and touching FirebaseMessaging there would throw).
bool get fcmSupported =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// Tracks the ONE conversation the user is actively viewing in the foreground,
/// so a foreground FCM for that same conversation doesn't also raise a banner —
/// the in-app delivery already showed the message and played its tone. Every
/// other conversation still notifies normally.
class ActiveChat {
  ActiveChat._();
  static final ActiveChat instance = ActiveChat._();

  String? _dmFriendId; // open DM's friend id (matches a DM push's sender_id)
  String? _convId; // open group's conversation id

  void enterDm(String friendId) {
    _dmFriendId = friendId;
    _convId = null;
  }

  void enterGroup(String conversationId) {
    _convId = conversationId;
    _dmFriendId = null;
  }

  // Clear only if still the active one, so returning from a nested chat/screen
  // doesn't wipe the chat beneath it.
  void leaveDm(String friendId) {
    if (_dmFriendId == friendId) _dmFriendId = null;
  }

  void leaveGroup(String conversationId) {
    if (_convId == conversationId) _convId = null;
  }

  /// True when an incoming message belongs to the conversation on screen.
  bool suppresses({String? senderId, String? convId}) {
    if (convId != null && convId.isNotEmpty) {
      return _convId != null && _convId == convId;
    }
    if (senderId != null && senderId.isNotEmpty) {
      return _dmFriendId != null && _dmFriendId == senderId;
    }
    return false;
  }
}

/// The sender the way *I* know them: my phone-book name for their number
/// (`sender_phone`, which the server adds to every push), else [registered] —
/// their Aluta profile name. Works in the background isolate too: the saved
/// names are read from the snapshot ContactNames keeps on the device.
Future<String> _knownAs(Map<String, dynamic> data, String registered) async {
  final phone = (data['sender_phone'] ?? '').toString().trim();
  if (phone.isEmpty) return registered;
  try {
    await ContactNames.instance
        .ensureLoaded()
        .timeout(const Duration(seconds: 2));
  } catch (_) {}
  if (!ContactNames.instance.hasRealName(phone)) return registered;
  final saved = ContactNames.instance.nameFor(phone)?.trim();
  return (saved == null || saved.isEmpty) ? registered : saved;
}

/// A line the server wrote with the registered name in it ("Belina shared a
/// moment") → the same line with my saved name ("My wife shared a moment").
String _swapName(String text, String registered, String knownAs) =>
    (registered.isEmpty || knownAs == registered)
        ? text
        : text.replaceAll(registered, knownAs);

/// Turn an FCM data payload into a local notification. Shared by the foreground
/// listener (below) and the background isolate handler (in main.dart), so a
/// message/call is shown the same way whether the app is open, backgrounded, or
/// terminated. The server sends DATA-only pushes, so the client always controls
/// how they're displayed.
Future<void> handleFcmData(Map<String, dynamic> data,
    {bool foreground = false, bool systemShown = false}) async {
  try {
    // 🔒 Sealed text: the phone reads its own copy for the banner.
    data = await SealIngress.openPush(data);
    final type = (data['type'] ?? '').toString();
    // Their registered name as the server wrote it (and may have put inside
    // the title/body), and how *I* know them — used by every branch below.
    final registered = (data['actor_name'] ??
            data['sender_name'] ??
            data['caller_name'] ??
            data['host_username'] ??
            data['from_name'] ??
            '')
        .toString();
    final known = await _knownAs(data, registered);
    String mine(String text) => _swapName(text, registered, known);
    if (type == 'call_offer') {
      final since = DateTime.now().millisecondsSinceEpoch;
      final caller = mine((data['caller_name'] ?? 'Someone').toString());
      final callerId = (data['caller_id'] ?? '').toString();
      await showCallNotification(
        caller: caller,
        callerId: callerId.isEmpty ? null : callerId,
      );
      // Bring the banner back while it's still ringing (Android hides it
      // after a few seconds). Stops the moment the call is answered/ended.
      // (App open: the call engine runs the same loop itself.)
      if (!foreground) {
        await keepCallBannerUp(
            caller: caller,
            callerId: callerId.isEmpty ? null : callerId,
            since: since);
      }
    } else if (type == 'group_call') {
      final caller = mine((data['caller_name'] ?? 'Someone').toString());
      final title = (data['title'] ?? 'Group').toString();
      final room = int.tryParse((data['room'] ?? '').toString());
      await showCallNotification(
        caller: '$caller · $title',
        isGroup: true,
        room: room,
      );
    } else if (type == 'live_invite') {
      // "Listen together" invite while the app was closed/backgrounded. Show a
      // heads-up so the user opens the app; on open, the notification socket
      // reconnects and the server re-delivers the invite → the prompt appears.
      // App open: the socket already shows the invite prompt.
      if (foreground) return;
      // Already in this session (Aluta in the background mid-session).
      if (activeLiveSession?.controller.sessionId ==
          (data['session_id'] ?? '').toString()) {
        return;
      }
      final host = mine((data['host_username'] ?? 'Someone').toString());
      final song = (data['track_title'] ?? '').toString().trim();
      final hostId = (data['host_id'] ?? '').toString();
      // A GROUP jam (server live.py /rooms): only its members get this, and a
      // group I muted stays quiet.
      final convId = (data['conversation_id'] ?? '').toString();
      final gTitle = (data['group_title'] ?? '').toString().trim();
      final gid = int.tryParse(convId);
      if (gid != null && await GroupMeta.isMutedStored(gid)) return;
      final isGroup = gid != null;
      await showAlutaNotification(
        channel: alutaListenChannel,
        title: isGroup
            ? '🎧 $host started a jam${gTitle.isEmpty ? '' : ' in $gTitle'}'
            : '🎧 $host wants to listen with you',
        body: song.isEmpty
            ? (isGroup
                ? 'Drop in — everyone hears the same song, in sync'
                : 'You\'ll hear the same song, in sync')
            : '$song · you\'ll hear it in sync',
        // One slot per host: a newer invite (or the "missed" note) replaces it.
        id: alutaNotifId('live', hostId),
        payload: {
          'kind': 'live_invite',
          'session_id': data['session_id'],
          'host_id': hostId,
          'host_name': host,
          'track_title': song,
          if (isGroup) 'conversation_id': convId,
          if (isGroup) 'group_title': gTitle,
        },
        actions: const [(kLiveJoin, 'Join'), (kLiveLater, 'Not now')],
        personKey: isGroup ? 'c$convId' : (hostId.isEmpty ? null : 's$hostId'),
        personName: isGroup && gTitle.isNotEmpty ? gTitle : host,
      );
    } else if (type == 'tune_in_request') {
      // App open in front: the live socket already shows the "let them in?"
      // card — no second banner.
      if (foreground) return;
      // A friend asks to listen along to MY song while Aluta was closed.
      // 'from_id' (FCM reserves 'from'); 'from' kept for older servers.
      final from = (data['from_id'] ?? data['from'] ?? '').toString();
      // Already listening together with them (the push of an ask I said
      // yes to, arriving late): nothing to ask any more.
      if (activeLiveSession?.peerId?.toString() == from) return;
      final who = mine((data['from_name'] ?? 'Your friend').toString());
      final song = (data['title'] ?? '').toString().trim();
      await showAlutaNotification(
        channel: alutaListenChannel,
        title: '🎧 $who wants to tune in',
        body: song.isEmpty
            ? 'Listen along to your song — they join right where you are'
            : 'Listen along to "$song" — they join right where you are',
        id: musicNotifId(from),
        payload: {
          'kind': 'tune_in',
          'from': from,
          'from_name': who,
          'title': song,
        },
        actions: const [(kTuneLet, 'Let them in'), (kTuneNo, 'Not now')],
        personKey: from.isEmpty ? null : 's$from',
        personName: who,
      );
    } else if (type == 'tune_in_cancel') {
      // The asker stopped waiting. App in front: the socket closes the card.
      if (foreground) return;
      final from = (data['from_id'] ?? data['from'] ?? '').toString();
      if (from.isEmpty) return;
      if (data['missed'] != '1') {
        await cancelAlutaNotification(musicNotifId(from));
        return;
      }
      // Unanswered → the stale ask becomes a gentle note to answer later.
      final who = mine((data['from_name'] ?? 'Your friend').toString());
      final song = (data['title'] ?? '').toString().trim();
      await showAlutaNotification(
        channel: alutaListenChannel,
        title: '🎧 $who wanted to listen along',
        body: song.isEmpty
            ? 'You were busy — invite them back to listen together?'
            : 'to "$song" — invite them back to listen together?',
        id: musicNotifId(from),
        payload: {'kind': 'listen_back', 'from': from, 'from_name': who},
        actions: const [(kListenBack, 'Listen together')],
        personKey: 's$from',
        personName: who,
        silent: true, // a note, not an alarm
      );
    } else if (type == 'friend_playing') {
      // "Tell me when they play music" fired (server online_watch.py). In
      // front, the socket shows it in-app.
      if (foreground) return;
      final fid = (data['friend_id'] ?? '').toString();
      final who = mine((data['friend_name'] ?? 'Your friend').toString());
      final song = (data['title'] ?? '').toString().trim();
      final artist = (data['artist'] ?? '').toString().trim();
      await showAlutaNotification(
        channel: alutaListenChannel,
        title: song.isEmpty
            ? '🎶 $who is playing music'
            : '🎶 $who is playing "$song"',
        body: artist.isEmpty
            ? 'Tune in — you join right where they are'
            : '$artist · tune in, you join right where they are',
        id: musicNotifId(fid),
        payload: {
          'kind': 'play_watch',
          'from': fid,
          'from_name': who,
          'title': song,
        },
        actions: const [(kTuneAsk, 'Tune in')],
        personKey: fid.isEmpty ? null : 's$fid',
        personName: who,
      );
    } else if (type == 'jam_countdown') {
      // A group jam's vote timer just started (server conversations.py).
      // App in front: the poll in the chat shows it live.
      if (foreground) return;
      final convId = (data['conversation_id'] ?? '').toString();
      final gid = int.tryParse(convId);
      if (gid != null && await GroupMeta.isMutedStored(gid)) return;
      final gTitle = (data['group_title'] ?? 'Your group').toString();
      final mins = (data['minutes'] ?? '2').toString();
      final q = (data['question'] ?? '').toString().trim();
      await showMessageNotification(
        title: '🗳️ $gTitle · vote closes in $mins min',
        body: q.isEmpty ? 'Pick the next song before the jam decides' : q,
        conversationId: convId.isEmpty ? null : convId,
        groupTitle: gTitle,
        messageId: (data['message_id'] ?? '').toString().isEmpty
            ? null
            : data['message_id'].toString(),
        hushable: true,
      );
    } else if (type == 'our_wallet') {
      // Our Wallet Diary news (server routers/our_wallet.py): who did what —
      // never amounts. App in front: the socket's toast says it. A muted
      // group stays quiet. Tap → that wallet's screen.
      if (foreground) return;
      final kind = (data['wallet_kind'] ?? '').toString();
      final ref = (data['wallet_ref'] ?? '').toString();
      final gid = kind == 'group' ? int.tryParse(ref) : null;
      if (gid != null && await GroupMeta.isMutedStored(gid)) return;
      var gTitle = (data['group_title'] ?? '').toString();
      if (gTitle.startsWith('🔒')) gTitle = 'Your group'; // a sealed name
      final event = (data['wallet_event'] ?? '').toString();
      final from = (data['from_id'] ?? '').toString();
      final who = from.isEmpty ? '' : mine((data['from_name'] ?? '').toString());
      final body = mine((data['body'] ?? '').toString());
      await showAlutaNotification(
        channel: alutaWalletChannel,
        title: kind == 'group'
            ? '💰 Our Wallet Diary · $gTitle'
            : '💰 Our Wallet Diary',
        body: body,
        id: alutaNotifId('wallet', '$kind:$ref:$event:${data['entry_id'] ?? data['request_id'] ?? ''}'),
        payload: {
          'kind': 'wallet',
          'wallet_kind': kind,
          'wallet_ref': ref,
          if (kind == 'group') 'group_title': gTitle,
        },
        actions: const [(kOpen, 'Open')],
        personKey: from.isEmpty ? null : 's$from',
        personName: who.isEmpty ? null : who,
      );
    } else if (type == 'app_update') {
      // A new build was published. Open app: the socket already toasted it.
      // Closed: one notification per build, only if it's newer than mine.
      final build = int.tryParse('${data['build']}') ?? 0;
      if (foreground || !AppUpdater.instance.supported) return;
      final mineB =
          int.tryParse((await PackageInfo.fromPlatform()).buildNumber) ?? 0;
      final p = await SharedPreferences.getInstance();
      if (build <= mineB || (p.getInt(AppUpdater.kPushed) ?? 0) >= build) {
        return;
      }
      await p.setInt(AppUpdater.kPushed, build);
      // The cycle picks it up next time Aluta runs (6-hour reminders).
      await AppUpdater.rememberPushed(build);
      // The push carried its own notification (shown by Android even when a
      // battery saver keeps Aluta asleep): don't show a second one.
      if (systemShown) return;
      final note = (data['note'] ?? '').toString().trim();
      await showAlutaNotification(
        channel: alutaTeamChannel,
        title: '✨ Ozily ${data['version'] ?? ''} is ready',
        body: note.isEmpty
            ? 'Tap to update — your chats stay as they are'
            : '$note · tap to update',
        id: alutaNotifId('app_update', '0'),
        payload: {'kind': 'app_update'},
        actions: const [(kOpen, 'Update')],
      );
    } else if (type == 'update_nudge' && data['reason'] == 'our_wallet') {
      // An invitation to update for Our Wallet Diary that reached a device
      // which already has it (another, newer device of mine): no update to
      // ask for — it's simply wallet news. Tap → that wallet.
      if (foreground) return;
      final kind = (data['wallet_kind'] ?? 'pair').toString();
      final who = mine((data['from_name'] ?? 'Your friend').toString());
      final from = (data['from_id'] ?? '').toString();
      await showAlutaNotification(
        channel: alutaWalletChannel,
        title: '💰 Our Wallet Diary',
        body: kind == 'group'
            ? '$who turned on Our Wallet Diary in your group'
            : '$who wants to start Our Wallet Diary with you',
        id: alutaNotifId('wallet', 'invite:$kind:${data['wallet_ref'] ?? ''}'),
        payload: {
          'kind': 'wallet',
          'wallet_kind': kind,
          'wallet_ref': (data['wallet_ref'] ?? from).toString(),
        },
        actions: const [(kOpen, 'Open')],
        personKey: from.isEmpty ? null : 's$from',
        personName: who,
      );
    } else if (type == 'update_nudge') {
      // My partner invites me to the newest Aluta (server spaces.py). Open
      // app: the socket shows the personal card. Tap → the update card.
      if (foreground || !AppUpdater.instance.supported) return;
      final from = (data['from_id'] ?? '').toString();
      final note = (data['note'] ?? '').toString().trim();
      await showAlutaNotification(
        channel: alutaTeamChannel,
        title: mine((data['body'] ?? 'Your partner wants you on the new Ozily 💞')
            .toString()),
        body: note.isEmpty ? 'Tap to update — your chats stay as they are'
            : '✨ $note · tap to update',
        id: alutaNotifId('update_nudge', from),
        payload: {'kind': 'app_update'},
        actions: const [(kOpen, 'Update')],
      );
    } else if (type == 'new_signin') {
      // Another device signed in to my account (never this one itself).
      if (foreground) return; // (Home shows it live)
      final sid = (data['sid'] ?? '').toString();
      if (sid.isNotEmpty && sid == await mySessionId()) return;
      await showAlutaNotification(
        channel: alutaTeamChannel,
        title: (data['title'] ?? 'New sign-in 🔐').toString(),
        body: (data['body'] ?? 'A new device signed in to your Ozily.')
            .toString(),
        id: alutaNotifId('new_signin', sid),
        payload: {'kind': 'devices'},
        actions: const [(kOpen, 'Open')],
      );
    } else if (type == 'partner_updated') {
      // The partner I invited is on the new version now.
      if (foreground) return;
      final from = (data['from_id'] ?? '').toString();
      await showAlutaNotification(
        channel: alutaTeamChannel,
        title: (data['title'] ?? 'Our Space 💞').toString(),
        body: mine((data['body'] ?? 'Your partner is here ✨').toString()),
        id: alutaNotifId('partner_updated', from),
        payload: {'kind': 'space', 'from': from},
        actions: const [(kOpen, 'Open')],
      );
    } else if (type == 'plan_updated' || type == 'admin_payment') {
      // A plan started / ended (or, on the owner's phone, a payment to check).
      if (type == 'plan_updated') SessionEvents.instance.markPlanChanged();
      await showAlutaNotification(
        channel: alutaTeamChannel,
        title: (data['title'] ?? 'Ozily').toString(),
        body: (data['body'] ?? '').toString(),
        id: alutaNotifId(type, (data['title'] ?? '').toString()),
        payload: {'kind': type == 'plan_updated' ? 'plan' : 'admin'},
        actions: const [(kOpen, 'Open')],
      );
    } else if (type == 'phone_claim') {
      // "Is your number still yours?" / "Your number was moved" → Profile.
      await showAlutaNotification(
        channel: alutaTeamChannel,
        title: (data['title'] ?? 'Ozily').toString(),
        body: (data['body'] ?? '').toString(),
        id: alutaNotifId('phone_claim', ''),
        payload: {'kind': 'phone_claim'},
        actions: const [(kOpen, 'Open')],
      );
    } else if (type == 'feedback_update') {
      final fid = (data['feedback_id'] ?? '').toString();
      await showAlutaNotification(
        channel: alutaTeamChannel,
        title: (data['title'] ?? 'Ozily team').toString(),
        body: (data['body'] ?? 'Tap to see it').toString(),
        id: alutaNotifId('feedback', fid),
        payload: {'kind': 'feedback', 'feedback_id': fid},
        actions: const [(kOpen, 'Open')],
      );
    } else if (type == 'space_moment') {
      final from = (data['from_id'] ?? '').toString();
      final who = mine((data['from_name'] ?? 'Your partner').toString());
      final kind = (data['kind'] ?? '').toString();
      final caption = (data['caption'] ?? '').toString().trim();
      final song = (data['song'] ?? '').toString().trim();
      final pic = kind == 'photo'
          ? await _fetchPicture((data['photo'] ?? '').toString())
          : null;
      final (String title, String body) = switch (kind) {
        'song' || 'dedication' => (
            song.isEmpty
                ? '🎵 $who dedicated a song to you'
                : '🎵 $who dedicated "$song" to you',
            caption.isEmpty ? 'Tap to listen 💛' : caption,
          ),
        'photo' => (
            '💛 $who pinned a moment',
            caption.isEmpty ? 'A new photo of the two of you' : caption,
          ),
        'note' => ('💛 $who left you a note',
            caption.isEmpty ? 'Tap to read it' : caption),
        'heart' => ('💌 $who kept a heart in Our Space', 'Tap to see it'),
        'voice' => ('🎤 $who pinned a voice note',
            caption.isEmpty ? 'Tap to listen' : caption),
        _ => ('💛 $who pinned a moment for you',
            caption.isEmpty ? 'Tap to see it' : caption),
      };
      await showAlutaNotification(
        channel: alutaSpaceChannel,
        title: title,
        body: body,
        id: alutaNotifId('moment', (data['moment_id'] ?? from).toString()),
        payload: {
          'kind': 'space',
          'from': from,
          'space_id': data['space_id'],
          'moment_id': data['moment_id'],
        },
        actions: [
          (kOpen, (kind == 'song' || kind == 'dedication') ? 'Listen' : 'Open'),
        ],
        picture: pic,
        personKey: from.isEmpty ? null : 's$from',
        personName: who,
      );
    } else if (type == 'heartbeat_tap') {
      // Partner's wordless "thinking of you" (server spaces.py). In the
      // foreground the live socket already pulses the app — no banner.
      final from = (data['from_id'] ?? '').toString();
      final fromId = int.tryParse(from);
      if (fromId != null) await HeartbeatLog.record(fromId);
      if (foreground) return;
      await showMessageNotification(
        title: mine((data['title'] ?? '💓').toString()),
        body: mine((data['body'] ?? 'is thinking of you').toString()),
        // Its own slot (never replaces another alert); tap opens their chat.
        id: alutaNotifId('beat', from),
        ownSlot: true,
        senderId: from.isEmpty ? null : from,
        senderName: mine((data['from_name'] ?? '').toString()),
        hushable: true,
      );
    } else if (type == 'friend_online') {
      // "Tell me when they're online" fired (server online_watch.py). In the
      // foreground the socket shows the in-app card instead.
      if (foreground) return;
      final fid = (data['friend_id'] ?? '').toString();
      final who = mine((data['friend_name'] ?? 'Your friend').toString());
      final listen = (data['purpose'] ?? '') == 'listen';
      await showMessageNotification(
        title: '$who is online now 🟢',
        body: listen
            ? 'Ready to listen together? 🎧'
            : "Say hi while they're here 👋",
        id: alutaNotifId('online', fid),
        ownSlot: true,
        senderId: fid.isEmpty ? null : fid,
        senderName: who,
        hushable: true,
      );
    } else if (type == 'reaction') {
      // Someone reacted to MY message (server messages.py). Open chat → the
      // bubble already shows it live, so no banner for that thread.
      final who = mine((data['sender_name'] ?? 'Someone').toString());
      final senderId = (data['sender_id'] ?? '').toString();
      final convId = (data['conversation_id'] ?? '').toString();
      final groupTitle = (data['group_title'] ?? '').toString();
      final messageId = (data['message_id'] ?? '').toString();
      if (foreground &&
          ActiveChat.instance.suppresses(senderId: senderId, convId: convId)) {
        return;
      }
      // 🔒 A sealed reaction this phone couldn't open: no emoji, never the
      // lock itself.
      final rawEmoji = (data['emoji'] ?? '❤️').toString();
      final emoji = rawEmoji.startsWith('🔒') ? '' : rawEmoji;
      final preview = (data['body'] ?? '').toString().trim();
      final quoted = preview.isEmpty
          ? 'your message'
          : '“${preview.length > 60 ? '${preview.substring(0, 60)}…' : preview}”';
      final isGroup = convId.isNotEmpty;
      // One collapsing alert per chat: "Ozilane reacted ❤️ to … (+2 more)".
      final chatKey = isGroup ? 'c$convId' : 's$senderId';
      final line = emoji.isEmpty
          ? '$who reacted to $quoted'
          : '$who reacted $emoji to $quoted';
      final lines = await _reactionLines(chatKey, line);
      await showAlutaNotification(
        channel: alutaReactionChannel,
        title: isGroup && groupTitle.isNotEmpty ? groupTitle : who,
        body: lines.length > 1
            ? '$line  (+${lines.length - 1} more)'
            : line,
        lines: lines,
        id: alutaNotifId('react', chatKey),
        payload: {
          'kind': 'reaction',
          'friend_id': senderId,
          'sender_name': who,
          if (isGroup) 'conversation_id': convId,
          if (isGroup) 'group_title': groupTitle,
          'message_id': messageId,
        },
        personKey: chatKey,
        personName: isGroup && groupTitle.isNotEmpty ? groupTitle : who,
        silent: true,
      );
    } else if (type == 'heart_opened' && foreground) {
      // App open: the in-app heart pill already shows it — no second banner.
      return;
    } else if (type == 'heart_opened' || type == 'heart_ready') {
      // Secret hearts (server hearts.py): the tender receipt to the sender, or
      // a timed heart that just became openable. Never carries the note.
      final who = mine((data['sender_name'] ?? 'Someone').toString());
      final convId = (data['conversation_id'] ?? '').toString();
      final senderId = (data['sender_id'] ?? '').toString();
      final messageId = (data['message_id'] ?? '').toString();
      if (foreground &&
          ActiveChat.instance.suppresses(senderId: senderId, convId: convId)) {
        return; // that chat is open — the bubble shows it
      }
      await showMessageNotification(
        title: who,
        body: type == 'heart_opened'
            ? 'opened your secret heart 💗'
            : '💌 Your secret heart is ready to open',
        senderId: senderId.isEmpty ? null : senderId,
        senderName: who,
        messageId: messageId.isEmpty ? null : messageId,
        // Set only for GROUP hearts (server), so a tap opens the right thread.
        conversationId: convId.isEmpty ? null : convId,
      );
    } else if (type == 'call_end' ||
        type == 'call_cancel' ||
        type == 'call_decline' ||
        type == 'call_busy') {
      // The caller hung up / the call ended: stop the ringing notification on a
      // killed callee's phone so it doesn't keep ringing.
      await cancelCallNotification();
    } else if (data['sender_name'] == null && data['title'] != null) {
      // Our Space / capsule / dedication pushes: the server writes the whole
      // title + line (with the registered name inside) — show THOSE, in my
      // names, instead of a generic "New message".
      await showMessageNotification(
        title: mine(data['title'].toString()),
        body: mine((data['body'] ?? '').toString()),
        // One place per kind and person: a capsule doesn't replace a bond ask.
        id: alutaNotifId('news', '$type:${data['from_id'] ?? ''}'),
        ownSlot: true,
        // Our Space alerts hush during quiet hours, like the rest.
        hushable: true,
      );
    } else if ((data['msg_kind'] ?? data['message_type']) == 'live') {
      // A Listen Together log: the invite banner becomes "You missed…" (or
      // just goes, once you've listened).
      final sender = mine((data['sender_name'] ?? 'Someone').toString());
      final senderId = (data['sender_id'] ?? '').toString();
      final body = (data['body'] ?? '').toString();
      final missed = body.contains('Missed');
      final slot = alutaNotifId('live', senderId);
      if (!missed) {
        await cancelAlutaNotification(slot);
        return;
      }
      await showAlutaNotification(
        channel: alutaListenChannel,
        title: "🎧 You missed $sender's Listen Together",
        body: 'Tap to say hi — or start one together',
        id: slot,
        payload: {'kind': 'live_missed', 'friend_id': senderId,
            'sender_name': sender},
        personKey: senderId.isEmpty ? null : 's$senderId',
        personName: sender,
        silent: true,
      );
    } else {
      final sender = mine((data['sender_name'] ?? 'New message').toString());
      final body = (data['body'] ?? '').toString();
      final senderId = (data['sender_id'] ?? '').toString();
      final convId = (data['conversation_id'] ?? '').toString();
      final groupTitle = (data['group_title'] ?? '').toString();
      final messageId = (data['message_id'] ?? '').toString();
      final isGroup = convId.isNotEmpty;
      // The push reached this phone = the message is delivered: the sender's
      // tick turns grey-double now, even with Aluta closed (like WhatsApp).
      // Closed app: the background isolate ends with this handler, so the
      // tick request is awaited (briefly) after the banner shows.
      Future<void>? delivered;
      if (!isGroup) {
        final id = int.tryParse(messageId);
        if (id != null) delivered = ApiService().markMessageAsDelivered(id);
      }
      // A personal @-mention gets through a muted group (banner + alert).
      final mentionMe = (data['type'] == 'mention' ||
              data['mentioned'] == '1') &&
          data['mention_all'] != '1';
      // If the app is in the foreground AND the user is already reading this
      // exact conversation, don't pop a redundant banner for it — they were
      // notified in-app the instant it arrived. All other chats still notify.
      if (foreground &&
          ActiveChat.instance.suppresses(senderId: senderId, convId: convId)) {
        return;
      }
      // App open → Aluta's own reply banner (keeps your draft, same send
      // button as the chat, voice notes) instead of Android's.
      final inApp = ReplyBanner.onIncoming;
      if (foreground &&
          inApp != null &&
          inApp(
          title: isGroup && groupTitle.isNotEmpty ? groupTitle : sender,
          body: isGroup
              ? '$sender: ${body.isEmpty ? 'Sent a message' : body}'
              : (body.isEmpty ? 'Sent you a message' : body),
          senderId: senderId.isEmpty ? null : senderId,
          conversationId: convId.isEmpty ? null : convId,
          groupTitle: groupTitle.isEmpty ? null : groupTitle,
          messageId: messageId.isEmpty ? null : messageId,
          mention: mentionMe,
          )) {
        return;
      }
      // For a group message show the group name as the title and "Sender: text"
      // as the body; a tap opens the GROUP thread (via conversation_id) instead
      // of a DM with the sender.
      // An @-mention reads "Juma mentioned you: <text>" so it stands out from
      // ordinary group chatter (server sends type "mention" + the preview).
      final mentioned = type == 'mention' || data['mentioned'] == '1';
      final everyone = data['mention_all'] == '1';
      await showMessageNotification(
        title: isGroup && groupTitle.isNotEmpty ? groupTitle : sender,
        body: mentioned
            ? '$sender ${everyone ? 'mentioned everyone' : 'mentioned you'}'
                '${body.isEmpty ? '' : ': $body'}'
            : isGroup
                ? '$sender: ${body.isEmpty ? 'Sent a message' : body}'
                : (body.isEmpty ? 'Sent you a message' : body),
        senderId: senderId.isEmpty ? null : senderId,
        senderName: sender,
        conversationId: convId.isEmpty ? null : convId,
        groupTitle: groupTitle.isEmpty ? null : groupTitle,
        messageId: messageId.isEmpty ? null : messageId,
        // Someone @-mentioned ME → it gets through even a muted group
        // (an @all doesn't).
        bypassMute: mentioned && !everyone,
        // Sent while I sleep (after our good night) → no sound.
        quiet: data['quiet'] == '1',
      );
      if (delivered != null) {
        await delivered.timeout(const Duration(seconds: 8), onTimeout: () {});
      }
    }
  } catch (_) {/* best-effort */}
}

class FcmService {
  FcmService._();
  static final FcmService instance = FcmService._();

  bool _inited = false;

  /// A tap on a notification Android showed by itself (a push that carried
  /// its own notification, e.g. "Aluta 1.0.35 is ready"): its data, for Home
  /// to act on and then clear.
  final ValueNotifier<Map<String, dynamic>?> pushTapped =
      ValueNotifier<Map<String, dynamic>?>(null);

  /// Completed by main once Firebase is set up, or has failed to be.
  final Completer<void> firebaseSettled = Completer<void>();

  /// Request permission + wire the foreground / tap / token-refresh handlers.
  /// Safe to call more than once. Firebase must already be initialised (main).
  Future<void> init() async {
    if (_inited || !fcmSupported) return;
    _inited = true;
    try {
      final fm = FirebaseMessaging.instance;
      await fm.requestPermission(alert: true, badge: true, sound: true);
      // Foreground: Android doesn't auto-display data messages while the app is
      // open, so show our own local notification. The service is an app-lifetime
      // singleton, so these listeners live for the whole run — no need to keep /
      // cancel the subscriptions.
      FirebaseMessaging.onMessage.listen((m) {
        handleFcmData(m.data, foreground: true);
      });
      // Tapped while Aluta was in the background, or it opened Aluta.
      FirebaseMessaging.onMessageOpenedApp.listen((m) {
        pushTapped.value = Map<String, dynamic>.from(m.data);
      });
      // Not awaited: start-up never waits on Firebase for this.
      fm.getInitialMessage().then((first) {
        if (first != null) {
          pushTapped.value = Map<String, dynamic>.from(first.data);
        }
      }).catchError((_) {});
      // Rotated token → re-register with the backend.
      fm.onTokenRefresh.listen((t) {
        if (t.isNotEmpty) ApiService().saveDeviceToken(t);
      });
    } catch (_) {/* best-effort */}
  }

  /// Fetch the current token and register it server-side. Call after login /
  /// whenever the authenticated home mounts. Best-effort.
  Future<void> registerToken() async {
    if (!fcmSupported) return;
    try {
      // Called as early as the opening screen: wait until main has set up
      // Firebase (or given up on it), so init never runs too soon.
      await firebaseSettled.future.timeout(const Duration(seconds: 20));
      await init();
      final token = await FirebaseMessaging.instance.getToken();
      if (token != null && token.isNotEmpty) {
        await ApiService().saveDeviceToken(token);
      }
    } catch (_) {/* best-effort */}
  }

  /// Unregister this device's token (on logout) so it stops receiving the
  /// account's pushes. Best-effort.
  Future<void> unregisterToken() async {
    if (!fcmSupported) return;
    try {
      final token = await FirebaseMessaging.instance.getToken();
      if (token != null && token.isNotEmpty) {
        await ApiService().deleteDeviceToken(token);
      }
    } catch (_) {/* best-effort */}
  }
}
