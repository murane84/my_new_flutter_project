import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:flutter/physics.dart' show SpringSimulation, SpringDescription;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;

import '../services/upload_pace.dart';
import '../utils/real_upload.dart' show realUploadProgress;
import '../services/fcm_service.dart' show ActiveChat;
import '../services/bond_live.dart';
import '../services/install_id.dart';
import '../services/notif_service.dart'
    show
        cancelConversationNotifications,
        pendingListenTogether,
        pendingListenTitle,
        pendingVoiceReply;
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, compute, kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show RendererBinding;
import 'package:pasteboard/pasteboard.dart';
import 'package:image/image.dart' as img;
// Hide intl's TextDirection so the unprefixed name resolves to dart:ui's
// (needed by the ShapeBorder overrides below).
import 'package:intl/intl.dart' hide TextDirection;
import 'package:emoji_picker_flutter/emoji_picker_flutter.dart';
import 'package:video_player/video_player.dart';
import '../widgets/arrive_in.dart';
import '../widgets/avatar_flight.dart' show PanelFlight;
import '../widgets/quick_double_tap.dart';
import '../widgets/glimpse_video.dart';
import '../widgets/spin_clock.dart';
import '../widgets/animated_reaction.dart';
import '../widgets/heart_burst.dart';
import 'package:video_compress/video_compress.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:file_picker/file_picker.dart';
import 'api_service.dart';
import 'chat/song_cache.dart';
import '../widgets/jump_rings.dart';
import '../services/song_library.dart';
import '../services/account_prefs.dart';
import '../services/metadata_overrides.dart' as track_meta;
import 'token_helper.dart';
import 'websocket_manager.dart';
import '../utils/toast_helper.dart';
import '../utils/smooth_wheel.dart';
import '../utils/connection_status.dart';
import '../utils/time_utils.dart';
import '../utils/file_bytes.dart';
import '../utils/marquee_text.dart';
import '../utils/prefs_now.dart';
import '../utils/quiet_save.dart';
import 'live_session_screen.dart';
import '../services/live_session_service.dart'
    show activeLiveSession, LiveTrack, LiveSessionController;
import '../services/live_rooms_registry.dart';
import '../services/group_meta.dart';
import '../utils/on_accent.dart';
import 'gif_picker.dart';
import '../services/call_service.dart';
import '../services/online_watch.dart';
import '../services/quick_status.dart';
import '../services/chat_cache_store.dart';
import '../services/live_inbox.dart';
import '../services/now_playing_presence.dart';
import '../widgets/listen_presence_gate.dart';
import '../widgets/net_gate.dart';
import '../services/gallery_autosave.dart';
import '../services/contact_names.dart';
import '../services/web_paste.dart' as webpaste;
import '../utils/net_image.dart';
import '../widgets/calm_gif.dart';
import '../utils/chat_background.dart';
import '../utils/bubble_theme.dart';
import '../utils/romantic_pattern.dart';
import '../services/media_backup.dart';
import '../services/media_store.dart';
import 'package:coin_core/coin_core.dart' show ParsedMessage;

import '../services/our_wallet_service.dart';
import '../services/wallet_forward.dart';
import 'our_wallet_screen.dart';
import 'package:photo_manager/photo_manager.dart';
import '../widgets/chat_wallpaper_sheet.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'user_profile_sheet.dart';
import 'home_page.dart'
    show
        playlistNotifier,
        playbackBus,
        WebSongDrag,
        HomePage,
        playLoadedSongByTitle,
        loadedPathForTitle;
import '../state/playback_state.dart' show providerContainer, nowPlayingProvider;
import 'relationship_space_page.dart' show spaceEventBus;
import 'dart:io';
import 'package:image_picker/image_picker.dart';
import 'package:record/record.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import '../utils/net.dart' as http;
import 'web_fs/blob_url.dart' show downloadBytes, openBytesInTab;
import '../utils/voice_rec.dart';
import '../e2ee/seal_ingress.dart' show SealIngress;
import '../e2ee/seal_handover.dart' show SealHandover;
import 'bring_messages.dart' show BringMessagesScreen;
import '../e2ee/seal_messenger.dart' show SealPeerAway;
import '../e2ee/seal_media.dart';
import '../e2ee/seal_verify.dart';
import '../utils/seal_notes_pref.dart';
import '../e2ee/seal_space.dart' show SealSpace, SealSpaceNotReady;
import '../e2ee/seal_polls.dart';
import '../e2ee/seal_reacts.dart';
import '../e2ee/seal_scope.dart' show SealScope;
import 'verify_encryption_screen.dart';
import 'package:share_plus/share_plus.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_linkify/flutter_linkify.dart';
import 'chat/formatted_text.dart';
import 'chat/heart_message.dart';
import '../widgets/aluta_watermark.dart';
import '../widgets/aluta_doodle_wallpaper.dart';
import 'chat/conversation_media.dart';
import '../services/keystroke_sounds.dart';
import '../services/upload_manager.dart';
import '../services/heart_lock.dart';
import '../services/download_manager.dart';
import '../main.dart' show scaffoldMessengerKey;
import 'package:float_column/float_column.dart';
import 'package:linkify/linkify.dart' show linkify;
import 'package:geolocator/geolocator.dart';
import 'package:geocoding/geocoding.dart' as geocoding;
import 'package:open_filex/open_filex.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import '../utils/app_config.dart';
import '../utils/loose_url_linkifier.dart';
import '../services/app_busy.dart';
import '../services/block_list.dart';
import '../services/track_title.dart'
    show
        splitTitleArtist,
        cleanTrackName,
        cleanDisplayName,
        displayLabelForPath,
        displayTitleForPath,
        displayArtistForPath,
        sharedTrackNames;
import '../services/song_names.dart';
import '../services/track_memory.dart';
import '../services/drafts.dart';
import '../services/song_insights.dart' show SongInsights, SongFeel;
import '../services/plan_limits.dart';
import '../services/personal_days.dart';
import '../utils/image_compress.dart';
import '../widgets/photo_editor.dart';
import '../widgets/album_composer.dart';
import '../services/cover_art.dart';
import '../widgets/song_art.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../utils/keyboard.dart';
import 'stories/quick_status_sheet.dart';
import '../services/aluta_mood.dart';
import '../services/moment_prefs.dart';
import '../data/glow_cards.dart';
import 'chat/attach_sheet.dart';
import 'chat/contact_picker_sheet.dart';
import 'stories/camera_capture.dart';
import 'stories/story_models.dart';
import 'stories/story_viewer.dart';
import '../widgets/genie_menu.dart';
import '../widgets/person_avatar.dart';
import '../widgets/playing_bars.dart';
import '../widgets/photo_viewer.dart';
import '../widgets/aluta_composer_field.dart';
import '../widgets/pixel_snap.dart';
import '../utils/readable.dart';
import '../widgets/pill_search.dart';
import '../services/haptics.dart';
import '../widgets/edge_scroll_row.dart';
import '../widgets/slide_track.dart';
import '../utils/motion.dart';
import '../utils/radii.dart';
import '../widgets/skeleton.dart';
import '../utils/emoji_field.dart'
    show
        emojiFloats,
        toggleComposerEmoji,
        emojiStartTab,
        emojiStartTabRefresh;
import '../widgets/emoji_colon_suggest.dart';
import '../widgets/keyboard_swap_panel.dart';
import '../widgets/book_tick.dart';
import '../utils/adaptive_sheet.dart';
import '../utils/depth.dart';
import '../utils/glass.dart';
import '../widgets/list_edge_fade.dart';

// Split out for maintainability (Dart parts — same library, shared
// imports & privacy, zero behaviour change):
part 'chat/chat_bubble_parts.dart';   // wallpaper, action tile, bubble
                                       // border, voice note, swipe-to-reply
part 'chat/chat_composer_parts.dart';  // recording bar, edit + offline banners
part 'chat/chat_page_helpers_1.dart'; // _ChatPageState helpers (30 methods)
part 'chat/chat_page_helpers_2.dart'; // _ChatPageState helpers (38 methods)
part 'chat/chat_page_helpers_3.dart'; // _ChatPageState helpers (42 methods)
part 'chat/mention_overlay.dart';     // @-mentions picker (group chats)
part 'chat/heart_composer.dart';      // secret-heart tray + receipts
part 'chat/chat_unread.dart';         // "N new messages" divider + last-seen
part 'chat/chat_search.dart';         // in-chat search pill + hit stepping
part 'chat/chat_mentions_seen.dart';  // "@" stepper + DM seen avatar
part 'chat/chat_polls_admin.dart';    // group admins + polls
part 'chat/chat_rituals.dart';        // good night + on this day
part 'chat/chat_morning.dart';
part 'chat/chat_voice_hello.dart';    // 5-second voice hello 🎙️        // deliver at their morning 🌅
part 'chat/chat_music_moments.dart';  // song reactions, dedications, voice-over-music
part 'chat/chat_song_memories.dart';  // day songs, keepsakes, song beds, heartbeat seen
part 'chat/chat_bond_live.dart';      // here together, hold to feel, dates, quiet sends

// ─── Timestamp helpers ───────────────────────────────────────────────────────

String _timeOnly(String iso) => localTimeOnly(iso);

/// Returns the date label for a separator.
/// Uses CALENDAR day comparison (not 24-hour duration) so "Today" correctly
/// flips to "Yesterday" at midnight, not 24 hours later.
String _dateSeparator(String iso) {
  final dt = parseServerTime(iso);
  final now = DateTime.now();
  // Strip to date-only for accurate calendar comparison
  final today = DateTime(now.year, now.month, now.day);
  final msgDay = DateTime(dt.year, dt.month, dt.day);
  final daysDiff = today.difference(msgDay).inDays;

  if (daysDiff == 0) return 'Today';
  if (daysDiff == 1) return 'Yesterday';
  if (daysDiff < 7) return DateFormat('EEEE').format(dt);       // Monday
  if (dt.year == now.year) return DateFormat('MMMM d').format(dt); // June 3
  return DateFormat('MMMM d, y').format(dt);                    // June 3, 2025
}

bool _sameDay(String a, String b) {
  final da = parseServerTime(a);
  final db = parseServerTime(b);
  return da.year == db.year && da.month == db.month && da.day == db.day;
}

/// Only fraction glyphs (½ ⅓ ¾ …), e.g. "⅓" — drawn a little smaller than
/// emoji when sent on their own.
bool _isFractionOnly(String text) {
  final s = text.trim().replaceAll(' ', '');
  return s.isNotEmpty && RegExp(r'^[\u00BC-\u00BE\u2150-\u215E\u2189]+$').hasMatch(s);
}

/// Detects messages that contain only emoji characters (no letters/numbers).
bool _isEmojiOnly(String text) {
  final s = text.trim().replaceAll(' ', '');
  if (s.isEmpty || s.length > 12) return false; // cap at ~3 emoji
  // If any ASCII letter/number/punctuation exists, it's not emoji-only
  if (RegExp(r'[a-zA-Z0-9!@#$%&*()_+=\-\[\]{};:,.<>?/\\|`~^]').hasMatch(s)) {
    return false;
  }
  return true;
}

// Chat photos use the app-wide upload rule (utils/image_compress.dart).
Uint8List _compressChatImage(Uint8List input) => compressPhotoForUpload(input);

/// How a photo's preview ended: sent, skipped (batch: on to the next one) or
/// stopped (cancelled — in a batch, the rest aren't sent).
enum _PhotoOutcome { sent, skipped, stopped }

// ─── ChatPage ────────────────────────────────────────────────────────────────

class ChatPage extends StatefulWidget {
  static const routeName = '/chat';
  final int friendId;
  final String friendName;
  final String friendAvatar;
  final Color textColor;
  final bool showAppBar;
  final Function(bool, String?)? onFriendOnlineStatusChanged;
  /// The friend's last song (when offline and they let me see it), or null.
  final void Function(Map<String, dynamic>? track)? onFriendLastTrack;
  /// Their clock as a UTC offset in minutes (null = unknown / private).
  final void Function(int? tzOffsetMin)? onFriendTz;

  // ── Group mode ──────────────────────────────────────────────────────────
  // When [conversationId] is set and [isGroup] is true this same screen runs as
  // a GROUP chat: fetch/send/read via the /conversations endpoints, route WS by
  // conversation_id, and show sender labels + avatars. DMs leave these
  // null/false and behave exactly as before.
  final int? conversationId;
  final bool isGroup;
  final String groupTitle;
  final String groupAvatar;
  final int memberCount;

  // ── Share-into-Aluta ──────────────────────────────────────────────────────
  // Local image paths shared in from another app (e.g. a screenshot). When set,
  // the chat opens straight into the image preview/caption flow for each one.
  // [onShareConsumed] fires once they've been handed off, so the host can drop
  // them and never re-send on a later rebuild.
  final List<String>? initialSharePaths;
  final VoidCallback? onShareConsumed;
  // When set (opened from a message notification), scroll to + highlight this
  // message once the thread has loaded.
  final String? initialJumpMessageId;
  // "Reply privately" from a group: opens this DM with that group message
  // already in the reply bar (it's quoted when the reply is sent).
  final Map<String, dynamic>? initialReplyTo;

  const ChatPage({
    super.key,
    this.friendId = 0,
    required this.friendName,
    this.friendAvatar = '',
    required this.textColor,
    this.showAppBar = true,
    this.onFriendOnlineStatusChanged,
    this.onFriendLastTrack,
    this.onFriendTz,
    this.conversationId,
    this.isGroup = false,
    this.groupTitle = '',
    this.groupAvatar = '',
    this.memberCount = 0,
    this.initialSharePaths,
    this.onShareConsumed,
    this.initialJumpMessageId,
    this.initialReplyTo,
  });

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  // Runs of call bubbles the user unfolded (keyed by the run's newest id).
  final Set<String> _openCallRuns = {};
  // Wide screens: the photo editor shown over this chat pane only (the list
  // and the music player stay in reach) — and how it ends.
  Widget? _photoEditor;
  Completer<Map<String, dynamic>?>? _photoEditorDone;
  FocusNode? _focusBeforeEditor; // given back when the pane editor closes
  // True when this screen is showing a GROUP conversation (vs a 1:1 DM).
  bool get _isGroup => widget.isGroup && widget.conversationId != null;
  int get _cid => widget.conversationId ?? 0;

  // Key the backend uses to skip a redundant push for the chat on screen.
  String get _activeConvKey => _isGroup ? 'grp:$_cid' : 'dm:${widget.friendId}';

  void _sendActivePresence(bool active) {
    try {
      _ws.sendEvent(
          {'type': 'active_conv', 'conv': active ? _activeConvKey : null});
    } catch (_) {}
  }

  // Per-conversation wallpaper key: 'd<friendId>' for a DM, 'g<cid>' for a group.
  String get _convKey => _isGroup
      ? chatConvKey(conversationId: _cid)
      : chatConvKey(friendId: widget.friendId);

  String? _myId;
  bool _isLoading = true;
  bool _isFriendOnline = false;
  String _lastSeen = '';
  String _friendPhone = '';
  String _friendAvatar = '';
  String _myName = '';
  Timer? _draftTimer;
  String? _myAvatar;

  /// The name to show for this friend in live-session labels (banner / pill /
  /// now-playing), resolved the SAME way as the friend list: if their number is
  /// saved in the user's phone book, use that saved name; otherwise fall back to
  /// the display name we were opened with. Keeps the "streaming to …" label
  /// consistent with everything else the user sees for this contact.
  String get _livePeerLabel =>
      ContactNames.instance.nameFor(_friendPhone) ?? widget.friendName;
  // In-thread presence: avatar-anchored dots (typing) or a mic (recording),
  // no names. DM tracks the friend; groups track each member.
  /// The composer's emptiness the last time the chat was rebuilt for it.
  bool _composerWasEmpty = true;
  bool _friendTyping = false;
  String _friendPresenceKind = 'typing'; // 'typing' | 'recording'
  Timer? _dmTypingTimer;
  // Choreography between an incoming message and the typing indicator: when a
  // message lands we hand the indicator's spot to the bubble, and if the friend
  // keeps typing the indicator rises back BELOW it a beat later.
  DateTime? _lastRxAt;
  Timer? _typingReshowTimer;
  final Map<int, ({String avatar, String kind})> _groupTypers = {};
  final Map<int, Timer> _groupTyperTimers = {};
  Timer? _recordPresenceTimer;
  bool get _showTyping =>
      _friendTyping || (_isGroup && _groupTypers.isNotEmpty);

  // Emit my presence (typing / recording) to the thread's peers. Groups also
  // carry my avatar so the indicator can show who it is without a name.
  void _sendPresence(String kind) {
    try {
      if (_isGroup) {
        _ws.sendEvent({
          'type': 'typing',
          'conv': _cid,
          'kind': kind,
          'avatar': _myAvatar ?? '',
        });
      } else {
        _ws.sendEvent({'type': 'typing', 'to': widget.friendId, 'kind': kind});
      }
    } catch (_) {}
  }

  // Drop whoever just sent a message from the "typing" state (pure mutation —
  // call inside a setState) so their indicator fades out as the bubble arrives.
  void _clearTypist(String? senderId) {
    if (_isGroup) {
      final tid = int.tryParse(senderId ?? '');
      if (tid != null && _groupTypers.remove(tid) != null) {
        _groupTyperTimers[tid]?.cancel();
        _groupTyperTimers.remove(tid);
      }
    } else {
      _friendTyping = false;
      _dmTypingTimer?.cancel();
    }
  }

  // Show the DM typing indicator — but if it arrives right on the heels of an
  // incoming message, wait a beat so it rises below the new bubble instead of
  // flashing in lock-step with it.
  void _showDmTyping(String kind) {
    void apply() {
      if (!mounted) return;
      // Still typing (each keystroke sends one): only the 5 s clock is
      // renewed — the whole chat isn't rebuilt for every key they press.
      if (!(_friendTyping && _friendPresenceKind == kind)) {
        setState(() {
          _friendTyping = true;
          _friendPresenceKind = kind;
        });
      }
      _dmTypingTimer?.cancel();
      _dmTypingTimer = Timer(const Duration(seconds: 5), () {
        if (mounted) setState(() => _friendTyping = false);
      });
    }

    final since = _lastRxAt == null
        ? const Duration(hours: 1)
        : DateTime.now().difference(_lastRxAt!);
    _typingReshowTimer?.cancel();
    if (!_friendTyping && since < const Duration(milliseconds: 400)) {
      _typingReshowTimer = Timer(const Duration(milliseconds: 280), apply);
    } else {
      apply();
    }
  }

  // One-shot fade+rise for a freshly-arrived bubble, so it eases into the spot
  // the typing indicator just vacated rather than snapping in.
  // Kept here, not on the message: a message is saved to the phone, and a
  // flag saved mid-rise made that bubble rise again on every opening.
  final Map<String, int> _rising = {}; // id → its delay in a burst
  final Set<String> _risen = {};

  Widget _animateInWrap(Map<String, dynamic> msg, Widget child) {
    final id = msg['id'].toString();
    final delay = _rising[id];
    // Once a bubble has risen in it keeps the same wrapper (settled), so the
    // bubble inside — a photo, a voice note playing — isn't built again from
    // nothing when the rise ends (that flashed it).
    if (delay == null && !_risen.contains(id)) return child;
    // The next photo of an album joining its grid: the grid is already on
    // screen, so it mustn't fade in from nothing again.
    if (_albumOf(msg) != null) return child;
    return ArriveIn(
      key: ValueKey('in-$id'),
      play: delay != null,
      delay: Duration(milliseconds: delay ?? 0),
      child: child,
    );
  }

  // Bubbles that land together (a burst) come one after another, 70 ms
  // apart, instead of all at once.
  DateTime? _lastArrive;
  int _arriveRun = 0;
  int _nextArriveDelay() {
    final now = DateTime.now();
    final last = _lastArrive;
    _lastArrive = now;
    _arriveRun = (last != null &&
            now.difference(last) < const Duration(milliseconds: 300))
        ? (_arriveRun + 1).clamp(0, 4)
        : 0;
    return _arriveRun * 70;
  }

  String get _draftKey => 'draft_$_convKey';

  // Restore the unsent draft for this conversation (survives leaving the chat
  // or the app, and app updates) — the words, and the message being replied
  // to. Only fills an empty composer so it never clobbers live typing.
  Future<void> _loadDraft() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final d = prefs.getString(_draftKey) ?? '';
      final r = prefs.getString('${_draftKey}_reply');
      if (!mounted) return;
      var changed = false;
      if (d.isNotEmpty && _ctrl.text.isEmpty) {
        _ctrl.text = d;
        _ctrl.selection = TextSelection.collapsed(offset: d.length);
        changed = true;
      }
      if (r != null && r.isNotEmpty && _replyTo == null) {
        final m = jsonDecode(r);
        if (m is Map) {
          _replyTo = Map<String, dynamic>.from(m);
          changed = true;
        }
      }
      if (changed) setState(() {});
    } catch (_) {}
  }

  Future<void> _saveDraft() async {
    // Read everything BEFORE any await: this also runs from dispose(), after
    // which the controller is gone.
    final t = _ctrl.text;
    final reply = _replyTo;
    String? replyJson;
    if (reply != null) {
      // Only the plain fields (what the reply bar and the quote show).
      final plain = <String, dynamic>{
        for (final e in reply.entries)
          if (e.value == null ||
              e.value is String ||
              e.value is num ||
              e.value is bool)
            e.key: e.value,
      };
      try {
        replyJson = jsonEncode(plain);
      } catch (_) {}
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      // Every save rewrites the whole settings file (on Windows, all of it)
      // — so only what actually changed is written.
      final newText = t.trim().isEmpty ? null : t;
      final textChanged = prefs.getString(_draftKey) != newText;
      final replyChanged = prefs.getString('${_draftKey}_reply') != replyJson;
      if (!textChanged && !replyChanged) return;
      if (textChanged) {
        if (newText == null) {
          await prefs.remove(_draftKey);
        } else {
          await prefs.setString(_draftKey, newText);
        }
      }
      if (replyChanged) {
        if (replyJson == null) {
          await prefs.remove('${_draftKey}_reply');
        } else {
          await prefs.setString('${_draftKey}_reply', replyJson);
        }
      }
      Drafts.changed(); // the Circle tile shows / drops "Draft:"
    } catch (_) {}
  }

  List<Map<String, dynamic>> _messages = [];
  Timer? _saveTimer; // a chat save waiting to gather a burst (see _saveMessagesCache)

  // reply
  Map<String, dynamic>? _replyTo;

  // Inline "add a caption" bar for a pasted/attached file. While a
  // request is pending, the composer is replaced by a compact caption
  // panel docked in the chat view (not a full-screen modal), so it stays
  // within the conversation and never covers the mini player.
  String? _captionFileName;
  // What the caption bar is for: a file (default) or a video, and an optional
  // "Video 2 of 3" line.
  IconData _captionIcon = Icons.insert_drive_file_rounded;
  String? _captionNote;
  // A video waiting for its caption: its first frame and "0:24 · 3.2 MB"
  // (a recorded clip's file name means nothing to anyone).
  Uint8List? _captionThumb;
  String? _captionMeta;
  TextEditingController? _captionCtrl;
  Completer<String?>? _captionCompleter;

  // Outbox for optimistic sends: tempId -> a closure that (re)attempts the
  // send. Kept until the send succeeds so a failed bubble can retry.
  final Map<String, Future<void> Function()> _outbox = {};
  // Location cards opening the maps app right now (their pin spins).
  final Set<String> _mapOpening = {};

  // Attachment keys (media_url) that have been saved to THIS device, so a file
  // bubble can show a "downloaded" icon instead of the fresh download arrow.
  // Persisted across restarts in SharedPreferences.
  final Set<String> _savedMediaKeys = <String>{};

  // edit-in-place: the message currently being edited, plus any reply-quote
  // prefix to preserve when saving.
  Map<String, dynamic>? _editing;
  String _editQuotePrefix = '';

  // Per-message keys + highlight id, used to scroll to a quoted original.
  final Map<String, GlobalKey> _msgKeys = {};
  // Albums worked out during this frame (one bubble asks several times:
  // its grid, its book, its "seen"); cleared after the frame is drawn so a
  // change (a photo arriving or deleted) is seen on the next one.
  Map<Map<String, dynamic>, List<Map<String, dynamic>>?>? _albumMemo;
  String? _highlightedId;
  // Jump-to-message: bumped on every jump → the found bubble emits outward
  // rings in its own shape and colour; the sequence id lets a newer jump
  // cancel an older one.
  int _ringPulse = 0;
  int _flashSeq = 0;
  // A small floating pill over the thread: "↩ Back to reply" after jumping
  // to a quoted original, or "👀 Neema is showing you a message · See".
  ({String label, IconData icon, VoidCallback onTap})? _pill;
  Timer? _pillTimer;
  DateTime? _lastPulseSent;
  // "Back to reply" bookkeeping: where the FIRST jump of a chain started
  // (chained quote → quote jumps still lead back there), and the last jump
  // target + time so a double tap on the same quote doesn't re-jump.
  String? _jumpOrigin;
  // Heart songs already being saved to this device (one fetch per heart).
  final Set<String> _heartSongPrefetched = {};

  /// A heart carrying a SONG is saved into this device's private song cache
  /// as soon as the heart appears — before it's even opened — so it still
  /// plays later on, even once the server has let the file go (and even when
  /// the sender kept it view-only: this copy lives only inside Aluta, never
  /// in the gallery / Files). A heart meant for someone else is skipped.
  void _prefetchHeartSong(Map<String, dynamic> msg, bool isMe) {
    if (kIsWeb) return;
    final id = msg['id']?.toString() ?? '';
    if (id.isEmpty || id.startsWith('tmp-')) return;
    final rel = (msg['media_url'] as String?) ?? '';
    final mime = (msg['media_mime'] as String?)?.toLowerCase() ?? '';
    final name = (msg['media_name'] as String?) ?? '';
    if (rel.isEmpty || !mime.startsWith('audio/')) return;
    if (name.startsWith('heart_voice')) return; // a voice clip, not a song
    if (!isMe && _heartLockedForMe(msg)) return;
    if (!_heartSongPrefetched.add(id)) return;
    final aid = SongCache.assetId(rel);
    if (aid == null) return;
    final url = fullMediaUrl(rel);
    () async {
      try {
        final have = await SongCache.cachedPath(aid, filename: name, mime: mime);
        if (have != null) return;
        await SongCache.ensureCached(aid, url, mediaAuthHeaders(url),
            filename: name, mime: mime);
      } catch (_) {}
    }();
  }

  // DM lines held for the friend's morning (chat/chat_morning.dart).
  List<Map<String, dynamic>> _held = const [];
  // Voice hello: recording one now / the received one to play softly once.
  bool _helloMode = false;
  String? _helloAutoId;
  String? _lastJumpTarget;
  DateTime? _lastJumpAt;

  // Styles *bold* _italic_ etc. live in the composer as you type.
  final _ctrl = FormattingTextController();
  // Smart-list continuation state (bullets / numbers).
  String _lastComposerText = '';
  bool _applyingListEdit = false;
  // ── @-mentions (group tagging) — see chat/mention_overlay.dart ──────────
  List<Map<String, dynamic>> _groupMembers = [];
  String? _mentionQuery;
  int _mentionStart = -1;
  final Set<int> _mentionTicked = {};
  final _scrollCtrl = SmoothWheelController();
  // Dedicated controller so the Listen-together picker's scrollbar can auto-hide
  // (show only while scrolling) instead of sitting over the row icons.
  final _pickerScrollCtrl = ScrollController();
  bool _showEmoji = false;
  bool _emojiBuilt = false; // the emoji panel, once first opened
  final FocusNode _emojiPanelFocus = FocusNode(skipTraversal: true);
  // Compose the next message as a secret heart (message_type 'heart').
  bool _heartMode = false;
  // Secret-heart composer choices (see _buildHeartTray): the mood it's sent
  // with and, for a timed heart, the moment it opens. Reset after each send.
  String _heartMood = 'love';
  DateTime? _heartUnlockAt;
  // What's sealed inside the heart (photo / video clip / voice clip) and, in
  // a group, the one member it's for (null = the whole group).
  _HeartAttach? _heartAttach;
  int? _heartFor;
  String? _heartForName;
  // "Let them save it" — off = the receiver can only view the media.
  bool _heartSave = false;
  // Server ids of hearts I just sent → their bubble plays the seal stamp once.
  final Set<String> _freshHearts = {};
  // My own timed hearts I've peeked at before their moment: id → the sealed
  // note + media fields from the server (this device, this session only).
  final Map<String, Map<String, dynamic>> _sealedPeek = {};
  // Reply-author memory: quote first-line → {id, u(sername), p(hone)} of the
  // quoted message's author, per conversation (see chat_page_helpers_3).
  final Map<String, Map<String, String>> _quoteAuthors = {};
  // Which tab is showing in the emoji panel: 0 = emoji, 1 = GIF stickers.
  int _emojiTab = 0;
  bool _isAtBottom = true;
  bool _hasNewMsg = false;
  // Who wrote while I was scrolled up (newest last) — the "back to latest"
  // pill shows the newest one's face and how many are waiting.
  final List<Map<String, dynamic>> _newWhileUp = <Map<String, dynamic>>[];
  set _newMsgFlag(bool v) {
    _hasNewMsg = v;
    if (!v) _newWhileUp.clear();
  }
  // Scrolled well up (e.g. after jumping to a quoted message) → show the
  // round "back to latest" button.
  bool _farFromBottom = false;
  // ── In-chat search (see chat/chat_search.dart) ─────────────────────────
  bool _searchOpen = false;
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  // The message field (rituals focus it: "keep the streak going").
  final FocusNode _composerFocus = FocusNode();
  // Desktop ":hea" quick emoji strip above the box.
  final _colonKey = GlobalKey<EmojiColonSuggestState>();
  List<String> _searchHits = const [];
  int _searchIdx = 0;
  Timer? _searchDebounce;
  bool _searchDeepLoaded = false;
  // ── "@" stepper + seen avatar (see chat/chat_mentions_seen.dart) ───────
  int? _mentionBase;
  // This visit already opened at the message that tagged me (once only).
  bool _openedAtMention = false;
  // The message whose info sheet is open: its time, for the receipt times.
  String? _infoSentIso;
  // Group settings mirrored from the server (chat/chat_polls_admin.dart).
  bool _adminsOnly = false;
  // Rituals (chat/chat_rituals.dart): already shown/used today.
  bool _gnDoneToday = false;
  bool _memoryDoneToday = false;
  bool _annivToday = false;
  bool _ritualsFlagsLoaded = false;
  bool _bondRitualsRan = false;
  // Song playing when the current voice note started (its caption).
  String? _recordSong;
  // A song from Our Playlist going under the next voice note / inside the
  // good-night heart as a lullaby (chat_song_memories.dart).
  Map<String, dynamic>? _pendingBed;
  Map<String, String>? _songDaysMemo;
  int _songDaysSig = -1;
  final Set<String> _songChipsDone = {};
  // Live bond moments (chat_bond_live.dart).
  DateTime? _partnerHereAt;
  DateTime? _hereSentAt;
  bool _iHolding = false;
  bool _partnerHolding = false;
  Timer? _beatTimer;
  Timer? _partnerHoldEnd;
  Map<String, dynamic>? _sendBedOnce; // next send carries our song
  String? _sendDateOnce; // next send plans a date (YYYY-MM-DD)
  bool _duoBusy = false; // making a duo status
  bool _amAdmin = false;
  final Set<String> _mentionCleared = {};
  List<Map<String, dynamic>>? _mentionCacheOf;
  List<String> _mentionCache = const [];
  List<Map<String, dynamic>>? _seenCacheOf;
  String? _seenCache;
  // 🔒 Where the "end-to-end encrypted" note goes (see _sealNotes).
  List<Map<String, dynamic>>? _sealNotesOf;
  Map<String, bool> _sealNotes = const {};
  // Whether this thread holds sealed photos / voice notes / files (so the
  // note can honestly say media too).
  bool _sealedMediaSeen = false;
  // 🔒 Moments this chat's safety code changed (a friend — or I —
  // reinstalled Aluta or changed devices), shown in the thread.
  List<SealCodeChange> _codeChanges = const [];
  // The last known changes per friend, so a chat reopened in this run paints
  // its notes in the first frame instead of pushing the thread up later.
  // (Keyed me→friend: another account on this computer never sees them.)
  static final Map<String, List<SealCodeChange>> _codeMem = {};
  // The message field has focus → the composer pill shows its brand ring.
  bool _composerFocused = false;
  // ── Unread divider (chat/chat_unread.dart) ─────────────────────────────────
  // The newest message id I'd SEEN (reached the bottom with) last time, the
  // first incoming message after it (the divider goes above it), and how many
  // arrived since. Snapshotted when the chat opens.
  int? _lastSeenAtOpen;
  String? _unreadAnchorId;
  int _unreadCount = 0;
  int _seenSavedId = 0; // last id written (avoids a prefs write per frame)

  Timer? _statusTimer;
  Timer? _pollTimer;

  /// Ozily is off screen (another app, screen off, window minimised): this
  /// chat rests — nobody is looking at it, so nothing is fetched for it and
  /// nothing in it counts as read.
  bool _away = false;
  Timer? _typingTimer;
  Timer? _keepAliveTimer;
  StreamSubscription? _connectivitySub;
  bool _iTyping = false;

  // ── Online / offline session ───────────────────────────────────────
  bool _isUserOffline = false;
  bool _isReconnecting = false;
  DateTime _lastActivityTime = DateTime.now();

  late WebSocketManager _ws;

  // ── Media sharing / voice recording ─────────────────────────────────
  final _recorder = AudioRecorder();
  bool _isRecording = false;
  Timer? _recordTimer;
  int _recordMs = 0;
  // Ticks the recording timer label WITHOUT rebuilding the whole page.
  final ValueNotifier<int> _recordMsVN = ValueNotifier<int>(0);
  String _apiBase = ''; // resolved server base for building attachment URLs

  // The caller's own bonded Our Spaces (active bonds). Keepsake / Dedicate /
  // Add-to-Playlist bring a bubble from ANY chat — a non-bonded friend's DM or
  // a group — into one of THESE, the user's own couple space, for the two of
  // them to react to privately. The destination is the user's bond, never this
  // chat's partner; when this chat IS a bonded partner's DM that space is the
  // natural default in the picker.
  // Seeded from the last load (app-wide) so the bond-only bits — e.g. the
  // keepsake button beside a bubble — are there on the FIRST frame. Loading
  // them late squeezed every bubble a few px a second after opening a chat
  // (the "shake" on landing).
  static List<Map<String, dynamic>> _spacesMemo = const [];
  List<Map<String, dynamic>> _mySpaces = _spacesMemo;
  bool get _canHarmony => _mySpaces.isNotEmpty;
  // This DM is with one of my bonded partners (wallpaper's smart default).
  bool get _bondedHere => !_isGroup && _defaultKeepSpaceId != null;

  // Ambient quick-stars: hidden while reading/scrolling, revealed by a genuine
  // tap for a few seconds, then they gently dissolve. Driven by a notifier so
  // only the little star buttons repaint — not the whole message list.
  final ValueNotifier<bool> _quickStarsOn = ValueNotifier<bool>(false);
  Timer? _starTimer;
  Offset? _starDownPos;

  /// Load the caller's own bonded Our Spaces so the bubble menu can offer to
  /// keep content into one of them from ANY chat. Silent + best-effort: on
  /// failure the Harmony actions simply stay hidden. Runs for DMs AND groups.
  Future<void> _loadMySpaces() async {
    try {
      final spaces = await ApiService().listSpaces();
      final bonds = spaces
          .where((s) => (s['status'] ?? 'active').toString() == 'active')
          .toList();
      _spacesMemo = bonds;
      if (mounted) setState(() => _mySpaces = bonds);
      // Remember whether this DM is with my bonded partner, so its wallpaper
      // (Motif by default) paints right on the first frame next time.
      if (mounted && !_isGroup) {
        noteChatBonded(_convKey, _defaultKeepSpaceId != null);
      }
      _bondRituals();
    } catch (_) {
      // Leave _mySpaces empty — the Harmony actions just won't show.
    }
  }

  /// The bonded space to pre-select, if this DM happens to be with one of my
  /// bonded partners (so keeping from your partner's own chat is one tap).
  int? get _defaultKeepSpaceId {
    if (widget.isGroup || widget.friendId <= 0) return null;
    for (final s in _mySpaces) {
      final members = (s['members'] as List?) ?? const [];
      final hasPartner = members.any(
          (m) => m is Map && (m['id'] as num?)?.toInt() == widget.friendId);
      if (hasPartner) return (s['id'] as num?)?.toInt();
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    // 🔒 My other device sent my messages over: open the locked ones here.
    SealHandover.instance.arrived.addListener(_onHistoryArrived);
    _SongBed.fullUrl = fullMediaUrl;
    HardwareKeyboard.instance.addHandler(_emojiShortcut);
    // 🎤 Voice reply asked for this thread (notification / reply banner) →
    // start recording once the chat is up.
    pendingVoiceReply.addListener(_onPendingVoice);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onPendingVoice());
    // "Listen together" from a "they wanted to listen along" note.
    pendingListenTogether.addListener(_onPendingListen);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onPendingListen());
    // Web: files pasted (Ctrl/Cmd+V) arrive through the browser paste event.
    if (kIsWeb) webpaste.registerClipboardPaste(_onWebPaste);
    // Seed the friend's avatar from the caller (which already knows it, e.g.
    // the friend list / header) so the per-message bubble avatars show the DP
    // immediately; the /status poll may later refresh it.
    _friendAvatar = widget.friendAvatar;
    _replyTo = widget.initialReplyTo;
    WidgetsBinding.instance.addObserver(this);
    _viewerDismissCtrl = AnimationController(
        vsync: this, duration: Motion.standard);
    AppConfig.baseUrl.then((b) {
      if (mounted) setState(() => _apiBase = b);
    });
    _ctrl.addListener(_onTextChanged);
    _loadDraft();
    _scrollCtrl.addListener(_onScroll);
    chatSearchRequest.addListener(_onSearchRequest);
    chatMediaRequest.addListener(_onMediaRequest);
    chatJamRequest.addListener(_onJamRequest);
    chatComposeRequest.addListener(_consumeCompose);
    WidgetsBinding.instance.addPostFrameCallback((_) => _consumeCompose());
    // Mirror the app-wide connection status so this banner never disagrees
    // with the home footer dot / header badge.
    _isUserOffline = !ConnectionStatus.instance.isOnline;
    ConnectionStatus.instance.online.addListener(_onConnStatusChanged);
    _initChat();
    if (!_isGroup) {
      // (Same key as SealIngress.myUid: the int my_user_id.)
      final me = int.tryParse(prefsNow?.getString('my_user_id') ?? '');
      _codeChanges = _codeMem['$me>${widget.friendId}'] ?? const [];
      WidgetsBinding.instance.addPostFrameCallback((_) => _refreshSealCheck());
    } else {
      // 🔒 A group sharing its history: newcomers get the earlier keys this
      // phone holds (a no-op otherwise).
      unawaited(SealSpace.instance.serveHistory(_cid));
    }
    _loadMySpaces();
    _loadRitualFlags();
    _loadSavedMediaKeys();
    KeystrokeSounds.instance.init();
    HeartLock.instance.init();
    UploadManager.instance.rev.addListener(_onUploadsChanged);
    // Attachment downloads live app-wide; repaint bubbles as they progress.
    DownloadManager.instance.init();
    DownloadManager.instance.rev.addListener(_onDownloadsChanged);
    // Phone book (re)loaded → re-render @mentions with my saved names.
    ContactNames.instance.revision.addListener(_onContactNamesChanged);
    // Tell the notifier which conversation is on screen, so a foreground push
    // for THIS chat doesn't pop a redundant banner while the user reads it.
    if (_isGroup) {
      ActiveChat.instance.enterGroup(_cid.toString());
    } else {
      ActiveChat.instance.enterDm(widget.friendId.toString());
    }
    // Opening the chat clears any pending banners for it (you're reading it now).
    _clearItsBanners();

    _statusTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) {
        if (_away) return;
        _checkOnlineStatus();
        // Refresh presence so the backend keeps suppressing this chat's push
        // while it's open (short TTL; leaving lets it expire quickly).
        _sendActivePresence(true);
        // Bonded: "I'm here" for the Here together line.
        _bondHereTick();
      },
    );

    _ws = WebSocketManager(
      userId: '',
      onEventReceived: _handleWsEvent,
      onDisconnected: () => _startPolling(),
    );

    // Group chats show the SENDER's phonebook name when their number is saved
    // on this device. Warm that map silently (no permission prompt) and repaint
    // once it's ready so the header names resolve.
    if (widget.isGroup) {
      ContactNames.instance.ensureLoaded().then((_) {
        if (mounted) setState(() {});
      });
    }

    // If this chat was opened to receive a shared-in image (e.g. a screenshot
    // shared from another app), jump straight into the preview/caption flow.
    final shared = widget.initialSharePaths;
    if (shared != null && shared.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _consumeSharedMedia(shared);
      });
    }
  }

  /// Send each shared-in file (works for both DMs and groups). Images go
  /// through the preview → caption → upload path; videos go straight through the
  /// video upload path (compressing big clips), mirroring the in-chat pickers.
  /// Called once, from initState.
  static const _videoExts = {
    'mp4', 'mov', 'm4v', 'webm', 'mkv', '3gp', 'avi', 'ts'
  };
  Future<void> _consumeSharedMedia(List<String> paths) async {
    // Tell the host to drop these now so a later rebuild can't re-send them.
    widget.onShareConsumed?.call();
    // Same paths as picking them here: photos as one "Photo i of N" batch
    // (editor + caption), videos as one "Video i of N" batch (caption),
    // other files straight away.
    final photos =
        <({Future<Uint8List> Function() load, String name, String mime})>[];
    final videos = <XFile>[];
    for (final p in paths) {
      if (!mounted) return;
      try {
        final file = File(p);
        if (!await file.exists()) continue;
        final name = p.split(Platform.pathSeparator).last;
        final ext =
            name.contains('.') ? name.split('.').last.toLowerCase() : '';
        const imgExts = {'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic'};
        if (_videoExts.contains(ext)) {
          videos.add(XFile(p, name: name.isNotEmpty ? name : 'shared.mp4'));
          continue;
        }
        if (imgExts.contains(ext)) {
          photos.add((
            load: file.readAsBytes,
            name: name.isNotEmpty ? name : 'shared.jpg',
            mime: _mimeForExt(ext),
          ));
          continue;
        }
        final bytes = await file.readAsBytes();
        if (bytes.isEmpty || !mounted) continue;
        // Any other file (pdf, audio, apk, doc, zip …) — send as a document.
        await _uploadAndSend(
          bytes: bytes,
          filename: name.isNotEmpty ? name : 'shared_file',
          mime: _mimeForExt(ext),
          type: 'file',
          ephemeral: bytes.length > 15 * 1024 * 1024,
        );
      } catch (_) {
        /* skip a bad path, continue with the rest */
      }
    }
    if (photos.isNotEmpty) await _sendPhotoBatch(photos);
    if (videos.isNotEmpty && mounted) await _sendVideoBatch(videos);
  }

  void _onConnStatusChanged() {
    if (mounted) {
      setState(() => _isUserOffline = !ConnectionStatus.instance.isOnline);
    }
  }

  @override
  void dispose() {
    SealHandover.instance.arrived.removeListener(_onHistoryArrived);
    // Left the chat with the photo editor open: it goes, unsent.
    _closePhotoEditor(null, rebuild: false);
    if (MentionSelf.onTap == _mentionTap) MentionSelf.onTap = null;
    unawaited(_SongBed.stop(fadeMs: 300)); // a song bed never outlives the chat
    pendingVoiceReply.removeListener(_onPendingVoice);
    pendingListenTogether.removeListener(_onPendingListen);
    _emojiPanelFocus.dispose();
    _emojiYieldTimer?.cancel();
    HardwareKeyboard.instance.removeHandler(_emojiShortcut);
    if (_emojiCard != null) {
      HardwareKeyboard.instance.removeHandler(_emojiCardKeys);
      _emojiCard!.remove();
      _emojiCard = null;
    }
    _pillTimer?.cancel();
    if (_isAtBottom) _markSeenUpToNewest();
    chatSearchRequest.removeListener(_onSearchRequest);
    chatMediaRequest.removeListener(_onMediaRequest);
    chatJamRequest.removeListener(_onJamRequest);
    _browserAnimMade?.dispose(); // never made → nothing to stop
    if (_mediaBrowser != null) {
      // Not mid-teardown: let the host's header button settle next frame.
      WidgetsBinding.instance
          .addPostFrameCallback((_) => chatMediaOpen.value = false);
    }
    chatComposeRequest.removeListener(_consumeCompose);
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _composerFocus.dispose();
    _recordMsVN.dispose();
    WidgetsBinding.instance.removeObserver(this);
    if (kIsWeb) webpaste.unregisterClipboardPaste(_onWebPaste);
    // Release any in-flight caption request so its awaiter unwinds.
    if (_captionCompleter != null && !_captionCompleter!.isCompleted) {
      _captionCompleter!.complete(null);
    }
    ConnectionStatus.instance.online.removeListener(_onConnStatusChanged);
    _statusTimer?.cancel();
    _pollTimer?.cancel();
    _typingTimer?.cancel();
    for (final t in _groupTyperTimers.values) {
      t.cancel();
    }
    _dmTypingTimer?.cancel();
    _typingReshowTimer?.cancel();
    _draftTimer?.cancel();
    _saveDraft();
    _keepAliveTimer?.cancel();
    _connectivitySub?.cancel();
    _recordTimer?.cancel();
    _recordPresenceTimer?.cancel();
    _recorder.dispose();
    _ctrl.dispose();
    _scrollCtrl.dispose();
    _pickerScrollCtrl.dispose();
    _viewerPageCtrl?.dispose();
    _viewerDismissCtrl?.dispose();
    _starTimer?.cancel();
    _quickStarsOn.dispose();
    if (_isGroup) {
      ActiveChat.instance.leaveGroup(_cid.toString());
    } else {
      ActiveChat.instance.leaveDm(widget.friendId.toString());
    }
    _sendActivePresence(false);
    if (_bondedHere) {
      if (_iHolding) _bondPing('touch_end');
      _bondPing('leave');
      BondLive.instance.setTogether(widget.friendId, false);
    }
    _beatTimer?.cancel();
    _partnerHoldEnd?.cancel();
    _ws.close();
    UploadManager.instance.rev.removeListener(_onUploadsChanged);
    DownloadManager.instance.rev.removeListener(_onDownloadsChanged);
    _progressGate?.cancel();
    ContactNames.instance.revision.removeListener(_onContactNamesChanged);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _saveDraft();
      if (_saveTimer != null) _saveMessagesCache(now: true);
    }
    // Here together: away from the app = not here; back = here again.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _holdEnd();
      _bondPing('leave');
      if (!_away) {
        _away = true;
        // Not looking at this chat now → its alerts come through again.
        _sendActivePresence(false);
      }
    } else if (state == AppLifecycleState.resumed) {
      _bondHereTick();
    }
    // Back on screen (a window can be back without having the focus): catch
    // up at once — new messages, ticks, and what's now read.
    if (_away &&
        (state == AppLifecycleState.resumed ||
            state == AppLifecycleState.inactive)) {
      _away = false;
      _clearItsBanners(); // came back by the app's icon, not by the banner
      _sendActivePresence(true);
      _checkOnlineStatus();
      _pollSkips = 29; // the next look fetches even with the socket up
      _poll();
    }
  }

  void _clearItsBanners() {
    if (_isGroup) {
      cancelConversationNotifications(conversationId: _cid.toString());
    } else {
      cancelConversationNotifications(senderId: widget.friendId.toString());
    }
  }

  @override
  void didChangeMetrics() {
    // A rising keyboard normally means the user tapped the composer, so the
    // emoji panel yields. EXCEPT when the panel's own search field ("Search
    // emoji" / "Search GIFs") has focus — closing the panel then bounced the
    // user straight back to the Message box mid-search. (⌨ asked for the
    // keyboard → the panel yields on any tab.)
    final v = View.of(context);
    final inset = v.viewInsets.bottom / v.devicePixelRatio;
    // While the panel is up, follow the keyboard frame by frame (see the
    // panel's height in build), so the two trade places smoothly.
    if (_showEmoji && mounted) setState(() {});
    // Learn this phone's keyboard height: the emoji panel takes exactly
    // that height, so swapping one for the other never moves the composer.
    if (inset > 150 && inset > (_kbHeight ?? 0) + 1) {
      _kbHeight = inset;
      prefsNow?.setDouble(_kKbHeight, inset);
    }
    if (inset > 0 && _showEmoji && _panelYields) {
      if (inset >= _panelFull - 2) {
        // The keyboard now fills the panel's place: hand over.
        _emojiToKeyboard = false;
        setState(() => _showEmoji = false);
      } else {
        // Still rising (the panel shrinks under it — see build). A keyboard
        // shorter than the panel: finish once it has settled.
        _emojiYieldTimer ??= Timer(const Duration(milliseconds: 700), () {
          _emojiYieldTimer = null;
          if (mounted && _showEmoji && _panelYields) {
            _emojiToKeyboard = false;
            setState(() => _showEmoji = false);
          }
        });
      }
    }
  }

  /// The keyboard's height right now, in logical pixels.
  double _keyboardNow(BuildContext context) {
    final v = View.of(context);
    return v.viewInsets.bottom / v.devicePixelRatio;
  }

  // ── Desktop emoji card ────────────────────────────────────────────────
  // On desktop there's no on-screen keyboard to swap with, so the panel
  // pushing the composer up only took room from the chat. Like WhatsApp,
  // 😊 opens a card FLOATING above the composer, growing out of the
  // button: the chat doesn't move, the cursor stays in the Message box (pick,
  // type, pick again), a click outside or Esc closes it, Ctrl/⌘+E toggles.

  OverlayEntry? _emojiCard;
  static final Object _emojiCardGroup = Object();
  final GlobalKey _emojiBtnKey = GlobalKey();

  /// Ctrl/⌘+E in the Message box toggles the desktop emoji card.
  bool _emojiShortcut(KeyEvent e) {
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.keyE) {
      return false;
    }
    final k = HardwareKeyboard.instance;
    if (!(k.isControlPressed || k.isMetaPressed) || k.isShiftPressed) {
      return false;
    }
    if (!mounted || !_composerFocus.hasFocus || !_emojiFloats(context)) {
      return false;
    }
    _toggleEmojiKeyboard(_emojiBtnKey.currentContext);
    return true;
  }

  /// Desktop apps, and the web on a wide screen (one rule for every emoji
  /// picker — utils/emoji_field.dart).
  bool _emojiFloats(BuildContext context) => emojiFloats(context);

  void _openEmojiCard(BuildContext? button) {
    final overlay = Overlay.maybeOf(context);
    final btnBox = button?.findRenderObject() as RenderBox?;
    final ovBox = overlay?.context.findRenderObject() as RenderBox?;
    if (overlay == null || btnBox == null || ovBox == null) return;
    final btn = ovBox.globalToLocal(btnBox.localToGlobal(Offset.zero)) &
        btnBox.size;
    final screen = ovBox.size;
    final w = math.min(screen.width >= 1200 ? 420.0 : 380.0, screen.width - 16);
    final h = math.min(440.0, btn.top - 16).clamp(260.0, 440.0).toDouble();
    final left = (btn.left - 6)
        .clamp(8.0, math.max(8.0, screen.width - w - 8))
        .toDouble();
    final bottom = screen.height - btn.top + 8;
    _emojiCard = OverlayEntry(builder: (ctx) {
      final scheme = Theme.of(context).colorScheme;
      return Positioned(
        left: left,
        bottom: bottom,
        width: w,
        height: h,
        child: TapRegion(
          groupId: _emojiCardGroup,
          onTapOutside: (_) => _closeEmojiCard(),
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: Motion.standard,
            curve: Motion.enter,
            builder: (_, v, child) => Opacity(
              opacity: v,
              child: Transform.scale(
                scale: 0.9 + 0.1 * v,
                alignment: Alignment.bottomLeft, // grows out of 😊
                child: child,
              ),
            ),
            child: Material(
              color: scheme.surface,
              elevation: Depth.high,
              shadowColor: Colors.black.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(Radii.lg),
              clipBehavior: Clip.antiAlias,
              child: Column(children: [
                _emojiTabBar(scheme),
                Expanded(
                  child: _emojiTab == 0
                      ? _emojiPickerFor(scheme, _ctrl,
                          height: h - _kEmojiTabBarH,
                          // Back to the Message box after each pick, so
                          // typing carries on.
                          onPicked: () => _composerFocus.requestFocus())
                      : GifPicker(onSelected: (g) {
                          _closeEmojiCard();
                          _sendGif(g.fullUrl);
                        }),
                ),
              ]),
            ),
          ),
        ),
      );
    });
    overlay.insert(_emojiCard!);
    HardwareKeyboard.instance.addHandler(_emojiCardKeys);
    _composerFocus.requestFocus();
    setState(() {});
  }

  void _closeEmojiCard() {
    final e = _emojiCard;
    if (e == null) return;
    _emojiCard = null;
    HardwareKeyboard.instance.removeHandler(_emojiCardKeys);
    e.remove();
    if (mounted) setState(() {});
  }

  bool _emojiCardKeys(KeyEvent e) {
    if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
      _closeEmojiCard();
      return true;
    }
    return false;
  }

  static const _kKbHeight = 'kb_height_v1';
  double? _kbHeight = prefsNow?.getDouble(_kKbHeight);
  Timer? _emojiYieldTimer;

  /// The emoji panel's height: this phone's keyboard height once known (so
  /// emoji ⇄ keyboard swaps in place), else a sensible default.
  double get _panelH {
    final kb = _kbHeight;
    if (kb == null) return 306;
    return kb.clamp(280.0, 420.0);
  }

  /// The panel's full height on its current tab (GIFs a little taller, so
  /// the grid shows 2–3 rows).
  double get _panelFull => _emojiTab == 1 ? math.max(_panelH, 340.0) : _panelH;

  /// The panel gives way to a RISING keyboard meant for the Message box
  /// (⌨, or a tap on the box) — never to its own search field's keyboard,
  /// and not while the keyboard is merely dropping away (😊).
  bool get _panelYields => _emojiToKeyboard || _composerFocus.hasFocus;

  // ⌨ was tapped: the panel stays until the keyboard has risen into its
  // place (no empty gap, no jump), then yields.
  bool _emojiToKeyboard = false;

  /// 😊 ⇄ ⌨ — always ONE tap each way, like every chat app:
  ///  • 😊: the keyboard drops and the emoji panel takes its place;
  ///  • ⌨: the Message box gets focus and the keyboard comes straight up
  ///    (before, the panel just closed and a second tap on the box was
  ///    needed to type).
  void _toggleEmojiKeyboard([BuildContext? button]) {
    // Desktop / wide web: WhatsApp-style floating card over the composer.
    if (_emojiFloats(context)) {
      _emojiCard != null ? _closeEmojiCard() : _openEmojiCard(button);
      return;
    }
    if (!_showEmoji) {
      FocusScope.of(context).unfocus();
      setState(() => _showEmoji = true);
      return;
    }
    final softKeyboard = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    _composerFocus.requestFocus();
    if (!softKeyboard) {
      // Desktop / web: no keyboard rises — close the panel right away.
      setState(() => _showEmoji = false);
      return;
    }
    SystemChannels.textInput.invokeMethod<void>('TextInput.show');
    _emojiToKeyboard = true;
    // A hardware keyboard (none rises): don't keep the panel waiting.
    Future.delayed(const Duration(milliseconds: 900), () {
      if (mounted &&
          _showEmoji &&
          _emojiToKeyboard &&
          _keyboardNow(context) == 0) {
        _emojiToKeyboard = false;
        setState(() => _showEmoji = false);
      }
    });
  }

  @override
  void didUpdateWidget(ChatPage old) {
    super.didUpdateWidget(old);
    if (old.friendId != widget.friendId ||
        old.conversationId != widget.conversationId) {
      setState(() {
        _isLoading = true;
        _messages.clear();
        _replyTo = null;
        _groupMembers = []; // reloaded by _initChat for the new group
        _closeMentionPicker();
        _resetRituals();
        // Nothing from the previous chat may follow into this one: its pill,
        // a pending jump / rings, or a half-written heart (its photo, its
        // "for <member>" target, its save choice).
        _pillTimer?.cancel();
        _pill = null;
        _highlightedId = null;
        _flashSeq++;
        _heartMode = false;
        _heartMood = 'love';
        _heartUnlockAt = null;
        _heartAttach = null;
        _heartFor = null;
        _heartForName = null;
        _heartSave = false;
      });
      _initChat(); // _initChat runs _maybeInitialJump after the load
      _loadRitualFlags();
      WidgetsBinding.instance.addPostFrameCallback((_) => _consumeCompose());
    } else if (widget.initialJumpMessageId != null &&
        widget.initialJumpMessageId != old.initialJumpMessageId) {
      // Same thread already open + a notification for a NEW message tapped →
      // jump to it (no reload needed).
      _maybeInitialJump(widget.initialJumpMessageId);
    }
  }

  // ── Init ──────────────────────────────────────────────────────────────────

  Future<void> _initChat() async {
    // First frame: the newest messages already in memory (the chat itself if
    // it was open lately, else the chat list's index of each chat's newest
    // messages) — no placeholders while the full copy is read. The full
    // chat, then the server, fill in after.
    _myId ??= prefsNow?.getString('my_user_id');
    if (_myId != null && _messages.isEmpty) {
      final first = ChatCacheStore.peekNewest(_cacheKey);
      if (first != null && first.isNotEmpty) {
        // (No setState: this runs inside initState / didUpdateWidget, and a
        // build follows either way.)
        _messages = first;
        _isLoading = false;
      }
    }
    // OFFLINE-FIRST: recover my user id and the cached messages WITHOUT touching
    // the network, so a chat opened offline shows instantly and never spins
    // forever. The user id is the crux — it's part of the cache key, so without
    // a locally-cached copy an offline open would look under the wrong key and
    // find nothing.
    try {
      final prefs = await SharedPreferences.getInstance();
      _myId ??= prefs.getString('my_user_id');
    } catch (_) {}
    // Reply-author memory first, so the first paint of quote headers uses it
    // (and doesn't overwrite it with only the currently-loaded originals).
    await _loadQuoteAuthors();
    await _loadLastSeen(); // where I left off → the "N new messages" divider
    // Group roles first (cached), and the live member fetch right away — the
    // "admin" tags must not trail in after the thread.
    if (_isGroup) {
      await _loadCachedGroupMembers();
      unawaited(_loadGroupMembers());
      // Tap a tag in a bubble → a little card for that member.
      MentionSelf.onTap = _mentionTap;
    }
    // A DM never answers a group's tag taps (a group page left open
    // behind it must not pop its member card here).
    if (!_isGroup) MentionSelf.onTap = null;
    await _loadCachedMessages(); // show cached messages instantly (clears loader)
    // + what arrived on the home socket since that cache was written — the
    // same message the badge / peek / notification showed, on the first frame.
    _mergeLiveInbox();
    if (mounted && _isLoading) setState(() => _isLoading = false);
    // Its first messages are on screen once this frame is drawn: the photo
    // and name waiting at the list can glide up now (PanelFlight.fly).
    SchedulerBinding.instance.endOfFrame
        .then((_) => PanelFlight.ready(PanelFlight.chat));
    // The "N new messages" divider can go up now too (re-checked after fetch).
    _placeUnreadDivider();
    _syncUploads(); // re-attach any media upload still running for this chat

    // Fetch the thread straight away when my id is already known — don't
    // queue it behind the profile round-trip below.
    final early = _myId != null ? _loadMessages() : null;

    // Best-effort refresh from the network. On success this also re-caches the
    // user id (see ApiService.getUserData); offline it simply no-ops.
    final token = await getToken();
    if (token != null) {
      final user = await ApiService().getCurrentUser(token);
      final freshId = user['id']?.toString();
      if (freshId != null && freshId.isNotEmpty) _myId = freshId;
      final un = (user['username'] ?? '').toString();
      if (un.isNotEmpty) _myName = un;
      final av = (user['avatar_url'] as String?)?.trim();
      if (av != null && av.isNotEmpty) _myAvatar = av;
    }

    await (early ?? _loadMessages()); // fresh from network (best-effort)
    _placeUnreadDivider();        // "N new messages" + open where I left off
    if (_isGroup) {
      // Mentions already on screen at open don't need the "@" stepper.
      Future.delayed(const Duration(milliseconds: 700), () {
        if (mounted) _clearVisibleMentions();
      });
    }
    _maybeInitialJump();          // opened from a notification → jump to it
    unawaited(_loadHeld());       // anything waiting for their morning
    unawaited(_pickVoiceHello()); // their unheard voice hello plays softly
    _checkOnlineStatus();
    _startPolling();
    _startKeepAlive();
    _startConnectivityWatch();

    if (_myId?.isNotEmpty == true) {
      _ws = WebSocketManager(
        userId: _myId!,
        onEventReceived: _handleWsEvent,
        onDisconnected: () => _startPolling(),
      );
      _ws.connect();
    }
  }

  // ── Messages ──────────────────────────────────────────────────────────────

  Future<void> _loadMessages() async {
    final uid = int.tryParse(_myId ?? '');
    if (uid == null) {
      // No id yet (offline before ever loading online) — don't sit on a
      // spinner; show whatever the cache has (possibly empty) instead.
      if (mounted && _isLoading) setState(() => _isLoading = false);
      return;
    }

    try {
      final askedAt = DateTime.now();
      final msgs = await appBusy.run(() => _isGroup
          ? ApiService().fetchConversationMessages(_cid,
              skip: 0, limit: 60, throwOnError: true)
          : ApiService().fetchMessagesBetween(
              uid, widget.friendId,
              skip: 0, limit: 60,
            ));
      _syncFailShown = false;

      final unread = _isGroup
          ? msgs.any((m) => m['sender_id'].toString() != _myId)
          : msgs.any((m) =>
              m['receiver_id'].toString() == _myId && m['is_read'] == false);
      // Not while this chat's photo is still gliding in: a big merge and
      // relayout mid-glide made it stutter. It waits for the landing.
      await PanelFlight.landed(PanelFlight.chat);
      if (!mounted) return;
      // Paint first; the read receipt follows (it used to hold the bubbles
      // back for a whole extra round-trip).
      setState(() {
        _messages =
            _merge(_messages, msgs, markRead: true, fetchedAt: askedAt);
        _isLoading = false;
      });
      // Media that arrived while I was away → Gallery (if switched on).
      for (final m in msgs) {
        GalleryAutoSave.instance.consider(m, _myId);
      }
      LiveInbox.instance.clear(
          friendId: _isGroup ? null : widget.friendId,
          conversationId: _isGroup ? _cid : null);
      if (unread && _isAtBottom) {
        unawaited(_isGroup
            ? ApiService().markConversationRead(_cid)
            : ApiService().markMessagesAsReadPatch(widget.friendId));
      }
      _saveMessagesCache();
      if (_isAtBottom) _scrollToBottom();
    } catch (_) {
      // API error (session expired, network issue) — show cached messages.
      // Do NOT flip global offline on a single message-fetch failure; the
      // app-wide heartbeat is the authority for connection status.
      if (mounted) {
        setState(() => _isLoading = false);
        _noteSyncFailed();
      }
    }
  }

  // ── Chat wallpaper (photo reused from Our Space, or the motif pattern) ────
  String? _chatBgUrl;
  Future<File?>? _chatBgFuture;


  // ── "Couldn't refresh" (the server refused this chat's history) ─────────
  bool _syncFailShown = false;

  /// Once per failing spell: say so, with a retry, instead of silently
  /// showing only what this device holds (that looked like the other
  /// members' messages never arrived).
  void _noteSyncFailed() {
    if (_syncFailShown || !mounted) return;
    _syncFailShown = true;
    _showPill('Couldn’t refresh this chat — tap to retry',
        Icons.refresh_rounded, _loadMessages,
        hold: const Duration(seconds: 12));
  }

  // ── Message cache (offline persistence) ──────────────────────────────────

  String get _cacheKey => _isGroup
      ? 'chat_cache_${_myId ?? 'x'}_g$_cid'
      : 'chat_cache_${_myId ?? 'x'}_${widget.friendId}';

  Future<void> _loadCachedMessages() async {
    try {
      // From its own file, unpacked off the drawing thread when long.
      final list = await ChatCacheStore.read(_cacheKey);
      if (list == null || !mounted) return;
      if (list.isEmpty) return;
      setState(() {
        _messages = list;
        _isLoading = false;
      });
    } catch (_) {}
  }

  // How far this chat is confirmed kept on the phone — remembered for the
  // whole run (not just while the chat is open), so reopening a chat
  // doesn't re-check every photo in it from the start.
  static final Map<String, int> _ackedUpTo = {};
  int get _lastCachedAck => _ackedUpTo[_cacheKey] ?? 0;
  set _lastCachedAck(int v) => _ackedUpTo[_cacheKey] = v;

  /// Fold in messages the home socket caught while this chat was closed.
  void _mergeLiveInbox() {
    final fresh = LiveInbox.instance.peek(
        friendId: _isGroup ? null : widget.friendId,
        conversationId: _isGroup ? _cid : null);
    if (fresh.isEmpty || !mounted) return;
    setState(() {
      _messages = _merge(_messages, fresh);
      _isLoading = false;
    });
  }

  Future<void> _autoReconnect() async {
    if (_isReconnecting || !mounted) return;
    setState(() => _isReconnecting = true);

    final ok = await ApiService().setOnlineStatus(true);
    if (!mounted) return;

    if (ok) {
      final wasOffline = _isUserOffline;
      ConnectionStatus.instance.set(true);
      setState(() => _isReconnecting = false);
      _startPolling();

      // Fetch any messages that arrived while offline
      final uid = int.tryParse(_myId ?? '');
      if (uid != null) {
        final askedAt = DateTime.now();
        final fresh = await ApiService().fetchMessagesBetween(
          uid, widget.friendId, skip: 0, limit: 60);
        if (!mounted) return;
        final had = {for (final m in _messages) m['id'].toString()};
        final merged = _merge(_messages, fresh,
            markRead: _isAtBottom, fetchedAt: askedAt);
        // Count only incoming ones — my own synced sends aren't "received".
        final newCount = merged
            .where((m) =>
                !had.contains(m['id'].toString()) &&
                m['sender_id']?.toString() != _myId)
            .length;
        setState(() => _messages = merged);
        await _saveMessagesCache();

        if (!mounted) return;
        if (wasOffline && newCount > 0) {
          showToast(
            context,
            '$newCount new message${newCount == 1 ? '' : 's'} received',
            type: ToastType.info,
            duration: const Duration(seconds: 3),
          );
        } else if (wasOffline) {
          showToast(context, 'Back online', type: ToastType.success);
        }
        if (_isAtBottom) _scrollToBottom();
      }
    } else {
      ConnectionStatus.instance.set(false);
      setState(() => _isReconnecting = false);
      showToast(context, 'Network error — check your connection',
          type: ToastType.error);
    }
  }

  // Manual reconnect (tap "Go Online" banner)
  Future<void> _reconnect() => _autoReconnect();

  /// Polls skipped while the live connection is up (see [_poll]).
  int _pollSkips = 0;

  /// Whether the live connection was up at the last poll tick.
  bool _wasLive = false;

  Future<void> _poll() async {
    if (_away) return; // caught up on coming back
    final uid = int.tryParse(_myId ?? '');
    if (uid == null) return;
    // With the live connection up, everything arrives on it (messages,
    // ticks, edits, deletions, pins, reactions, polls — also what I do on
    // my other devices), so the safety fetch runs once a minute. Right
    // after the connection comes back it runs at once, to catch what was
    // missed while it was down. Without the connection, every 2 s.
    bool live = false;
    try {
      live = _ws.isConnected;
    } catch (_) {} // not set up yet
    final cameBack = live && !_wasLive;
    _wasLive = live;
    if (cameBack) {
      _pollSkips = 0;
    } else if (live && (++_pollSkips % 30) != 0) {
      return;
    }

    // Always fetch without lastTimestamp so status changes (is_read, delivered)
    // on already-visible messages are captured every cycle — no manual refresh needed.
    final askedAt = DateTime.now();
    List<Map<String, dynamic>> fetched;
    try {
      fetched = _isGroup
          ? await ApiService().fetchConversationMessages(_cid,
              skip: 0, limit: 60, throwOnError: true)
          : await ApiService().fetchMessagesBetween(
              uid, widget.friendId,
              skip: 0, limit: 60,
            );
    } catch (_) {
      // A single poll failure is not proof the whole server is down — leave the
      // connection status to the app-wide heartbeat so indicators stay in sync.
      if (_isGroup) _noteSyncFailed();
      return;
    }
    _syncFailShown = false;
    if (fetched.isEmpty) return;

    final merged =
        _merge(_messages, fetched,
            markRead: _isAtBottom && !_away, fetchedAt: askedAt);
    if (!mounted) return;
    if (!_listEq(_messages, merged)) {
      // Only a message that wasn't here before AND came from someone else
      // counts as "new". A tick turning blue on my own message (the friend
      // came back online and read it) also changes the list, and used to
      // pop the "New messages" chip on the sender's side.
      final had = {for (final m in _messages) m['id'].toString()};
      final gotNew = merged.any((m) =>
          !had.contains(m['id'].toString()) &&
          m['sender_id']?.toString() != _myId);
      setState(() => _messages = merged);
      _saveMessagesCache();
      if (_isAtBottom) {
        if (gotNew) _scrollToBottom();
      } else if (gotNew) {
        setState(() {
          _hasNewMsg = true;
          _newWhileUp.addAll(merged.where((m) =>
              !had.contains(m['id'].toString()) &&
              m['sender_id']?.toString() != _myId));
        });
      }
    }

    if (_isGroup) {
      // Groups: fetching already advanced our delivered pointer server-side;
      // just keep the read pointer current while we're at the bottom.
      if (_isAtBottom && !_away) ApiService().markConversationRead(_cid);
      return;
    }

    // Mark delivered (DM)
    for (final m in fetched) {
      if (m['receiver_id'].toString() == _myId &&
          m['delivered'] == false) {
        ApiService().markMessageAsDelivered(m['id']);
      }
    }
    if (_isAtBottom && !_away) {
      final needsRead = fetched.any((m) =>
          m['receiver_id'].toString() == _myId && m['is_read'] == false);
      if (needsRead) ApiService().markMessagesAsReadPatch(widget.friendId);
    }
  }

  // ── WebSocket events ──────────────────────────────────────────────────────

  // The "@" stepper / seen-avatar caches key on the _messages list identity,
  // but many paths mutate it in place — so any rebuild drops them.
  @override
  void setState(VoidCallback fn) {
    _mentionCacheOf = null;
    _seenCacheOf = null;
    _sealNotesOf = null;
    super.setState(fn);
  }

  /// A message map belongs to this open chat (the socket carries every
  /// conversation's events).
  bool _inThisThread(Map<String, dynamic> msg) {
    if (_isGroup) return msg['conversation_id']?.toString() == _cid.toString();
    final s = msg['sender_id']?.toString();
    final r = msg['receiver_id']?.toString();
    final f = widget.friendId.toString();
    return (s == f && r == _myId) || (s == _myId && r == f);
  }

  void _handleWsEvent(Map<String, dynamic> event) {
    final type = event['type'];
    if (!mounted) return;
    if (_handleGroupMetaWs(type?.toString(), event)) return;
    if (type == 'conversation_receipts') {
      _onGroupReceipts(event);
      return;
    }
    if (type == 'msg_pulse') {
      _onPulseReceived(event);
      return;
    }
    if (type == 'msg_pulse_result') {
      _onPulseResult(event);
      return;
    }
    if (type == 'message_reaction') {
      // In order (a sealed one may wait a moment to open).
      _reactionChain = _reactionChain
          .then((_) => _onLiveReaction(event))
          .catchError((_) {});
      return;
    }
    if (type == 'held_released') {
      // A morning message went out: drop it from the strip and pull the real
      // bubble in (its message_sent may land first; ids keep it single).
      final rid = (event['data'] as Map?)?['receiver_id']?.toString();
      if (!_isGroup && rid == widget.friendId.toString()) {
        _loadHeld();
        _loadMessages();
      }
      return;
    }
    if (type == 'resend_request') {
      _onResendRequest(event);
      return;
    }
    if (type == 'resend_result') {
      _onResendResult(event);
      return;
    }

    if (type == 'new_message') {
      // Backend sends the payload under `data` (a MessageWithSender), like every
      // other branch below — NOT `message`. Reading the wrong key made the live
      // insert (and the inline read-ack) silently dead when the chat was open.
      final msg = event['data'] as Map<String, dynamic>?;
      if (msg != null) {
        // The socket is per-user and carries EVERY conversation's events, so
        // only accept messages that belong to THIS thread: matching
        // conversation_id for a group, or the me↔friend pair for a DM.
        final sId = msg['sender_id']?.toString();
        final rId = msg['receiver_id']?.toString();
        final fId = widget.friendId.toString();
        final inThread = _isGroup
            ? msg['conversation_id']?.toString() == _cid.toString()
            : (sId == fId && rId == _myId) || (sId == _myId && rId == fId);
        // Incoming = from someone else (a friend in a DM, any member in a group).
        final incoming = _isGroup ? (sId != _myId) : (rId == _myId);
        if (inThread) {
          var inserted = false;
          setState(() {
            final id = msg['id'].toString();
            if (!_messages.any((m) => m['id'].toString() == id)) {
              if (incoming) {
                // Hand the typing indicator's spot to the real message: fade
                // the bubble in, and clear the typist so the indicator fades
                // out (it re-rises below the bubble if they keep typing).
                _rising[id] = _nextArriveDelay();
                _clearTypist(msg['sender_id']?.toString());
                _lastRxAt = DateTime.now();
              }
              _messages.insert(0, msg);
              inserted = true;
            }
          });
          if (incoming && inserted) {
            // Let the fade play once, then retire the flag so scrolling the
            // bubble back into view doesn't replay it.
            final id = msg['id'].toString();
            Timer(Duration(milliseconds: 460 + (_rising[id] ?? 0)), () {
              _rising.remove(id);
              _risen.add(id);
            });
          }
          if (incoming) {
            // Soft ding for a new message in the chat you're looking at
            // (gated by the Message tones setting).
            if (inserted && !_away) KeystrokeSounds.instance.playReceived();
            if (_isAtBottom) {
              _scrollToBottom();
              if (_away) {
                // Not seen yet: it's marked read on coming back (_poll).
              } else if (_isGroup) {
                ApiService().markConversationRead(_cid);
              } else {
                ApiService().markMessagesAsReadPatch(widget.friendId);
              }
            } else {
              setState(() {
                _hasNewMsg = true;
                _newWhileUp.add(msg);
              });
            }
          }
        }
      }
    } else if (type == 'message_edited') {
      // A message was edited (by them, or by me on another device): take the
      // new words through the same rules as a fetch (a sealed copy this
      // phone can't open never replaces words it already shows).
      final msg = (event['data'] as Map?)?.cast<String, dynamic>();
      if (msg != null && _inThisThread(msg)) {
        final id = msg['id'].toString();
        if (_messages.any((m) => m['id'].toString() == id)) {
          final merged = _merge(_messages, [msg], live: true);
          if (!_listEq(_messages, merged)) {
            setState(() => _messages = merged);
            _saveMessagesCache();
          }
        }
      }
    } else if (type == 'message_sent') {
      // Something I sent from ANOTHER device (phone ↔ computer) shows at
      // once. The server names the install that sent it: this one's own
      // send lands with its reply instead, so it never shows twice. (An
      // older server names none: then skip while a send of mine here is
      // still in flight, and let the next fetch bring it.)
      final msg = (event['data'] as Map?)?.cast<String, dynamic>();
      final from = event['from_install']?.toString();
      final mine = InstallId.cached;
      final otherDevice = from != null && mine != null
          ? from != mine
          : !_messages.any(
              (m) => m['__pending'] == true && m['status'] != 'failed');
      if (msg != null && _inThisThread(msg) && otherDevice) {
        final id = msg['id'].toString();
        if (!_messages.any((m) => m['id'].toString() == id)) {
          setState(() => _messages.insert(0, msg));
          _saveMessagesCache();
          if (_isAtBottom) _scrollToBottom();
        }
      }
    } else if (type == 'message_delivered') {
      // Server marks our message delivered once the friend fetches it → the
      // single tick becomes a double (gray) tick.
      final data = event['data'] as Map<String, dynamic>?;
      final mid = data?['id'];
      if (mid != null) {
        setState(() {
          final idx = _messages.indexWhere((m) => m['id'] == mid);
          if (idx != -1) _messages[idx]['delivered'] = true;
        });
      }
    } else if (type == 'messages_read') {
      // Friend opened the thread and read our messages → flip the double ticks
      // from gray to red. Server sends the batch of read message_ids.
      final data = event['data'] as Map<String, dynamic>?;
      final ids = (data?['message_ids'] as List?)
              ?.map((e) => e.toString())
              .toSet() ??
          <String>{};
      if (ids.isNotEmpty) {
        setState(() {
          for (final m in _messages) {
            if (ids.contains(m['id'].toString())) {
              m['is_read'] = true;
              m['delivered'] = true;
            }
          }
        });
      }
    } else if (type == 'delete' || type == 'message_deleted') {
      // Delete-for-everyone now leaves a tombstone; mark it rather than remove.
      setState(() {
        final data = event['data'] as Map<String, dynamic>?;
        final mid = event['message_id'] ?? data?['message_id'];
        final idx = _messages.indexWhere((m) => m['id'] == mid);
        if (idx != -1) {
          SealIngress.dropOpenedMedia(_messages[idx]['media_url']);
          _messages[idx]['is_deleted'] = true;
          _messages[idx]['content'] = '';
          _messages[idx]['message_type'] = 'text';
          _messages[idx]['media_url'] = null;
          _messages[idx]['reactions'] = null;
        }
      });
    } else if (type == 'message_pinned') {
      // The other participant pinned a message. Single active pin per
      // conversation, so clear any others, then mark this one.
      final data = event['data'] as Map<String, dynamic>?;
      final mid = data?['id'];
      if (mid != null) {
        setState(() {
          for (final m in _messages) {
            m['pinned_until'] = null;
          }
          final idx = _messages.indexWhere((m) => m['id'] == mid);
          if (idx != -1) {
            _messages[idx]['pinned_until'] = data?['pinned_until'];
          }
        });
      }
    } else if (type == 'heart_unsealed') {
      // A timed heart's moment came: swap its note in (server hearts.py).
      final data = event['data'] as Map<String, dynamic>?;
      final mid = data?['id']?.toString();
      if (mid != null) {
        final idx = _messages.indexWhere((m) => m['id'].toString() == mid);
        if (idx != -1) {
          setState(() {
            _messages[idx]['content'] = data!['content'];
            _messages[idx]['unlock_at'] = data['unlock_at'];
            // A photo / clip sealed with it arrives now too.
            for (final k in const ['media_url', 'media_name', 'media_mime',
                'media_size', 'media_duration']) {
              if (data[k] != null) _messages[idx][k] = data[k];
            }
          });
        }
      }
    } else if (type == 'heart_opened') {
      // They opened the heart I sent → "Opened 2:14 PM 💗" under it.
      final data = event['data'] as Map<String, dynamic>?;
      final mid = data?['message_id']?.toString();
      if (mid != null) {
        final idx = _messages.indexWhere((m) => m['id'].toString() == mid);
        if (idx != -1) {
          final mine = _messages[idx]['sender_id']?.toString() == _myId;
          setState(() {
            _messages[idx]['opened_at'] = data!['opened_at'];
            if (data['heart_opens'] != null) {
              _messages[idx]['heart_opens'] = data['heart_opens'];
            }
          });
          // The group sees "Neema opened it" live; only the sender feels it.
          if (mine) Haptics.lightImpact();
        }
      }
    } else if (type == 'message_unpinned') {
      final data = event['data'] as Map<String, dynamic>?;
      final mid = data?['message_id'];
      if (mid != null) {
        setState(() {
          final idx = _messages.indexWhere((m) => m['id'] == mid);
          if (idx != -1) _messages[idx]['pinned_until'] = null;
        });
      }
    } else if (type == 'bond_ping') {
      _onBondPing(event);
    } else if (type == 'typing') {
      final uid = event['user_id'];
      final convId = event['conversation_id']?.toString();
      final kind = (event['kind'] ?? 'typing').toString();
      if (convId != null && convId.isNotEmpty) {
        // Group presence for THIS thread (ignore my own and other conversations).
        if (_isGroup && convId == _cid.toString() && uid.toString() != _myId) {
          final tid = int.tryParse(uid.toString());
          if (tid != null) {
            final avatar = (event['avatar'] ?? '').toString();
            void apply() {
              if (!mounted) return;
              // Same person, same kind: just renew their 5 s clock.
              final had = _groupTypers[tid];
              if (had == null || had.avatar != avatar || had.kind != kind) {
                setState(
                    () => _groupTypers[tid] = (avatar: avatar, kind: kind));
              }
              _groupTyperTimers[tid]?.cancel();
              _groupTyperTimers[tid] = Timer(const Duration(seconds: 5), () {
                if (!mounted) return;
                setState(() => _groupTypers.remove(tid));
                _groupTyperTimers.remove(tid);
              });
            }

            final since = _lastRxAt == null
                ? const Duration(hours: 1)
                : DateTime.now().difference(_lastRxAt!);
            if (!_groupTypers.containsKey(tid) &&
                since < const Duration(milliseconds: 400)) {
              Timer(const Duration(milliseconds: 280), apply);
            } else {
              apply();
            }
          }
        }
      } else if (uid.toString() == widget.friendId.toString()) {
        _showDmTyping(kind);
      }
    }
    // NOTE: `live_invite` is handled globally in HomePage's notification socket
    // so invites reach the user on any screen (not just an open chat).
  }

  // ── Listen Together ─────────────────────────────────────────────────────────

  /// HOST: start a live session with this friend, choosing a song from the
  /// music player's already-loaded playlist (falling back to the file browser
  /// only when nothing is loaded yet).
  /// [presetTitle]: start with that song when it's loaded here (a
  /// "listen again" / "play our song" tap) instead of asking which.
  Future<void> _startListenTogether({String? presetTitle}) async {
    // A member's jam room is already live in this group → JOIN it rather
    // than opening a second room.
    if (_isGroup) {
      final live = LiveRoomsRegistry.instance.roomForConversation(_cid);
      final join = LiveRoomsRegistry.instance.joinRoom;
      if (live != null &&
          join != null &&
          activeLiveSession?.controller.sessionId != live['session_id']) {
        join(live);
        return;
      }
    }
    final token = await getToken();
    final myUserId = int.tryParse(_myId ?? '');
    if (token == null || myUserId == null) {
      if (mounted) {
        showToast(context, 'Please wait — still signing you in…',
            type: ToastType.error);
      }
      return;
    }
    // Are they here? Offline → "notify me when they're online" instead of
    // a blind invite.
    if (!mounted) return;
    if (!_isGroup && widget.friendId > 0) {
      final go = await listenTogetherGate(context,
          friendId: widget.friendId,
          name: _livePeerLabel,
          retry: () => _startListenTogether(presetTitle: presetTitle));
      if (!go || !mounted) return;
    } else if (!await ensureListenTogetherNet(context,
        host: true,
        peerName: _livePeerLabel,
        retry: () => _startListenTogether(presetTitle: presetTitle),
        sendInstead: playbackBus.onShareToChat)) {
      return;
    }

    final loaded = playlistNotifier.value;
    if (loaded.isEmpty) {
      // Nothing loaded in the player yet — fall back to picking a file.
      await _startListenTogetherFromFile(token, myUserId);
      return;
    }

    // The asked-for song if it's loaded; otherwise choose from the songs
    // already loaded in the music player.
    final preset =
        presetTitle == null ? null : loadedPathForTitle(presetTitle);
    if (presetTitle != null && preset == null && mounted) {
      showToast(context, '“$presetTitle” isn’t loaded here — pick a song',
          type: ToastType.info);
    }
    final chosenPath = preset ?? await _pickFromLoadedPlaylist(loaded);
    if (chosenPath == null || !mounted) return;

    Uint8List bytes;
    try {
      bytes = Uint8List.fromList(await readFileBytes(chosenPath));
    } catch (_) {
      if (mounted) {
        showToast(context, 'Could not read that track.',
            type: ToastType.error);
      }
      return;
    }
    if (bytes.isEmpty) {
      if (mounted) {
        showToast(context, 'That track appears to be empty.',
            type: ToastType.error);
      }
      return;
    }

    // If the DJ picked the song already playing locally, blend into the live
    // stream at its current position (no restart). A different song starts at
    // the beginning. Either way, pause the local player so nothing plays twice.
    final localPath = playbackBus.currentPath?.call();
    final localPlaying = playbackBus.isPlaying?.call() ?? false;
    final startPositionMs = (chosenPath == localPath && localPlaying)
        ? (playbackBus.currentPositionMs?.call() ?? 0)
        : 0;
    playbackBus.onPause?.call();

    if (!mounted) return;
    Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      // In a GROUP: open a Listen Together room inside the group — every
      // member can drop in (the group's photo rings in their Circle list).
      builder: (_) => _isGroup
          ? LiveSessionScreen.roomHost(
              token: token,
              myUserId: myUserId,
              audioBytes: bytes,
              title: _titleFromPath(chosenPath),
              startPositionMs: startPositionMs,
              conversationId: widget.conversationId,
              groupName: widget.groupTitle.isEmpty ? 'the group' : widget.groupTitle,
            )
          : LiveSessionScreen.host(
              token: token,
              myUserId: myUserId,
              receiverId: widget.friendId,
              audioBytes: bytes,
              title: _titleFromPath(chosenPath),
              peerName: _livePeerLabel,
              startPositionMs: startPositionMs,
            ),
    ));
  }

  // ── Status ────────────────────────────────────────────────────────────────

  Future<void> _checkOnlineStatus() async {
    final status = await ApiService().fetchFriendStatus(widget.friendId);
    if (!mounted) return;
    final online = status['is_online'] ?? false;
    final lastSeen = status['last_seen'] ?? '';
    final newPhone = (status['phone'] as String?) ?? '';
    if (newPhone != _friendPhone) {
      _friendPhone = newPhone;
      // Rebuild so the "Add to contacts" prompt can appear/disappear.
      if (mounted) setState(() {});
    }
    final avatar = (status['avatar_url'] as String?) ?? '';
    // Only override the seeded avatar when /status actually returns one, so we
    // never blank out a DP the caller already supplied.
    if (avatar.isNotEmpty && avatar != _friendAvatar && mounted) {
      setState(() => _friendAvatar = avatar);
    }
    final lt = status['last_track'];
    widget.onFriendLastTrack
        ?.call(lt is Map ? Map<String, dynamic>.from(lt) : null);
    widget.onFriendTz?.call((status['tz_offset'] as num?)?.toInt());
    if (online != _isFriendOnline || lastSeen != _lastSeen) {
      setState(() {
        _isFriendOnline = online;
        _lastSeen = lastSeen;
      });
      widget.onFriendOnlineStatusChanged?.call(online, lastSeen);
    }
  }

  void _showCallChoice() {
    final scheme = Theme.of(context).colorScheme;
    final online = ConnectionStatus.instance.isOnline;
    showAdaptiveSheet(
      context: context,
      backgroundColor: Colors.transparent,
      // No theme outline — this sheet draws its own card.
      shape: const RoundedRectangleBorder(),
      builder: (ctx) => Container(
        margin: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(Radii.xl),
        ),
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                margin: const EdgeInsets.symmetric(vertical: 10),
                width: 36,
                height: 3,
                decoration: BoxDecoration(
                  color: scheme.outlineVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                child: Text('Call ${widget.friendName}',
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface)),
              ),
              const Divider(height: 1),
              _ActionTile(
                icon: Icons.wifi_calling_3_rounded,
                label: online
                    ? 'Ozily call (over the internet)'
                    : 'Ozily call — you’re offline',
                color: online ? scheme.primary : scheme.onSurfaceVariant,
                onTap: () {
                  Navigator.pop(ctx);
                  _startAlutaCall();
                },
              ),
              _ActionTile(
                icon: Icons.phone_rounded,
                label: 'Phone call (uses your carrier)',
                onTap: () {
                  Navigator.pop(ctx);
                  _callFriend();
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  /// 🔒 [rel]'s file (opened, if it was sealed) locked afresh on this phone
  /// for [peer] and uploaded: (address, key, opened bytes). Null when their
  /// Aluta can't open sealed media yet, or it isn't a lockable kind.
  Future<(String, Uint8List, Uint8List)?> _sealedCopyFor(
      String rel, String type, int peer,
      {int? size, String? name, String? mime}) async {
    if (!SealMedia.kinds.contains(type)) return null;
    if (rel.startsWith('http')) return null; // external (e.g. a GIF)
    // "Not right now" throws (the forward fails, never goes unlocked).
    if (!await SealIngress.canSealMedia(peer,
        cap: SealMedia.capFor(type, size ?? 0))) {
      return null;
    }
    // From here it goes locked or not at all (a failure never falls back
    // to an unlocked copy).
    final data = await _openedBytesOf(rel, type, name: name, mime: mime);
    if (data == null || data.isEmpty) throw StateError('file unavailable');
    final s = await ApiService().sealForChat(
        receiverId: peer, type: type, bytes: data);
    final key = s.key;
    if (key == null) return null; // a bigger file their Aluta can't open
    final up = await ApiService().uploadMedia(
      bytes: s.bytes,
      filePath: s.path,
      filename: 'sealed',
      mime: SealMedia.uploadMime,
      sealedKind: type,
      ephemeral: type == 'song',
    );
    final u = (up?['url'] as String?) ?? '';
    if (u.isEmpty) throw StateError('upload failed');
    return (u, key, data);
  }

  /// The opened bytes of a chat file: a song from this device's song
  /// cache first (the server lets songs go once they're delivered), then
  /// the media store / server (opened here when sealed).
  Future<Uint8List?> _openedBytesOf(String rel, String type,
      {String? name, String? mime}) async {
    if (type == 'song' && !kIsWeb) {
      final id = SongCache.assetId(rel);
      final p = id == null
          ? null
          : await SongCache.cachedPath(id, filename: name, mime: mime);
      if (p != null) {
        try {
          return await File(p).readAsBytes();
        } catch (_) {}
      }
    }
    final url = fullMediaUrl(rel);
    return MediaStore.instance.bytes(url, mediaAuthHeaders(url));
  }

  /// Returns true when it was sent. [doneToast] replaces the usual
  /// "Forwarded to …" (e.g. a resend says "Sent it again to …").
  Future<bool> _forwardTo(
      Map<String, dynamic> msg, Map<String, dynamic> friend,
      {String? doneToast, bool quiet = false, String? meta}) async {
    final fid = friend['id'];
    final fidInt = fid is int ? fid : int.tryParse(fid.toString());
    if (fidInt == null) return false;
    final type = (msg['message_type'] as String?) ?? 'text';
    final content = _stripQuote(_textOf(msg));
    // Forward media as a FRESH copy (cache-first, re-uploaded): the new
    // recipient was never a party to the original message, so re-uploading
    // makes them the authorized recipient and survives the original's purge.
    final rel = (msg['media_url'] as String?) ?? '';
    String? outUrl = msg['media_url'] as String?;
    int? outSize = (msg['media_size'] as num?)?.toInt();
    Uint8List? outKey, outPlain;
    if (rel.isNotEmpty) {
      // 🔒 Locked afresh for them on this phone when their Aluta can open
      // it (whether or not the original was sealed).
      final (String, Uint8List, Uint8List)? fresh;
      try {
        fresh = await _sealedCopyFor(rel, type, fidInt,
            size: (msg['media_size'] as num?)?.toInt(),
            name: msg['media_name'] as String?,
            mime: msg['media_mime'] as String?);
      } catch (e) {
        if (mounted && !quiet) {
          showToast(
              context,
              e is SealPeerAway
                  ? "They aren't signed in to Ozily right now — try again later"
                  : 'Couldn’t forward that — try again',
              type: ToastType.error);
        }
        return false;
      }
      final String copy;
      if (fresh != null) {
        copy = fresh.$1;
        outKey = fresh.$2;
        outPlain = fresh.$3;
        outSize = fresh.$3.length;
      } else {
        copy =
            await _durableMediaRef(rel, (msg['media_mime'] as String?) ?? '');
      }
      outUrl = copy;
      if (!mounted) return false;
      if (copy.isEmpty) {
        if (!quiet) {
          showToast(context, 'Couldn’t forward that — check your connection',
              type: ToastType.error);
        }
        return false;
      }
    }
    try {
      final sent = await ApiService().sendMessage(
        fidInt,
        content,
        messageType: type,
        mediaUrl: outUrl,
        mediaName: msg['media_name'] as String?,
        mediaMime: msg['media_mime'] as String?,
        mediaSize: outSize,
        mediaDuration: (msg['media_duration'] as num?)?.toInt(),
        mediaKey: outKey,
        meta: meta, // e.g. a forwarded album's own album id
      );
      if (!mounted) return false;
      if (sent != null && outPlain != null) {
        final u = sent['media_url'];
        if (u is String) {
          unawaited(MediaStore.instance.putBytes(fullMediaUrl(u), outPlain));
          // A song plays from my own bubble after the server lets it go.
          final aid = type == 'song' ? SongCache.assetId(u) : null;
          if (aid != null) {
            unawaited(SongCache.putBytes(aid, outPlain,
                filename: msg['media_name'] as String?,
                mime: msg['media_mime'] as String?,
                sealedKey: outKey));
          }
        }
      }
      if (sent != null) {
        if (!quiet) {
          showToast(
              context,
              doneToast ??
                  'Forwarded to ${ContactNames.instance.displayName(of: friend, registered: (friend['username'] ?? 'contact').toString())}',
              type: ToastType.success);
        }
        // If forwarding into the currently-open thread, show it immediately.
        if (fidInt == widget.friendId) {
          setState(() {
            if (!_messages.any((m) => m['id'] == sent['id'])) {
              _messages.insert(0, sent);
            }
          });
          _scrollToBottom();
          _saveMessagesCache();
        }
        return true;
      } else if (!quiet) {
        showToast(context, 'Could not forward', type: ToastType.error);
      }
    } catch (_) {
      if (mounted && !quiet) {
        showToast(context, 'Could not forward', type: ToastType.error);
      }
    }
    return false;
  }

  // ── Scroll ────────────────────────────────────────────────────────────────

  void _onScroll() {
    // Scrolling / swiping dissolves the quick stars.
    if (_quickStarsOn.value) _quickStarsOn.value = false;
    _starTimer?.cancel();
    final atBottom = _scrollCtrl.offset <=
        _scrollCtrl.position.minScrollExtent + 40;
    final far = _scrollCtrl.offset - _scrollCtrl.position.minScrollExtent >
        _scrollCtrl.position.viewportDimension * 0.6;
    // Mentions already on screen are read BEFORE the controls change, so
    // coming back down never flashes an "@" for one you can see.
    if (_isGroup && _pendingMentions.isNotEmpty) _clearVisibleMentions();
    if (atBottom != _isAtBottom || far != _farFromBottom) {
      setState(() {
        _isAtBottom = atBottom;
        _farFromBottom = far;
      });
    }
    if (atBottom && _hasNewMsg) setState(() => _newMsgFlag = false);
    if (atBottom) _markSeenUpToNewest();
  }

  /// Back to the newest message. From far up, jump most of the way first
  /// (so it doesn't scroll for seconds), then glide the last screen.
  void _jumpToLatest() {
    if (!_scrollCtrl.hasClients) return;
    Haptics.selectionClick();
    final pos = _scrollCtrl.position;
    final screen = pos.viewportDimension;
    if (pos.pixels - pos.minScrollExtent > screen * 3) {
      _scrollCtrl.jumpTo(pos.minScrollExtent + screen * 1.5);
    }
    _scrollCtrl.animateTo(
      pos.minScrollExtent,
      duration: Motion.emphasized,
      curve: Curves.easeOutCubic,
    );
    setState(() => _newMsgFlag = false);
  }

  void _onChatPointerDown(PointerDownEvent e) => _starDownPos = e.position;

  void _onChatPointerUp(PointerUpEvent e) {
    final d = _starDownPos;
    _starDownPos = null;
    if (d == null) return;
    // A tap (finger barely moved) reveals; a scroll / swipe does not.
    if ((e.position - d).distance < 14) _pokeStars();
  }

  void _scrollToBottom() {
    Future.delayed(const Duration(milliseconds: 150), () {
      if (!mounted || !_scrollCtrl.hasClients) return;
      _scrollCtrl.animateTo(
        _scrollCtrl.position.minScrollExtent,
        duration: Motion.standard,
        curve: Curves.easeOut,
      );
      setState(() => _newMsgFlag = false);
    });
  }

  // ── Typing indicator ──────────────────────────────────────────────────────

  void _onTextChanged() {
    if (!_applyingListEdit) {
      // Optional subtle typing feedback (off by default; Appearance setting).
      final len = _ctrl.text.length;
      if (len > _lastComposerText.length) {
        KeystrokeSounds.instance.playType();
      } else if (len < _lastComposerText.length) {
        KeystrokeSounds.instance.playDelete();
      }
    }
    if (!_applyingListEdit) _maybeContinueList();
    if (!_applyingListEdit) _maybeFractionReplace();
    final mentionBefore = _mentionQuery;
    if (!_applyingListEdit && _isGroup) _updateMentionQuery();
    // The text field redraws itself as I type. The chat around it only
    // needs to when what it shows changes: the box going empty / not empty
    // (send ↔ mic, the rituals, the heart tray) or the @ picker's query.
    // A rebuild of the whole chat on every key made typing heavy.
    final empty = _ctrl.text.trim().isEmpty;
    if (empty != _composerWasEmpty || _mentionQuery != mentionBefore) {
      _composerWasEmpty = empty;
      setState(() {});
    }
    _markActivity();
    if (!_iTyping && !_isRecording) {
      _iTyping = true;
      _sendPresence('typing');
    }
    _typingTimer?.cancel();
    _typingTimer = Timer(const Duration(seconds: 2), () {
      _iTyping = false;
    });
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 700), _saveDraft);
    _lastComposerText = _ctrl.text;
  }

  // ── Send ──────────────────────────────────────────────────────────────────

  Future<void> _sendMessage() async {
    // Tags show my saved names in the composer; they travel as usernames.
    final text = _mentionsToUsernames(_ctrl.text.trim());
    final attach = _heartMode ? _heartAttach : null;
    if (text.isEmpty && attach == null) return;

    // @-mentions for this send (group only). Derived from the final text, so a tag deleted before sending is never
    // sent (and a restored draft's tags still count).
    final tagged = _resolveMentions(text);
    final List<int>? outMentions = tagged.ids.isEmpty ? null : tagged.ids;
    final bool? outMentionAll = tagged.all ? true : null;

    String content = text;
    // A heart carries only its note (the heart bubble has no quote area).
    if (_replyTo != null && !_heartMode) {
      final quoted = _replyQuoteText(_replyTo!);
      final lines = quoted.split('\n').take(2).join('\n');
      content = '> $lines\n\n$text';
      // I can see whose message this is right now — remember it on-device.
      _rememberQuoteAuthor(lines, _replyTo!);
    }

    final heart = _heartMode;
    final heartMood = heart ? _heartMood : null;
    final unlockAt = heart ? _heartUnlockAt : null;
    final heartFor = (heart && _isGroup) ? _heartFor : null;
    final heartForName = heartFor == null ? null : _heartForName;
    final heartSave = (heart && attach != null && _heartSave) ? true : null;
    // A good-night lullaby rides inside the heart; "send with our song"
    // and "plan a date" ride on a plain message; "quiet" while they sleep.
    final lullaby = heart && _pendingBed?['kind'] == 'lullaby';
    final bedMeta = _metaFor(
        bed: lullaby ? _pendingBed : (heart ? null : _sendBedOnce),
        date: heart ? null : _sendDateOnce,
        togetherSeal: unlockAt != null && isTogetherSeal(unlockAt));
    _markActivity();
    _ctrl.clear();
    setState(() {
      _replyTo = null;
      _heartMode = false;
      _heartMood = 'love';
      _heartUnlockAt = null;
      _heartAttach = null;
      _heartFor = null;
      _heartForName = null;
      _heartSave = false;
      if (lullaby) _pendingBed = null;
      _sendBedOnce = null;
      _sendDateOnce = null;
    });
    _saveDraft(); // text now empty → clears the stored draft
    if (_isGroup) setState(_closeMentionPicker);

    final tempId = _newTempId();
    final optimistic =
        _optimisticMsg(tempId, heart ? 'heart' : 'text', content);
    if (heart) {
      optimistic['heart_mood'] = heartMood;
      if (heartFor != null) {
        optimistic['heart_for'] = heartFor;
        optimistic['heart_for_name'] = heartForName;
      }
      if (attach != null) {
        optimistic['heart_save'] = heartSave == true;
        optimistic['media_mime'] = attach.mime;
        optimistic['media_name'] = attach.name;
        optimistic['media_duration'] = attach.durationMs;
      }
      if (unlockAt != null) {
        // Sealed for me too until it opens — mirror what the server returns.
        optimistic['unlock_at'] = unlockAt.toUtc().toIso8601String();
        optimistic['content'] = '';
      }
    }
    if (bedMeta != null) optimistic['meta'] = bedMeta;
    _insertOptimistic(optimistic);

    // The sealed photo / clip uploads once; a retry reuses it.
    Map<String, dynamic>? up;
    // 🔒 A heart's photo / clip / voice / song is locked on this phone too
    // (its key rides in the sealed note), when every device that gets it
    // can open it: theirs in a 1:1, the one member's for a group heart
    // meant for one, the members' for a group heart.
    Uint8List? heartKey;
    String? heartPath;
    Future<void> attempt() async {
      try {
        if (attach != null && up == null) {
          final sealKind = switch (attach.kind) {
            'photo' => 'image',
            'video' => 'video',
            'voice' => 'audio',
            'song' => 'song',
            _ => null,
          };
          List<int> upBytes = attach.bytes;
          if (heart && sealKind != null) {
            final s = await ApiService().sealForChat(
                receiverId: heartFor ?? widget.friendId,
                conversationId: _isGroup && heartFor == null
                    ? widget.conversationId
                    : null,
                type: sealKind,
                bytes: attach.bytes);
            upBytes = s.bytes;
            heartPath = s.path;
            heartKey = s.key;
          }
          final kind = sealKind;
          up = await appBusy.run(() => ApiService().uploadMedia(
              bytes: upBytes,
              filePath: heartPath,
              filename: heartKey != null ? 'sealed' : attach.name,
              mime: heartKey != null ? SealMedia.uploadMime : attach.mime,
              sealedKind: heartKey != null ? kind : null));
          if (up == null || up!['url'] == null) {
            up = null;
            _replaceOptimistic(tempId, null);
            if (mounted) {
              _showErrorSnack('Upload failed — tap the ! to retry.');
            }
            return;
          }
          // A song sealed in the heart: keep my own copy on this device, so
          // it plays from my bubble whatever the server later does.
          if (attach.kind == 'song') {
            final aid = SongCache.assetId(up!['url'].toString());
            if (aid != null) {
              unawaited(SongCache.putBytes(aid, attach.bytes,
                  filename: attach.name,
                  mime: attach.mime,
                  sealedKey: heartKey));
            }
          }
        }
        final sent = await appBusy.run(() => ApiService().sendMessage(
            widget.friendId, content,
            messageType: heart ? 'heart' : 'text',
            conversationId: widget.conversationId,
            mentions: outMentions,
            mentionAll: outMentionAll,
            heartMood: heartMood,
            unlockAt: unlockAt,
            heartFor: heartFor,
            heartSave: heartSave,
            mediaUrl: up?['url'] as String?,
            // A locked file: its real name and type go inside the sealed note.
            mediaName: up == null
                ? null
                : heartKey != null
                    ? attach?.name
                    : (up!['name'] ?? attach?.name) as String?,
            mediaMime: up == null
                ? null
                : heartKey != null
                    ? attach?.mime
                    : (up!['mime'] ?? attach?.mime) as String?,
            mediaSize: heartKey != null
                ? attach?.bytes.length
                : (up?['size'] as num?)?.toInt(),
            mediaDuration: attach?.durationMs,
            mediaKey: heartKey,
            meta: bedMeta));
        // My own copy opens from this phone at once.
        final su = sent?['media_url'];
        if (heartKey != null && attach != null && su is String) {
          unawaited(MediaStore.instance.putBytes(
              fullMediaUrl(su), Uint8List.fromList(attach.bytes)));
        }
        if (heart && sent != null) {
          // A server that doesn't (yet) store heart fields echoes the message
          // without them — keep what I chose so my bubble doesn't snap back to
          // red "with love" / lose its seal.
          sent['heart_mood'] ??= heartMood;
          if (heartForName != null) sent['heart_for_name'] = heartForName;
          if (unlockAt != null) {
            sent['unlock_at'] ??= unlockAt.toUtc().toIso8601String();
          }
          final sid = sent['id'].toString();
          _freshHearts.add(sid);
          Timer(const Duration(milliseconds: 1200),
              () => _freshHearts.remove(sid));
        }
        _replaceOptimistic(tempId, sent);
        if (sent == null && mounted) {
          // Refused for good (I blocked them / not someone I know): say why
          // instead of promising a retry that can't work.
          final why = ApiService.lastSendRefusal;
          _showErrorSnack(why != null
              ? '$why.'
              : 'Message failed — tap the ! to retry.');
        }
      } catch (_) {
        _replaceOptimistic(tempId, null);
        if (mounted) _showErrorSnack('Failed to send — tap the ! to retry.');
      }
    }

    _outbox[tempId] = attempt;
    unawaited(attempt());
  }

  /// "Say hi" card for a brand-new conversation: the Aluta mark, a friendly
  /// line, and a one-tap starter that drops "Hi 👋" into the composer.
  Widget _emptyChatHello(ColorScheme scheme, bool isDark) {
    final who = _isGroup ? widget.groupTitle : _livePeerLabel;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 32),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 16),
      constraints: const BoxConstraints(maxWidth: 320),
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: isDark ? 0.86 : 0.92),
        borderRadius: BorderRadius.circular(Radii.xxl),
        border: Border.all(
            color: scheme.primary.withValues(alpha: isDark ? 0.28 : 0.14)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.4 : 0.10),
            blurRadius: Depth.lg,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(Radii.lg),
            child: Image.asset('assets/images/logo.png',
                width: 48,
                height: 48,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => Icon(Icons.chat_bubble_rounded,
                    size: 40, color: accentInk(scheme))),
          ),
          const SizedBox(height: 12),
          Text(
            _isGroup ? 'Welcome to $who' : 'Start your story with $who',
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w800,
                color: scheme.onSurface),
          ),
          const SizedBox(height: 6),
          Text(
            'Messages, songs and secret hearts you share will live here.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 14),
          Builder(builder: (_) {
            // The nudge follows the time of day (AlutaMood).
            final (label, hi) = AlutaMood.opener();
            return FilledButton.tonalIcon(
              onPressed: () {
                _ctrl.value = TextEditingValue(
                  text: hi,
                  selection: TextSelection.collapsed(offset: hi.length),
                );
                setState(() {});
              },
              icon: Text(hi.characters.last, style: const TextStyle(fontSize: 16)),
              label: Text(label),
            );
          }),
        ],
      ),
    );
  }

  void _onDownloadsChanged() => _progressRepaint();

  // Upload / download progress moves in 1% steps — on a fast link that is a
  // whole-chat repaint every frame. Progress repaints at most ~10× a second
  // (the newest value always shows: a trailing repaint follows the window).
  Timer? _progressGate;
  bool _progressDirty = false;

  void _progressRepaint() {
    if (!mounted) return;
    if (_progressGate != null) {
      _progressDirty = true;
      return;
    }
    setState(() {});
    _progressGate = Timer(const Duration(milliseconds: 100), () {
      _progressGate = null;
      if (_progressDirty) {
        _progressDirty = false;
        _progressRepaint();
      }
    });
  }

  void _onContactNamesChanged() {
    if (!mounted || !_isGroup) return;
    _publishMentionNames();
    setState(() {});
  }

  void _insertOptimistic(Map<String, dynamic> msg) {
    if (!mounted) return;
    setState(() => _messages.insert(0, msg));
    _scrollToBottom();
  }

  /// Rebuild hook for the part-file helper extensions, which can't call the
  /// protected [setState] directly. They mutate state inside [fn] and this
  /// triggers the repaint.
  void rebuildWith(void Function() fn) {
    if (!mounted) return;
    setState(fn);
  }

  // ── "Saved to device" memory (per attachment) ──────────────────────────────
  Future<void> _loadSavedMediaKeys() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList('chat_saved_media');
      if (list != null && list.isNotEmpty) {
        _savedMediaKeys.addAll(list);
        if (mounted) setState(() {});
      }
      for (final e in prefs.getStringList('chat_saved_media_refs') ??
          const <String>[]) {
        final i = e.indexOf('\u0001');
        if (i > 0) _savedMediaRefs[e.substring(0, i)] = e.substring(i + 1);
      }
    } catch (_) {}
    unawaited(_verifySavedMedia());
  }

  /// The song bubble's download arrow: gone once this device saved it (or
  /// it's my own song). Long-press → "Save to device" still saves a copy.
  VoidCallback? _songDownload(Map<String, dynamic> msg) {
    final key = msg['media_url'] as String?;
    final mine = msg['sender_id']?.toString() == _myId;
    if (mine || _savedMediaKeys.contains(key)) return null;
    return () => _saveMediaToDevice(msg); // marks it saved itself
  }

  /// A song bubble's label, tidied the same way it's named when saved
  /// ("Nandy - Asante_064918" → "Asante — Nandy"), so chat and playlist
  /// read alike.
  String _songLabel(Map<String, dynamic> msg) {
    final ta = _songTitleArtist(msg);
    if (ta == null) return (msg['media_name'] as String?) ?? 'Song';
    return ta.$2.isEmpty ? ta.$1 : '${ta.$1} — ${ta.$2}';
  }

  // Where each saved attachment landed (content uri / file path), when the
  // platform tells us — checked when the chat opens: a file deleted from
  // the phone gets its download arrow back (no stale "you have it").
  final Map<String, String> _savedMediaRefs = <String, String>{};
  String? _pendingSavedRef; // set by the savers, taken by _markMediaSaved

  /// After a successful save to Downloads: ask the native side where it
  /// landed (Android); desktop passes the chosen path directly.
  Future<void> _captureSavedRef([String? path]) async {
    if (path != null && path.isNotEmpty) {
      _pendingSavedRef = path;
      return;
    }
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      _pendingSavedRef =
          await _downloadsCh.invokeMethod<String>('lastSavedRef');
    } catch (_) {}
  }

  /// Saved files that have since been deleted from the phone → forgotten,
  /// so their download arrow comes back.
  static DateTime? _savedCheckedAt; // once per 10 min across chats

  Future<void> _verifySavedMedia() async {
    if (kIsWeb || _savedMediaRefs.isEmpty) return;
    final last = _savedCheckedAt;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 10)) {
      return;
    }
    _savedCheckedAt = DateTime.now();
    final gone = <String>[];
    for (final e in _savedMediaRefs.entries.toList()) {
      bool ok;
      try {
        ok = defaultTargetPlatform == TargetPlatform.android
            ? (await _downloadsCh
                    .invokeMethod<bool>('refExists', {'ref': e.value}) ??
                true)
            : await File(e.value).exists();
      } catch (_) {
        ok = true; // an older build without the check: leave it be
      }
      if (!ok) gone.add(e.key);
    }
    if (gone.isEmpty || !mounted) return;
    setState(() {
      _savedMediaKeys.removeAll(gone);
      for (final k in gone) {
        _savedMediaRefs.remove(k);
      }
    });
    await _persistSavedMedia();
  }

  Future<void> _persistSavedMedia() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final keep = _savedMediaKeys.toList();
      await prefs.setStringList(
          'chat_saved_media',
          keep.length > 500 ? keep.sublist(keep.length - 500) : keep);
      final kept = keep.toSet();
      await prefs.setStringList('chat_saved_media_refs', [
        for (final e in _savedMediaRefs.entries)
          if (kept.contains(e.key)) '${e.key}\u0001${e.value}',
      ]);
    } catch (_) {}
  }

  /// (A real method, so dispose can tell it's still ours.)
  void _mentionTap(String key) => _peekMention(key);

  void _markMediaSaved(String? key) {
    final ref = _pendingSavedRef;
    _pendingSavedRef = null;
    if (key == null || key.isEmpty) return;
    if (ref != null && ref.isNotEmpty) _savedMediaRefs[key] = ref;
    if (_savedMediaKeys.contains(key)) {
      unawaited(_persistSavedMedia());
      return;
    }
    _savedMediaKeys.add(key);
    if (mounted) setState(() {});
    unawaited(_persistSavedMedia());
  }

  // Swap a pending bubble for the real server message (success) or flag it
  // failed (so the tick slot shows a tappable retry). Dedupes if a poll already
  // pulled the real message in.
  void _replaceOptimistic(String tempId, Map<String, dynamic>? sent) {
    if (!mounted) return;
    setState(() {
      final idx = _messages.indexWhere((m) => m['id'] == tempId);
      if (sent != null) {
        _outbox.remove(tempId);
        if (idx != -1) _messages.removeAt(idx);
        if (!_messages.any((m) => m['id'] == sent['id'])) {
          _messages.insert(0, sent);
        }
      } else if (idx != -1) {
        _messages[idx]['status'] = 'failed';
      }
    });
    if (sent != null) {
      _saveMessagesCache();
      // Light whoosh once the message is actually sent (Message tones setting).
      KeystrokeSounds.instance.playSent();
    }
  }

  // Keep this chat in sync with the persistent upload manager: show in-flight
  // uploads (incl. ones started before navigating away), live progress, and
  // swap a finished upload's optimistic bubble for the real sent message.
  void _onUploadsChanged() {
    if (mounted) _syncUploads();
  }

  void _syncUploads() {
    if (!mounted) return;
    final key = _activeConvKey;
    var changed = false;
    for (final up in UploadManager.instance.active(key)) {
      if (!_messages.any((m) => m['id'] == up.optimistic['id'])) {
        _messages.insert(0, up.optimistic);
        changed = true;
      }
    }
    for (final d in UploadManager.instance.drainDone(key)) {
      final tempId = d['tempId'];
      final sent = d['sent'] as Map<String, dynamic>?;
      final i = _messages.indexWhere((m) => m['id'].toString() == tempId);
      if (i != -1) {
        _messages.removeAt(i);
        changed = true;
      }
      if (sent != null && !_messages.any((m) => m['id'] == sent['id'])) {
        _messages.insert(0, sent);
        changed = true;
      }
    }
    // Progress mutates the shared optimistic map in place, so rebuild whenever
    // this chat has a live upload, even with no structural change.
    if (changed) {
      setState(() {});
    } else if (UploadManager.instance.active(key).isNotEmpty) {
      _progressRepaint(); // progress only: throttled
    }
    if (changed) _saveMessagesCache();
  }

  // Re-run a failed send (tapped from the retry marker in the tick slot).
  void _retrySend(Map<String, dynamic> msg) {
    final tempId = msg['id']?.toString();
    if (tempId == null) return;
    // A media upload's retry lives in the manager (it survives navigation).
    final key = _activeConvKey;
    if (UploadManager.instance.has(key, tempId)) {
      setState(() => msg['status'] = 'sending');
      UploadManager.instance.retry(key, tempId);
      return;
    }
    final job = _outbox[tempId];
    if (job == null) return;
    setState(() => msg['status'] = 'sending');
    unawaited(job());
  }

  // ── Media sharing ───────────────────────────────────────────────────────
  /// Build a full URL from a relative attachment path (`/attachments/<id>`).
  String fullMediaUrl(String rel) =>
      rel.startsWith('http') ? rel : '$_apiBase$rel';

  bool get _isMobile =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  void _openAttachSheet() {
    // Dismiss the keyboard and open immediately — the menu reads the "+"
    // position live (see _showGeniePanel), so it follows the composer down as
    // the keyboard retracts instead of pinning to the raised spot.
    FocusScope.of(context).unfocus();

    // Run an action after closing the menu (the close plays the genie reverse).
    void act(VoidCallback fn) {
      Navigator.of(context).pop();
      fn();
    }

    _showGeniePanel(
      anchorKey: _attachBtnKey,
      label: 'Attach',
      builder: (ctx, anchor) {
        final topInset = MediaQuery.of(ctx).padding.top;
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: (anchor.top - topInset - 24).clamp(200.0, 560.0),
          ),
          child: AttachSheet(
            isMobile: _isMobile,
            compact: true,
            onGallery: () => act(() => _pickGalleryImages()),
            onVideo: () => act(_pickVideo),
            onMusic: () => act(_pickMusic),
            onCamera: () => act(() => _pickImage(ImageSource.camera)),
            onLocation: () => act(_shareLocation),
            onContact: () => act(_shareContact),
            onDocument: () => act(_pickDocument),
            onListenTogether: () => act(_startListenTogether),
            onPoll: _isGroup ? () => act(_openPollComposer) : null,
            onPickPhoto: (bytes, name) =>
                act(() => _previewAndSendImage(bytes, name, 'image/jpeg')),
          ),
        );
      },
    );
  }

  // ── Location share ─────────────────────────────────────────────────────────
  /// Share the user's current location as a `location` message (content is a
  /// small JSON `{lat,lng}`). Asks for permission at share time; the bubble
  /// renders a pin card with "Open in Maps".
  Future<void> _shareLocation() async {
    if (!_isMobile) {
      if (mounted) showToast(context, 'Location sharing is available on mobile');
      return;
    }
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        if (mounted) {
          showToast(context, 'Turn on location to share it',
              type: ToastType.info);
        }
        return;
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        if (mounted) {
          showToast(context, 'Location permission needed to share it',
              type: ToastType.info);
        }
        return;
      }
      // The card shows at once, spinning ("Finding where you are…"), and
      // fills in when the place is known — no silent wait after the tap.
      if (!mounted) return;
      final tempId = _newTempId();
      _insertOptimistic(_optimisticMsg(tempId, 'location', ''));
      void drop() {
        if (!mounted) return;
        setState(() => _messages.removeWhere((m) => m['id'] == tempId));
      }

      // A high-accuracy GPS fix can stall indoors, so try progressively: a
      // recent cached fix (instant), then a fresh high-accuracy one capped at
      // 12s, then a looser network fix. Whichever we end up with is sent.
      Position? pos;
      try {
        pos = await Geolocator.getLastKnownPosition();
      } catch (_) {}
      try {
        pos = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 12),
          ),
        );
      } on TimeoutException {
        // keep the cached fix if we have one
      } catch (_) {
        try {
          pos = await Geolocator.getCurrentPosition(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.medium,
              timeLimit: Duration(seconds: 8),
            ),
          );
        } catch (_) {}
      }

      if (pos == null) {
        drop();
        if (mounted) {
          showToast(context,
              'Could not get your location — move to open sky and retry',
              type: ToastType.error);
        }
        return;
      }
      // Where I am shows on the card while the address is looked up / sent.
      final fix = pos;
      void fill(String json) {
        if (!mounted) return;
        setState(() {
          final i = _messages.indexWhere((m) => m['id'] == tempId);
          if (i != -1) _messages[i]['content'] = json;
        });
      }

      fill(jsonEncode({'lat': fix.latitude, 'lng': fix.longitude}));

      // Best-effort reverse geocode to a readable address. Never blocks the
      // send — coordinates alone are enough if the geocoder is unavailable.
      String address = '';
      try {
        final marks = await geocoding
            .placemarkFromCoordinates(pos.latitude, pos.longitude)
            .timeout(const Duration(seconds: 5));
        if (marks.isNotEmpty) {
          final m = marks.first;
          address = [
            m.name,
            m.subLocality,
            m.locality,
            m.administrativeArea,
            m.country,
          ]
              .where((p) => p != null && p.trim().isNotEmpty)
              .map((p) => p!.trim())
              .toSet()
              .join(', ');
        }
      } catch (_) {}

      final payload = jsonEncode({
        'lat': fix.latitude,
        'lng': fix.longitude,
        if (address.isNotEmpty) 'address': address,
      });
      fill(payload);
      Map<String, dynamic>? sent;
      try {
        sent = await ApiService().sendMessage(
          widget.friendId,
          payload,
          messageType: 'location',
          conversationId: widget.conversationId,
        );
      } catch (_) {}
      if (!mounted) return;
      if (sent != null) {
        _replaceOptimistic(tempId, sent);
      } else {
        drop();
        final why = ApiService.lastSendRefusal;
        showToast(context, why ?? 'Could not send your location',
            type: ToastType.error);
      }
    } catch (_) {
      if (mounted) {
        // A card still waiting on this share mustn't spin forever.
        setState(() => _messages.removeWhere((m) =>
            m['__pending'] == true &&
            m['message_type'] == 'location' &&
            (m['id'] ?? '').toString().startsWith('tmp-')));
        showToast(context, 'Could not get your location',
            type: ToastType.error);
      }
    }
  }

  // ── Contact share ──────────────────────────────────────────────────────────
  /// Session cache of the phone book (names only) so re-opening the picker is
  /// instant after the first load.
  List<Contact>? _contactsCache;

  /// Pick a phone contact and share it as a `contact` message (content is JSON
  /// `{name, phone, phones}`). Uses an IN-APP picker that reads the phone book
  /// directly — NOT the OS "external pick" intent, which some OEMs (MIUI/Xiaomi)
  /// misroute to the file/document chooser. The picker opens instantly and loads
  /// names first (fast on large phone books); the chosen contact's number is
  /// fetched only on selection.
  Future<void> _shareContact() async {
    if (!_isMobile) {
      if (mounted) showToast(context, 'Contact sharing is available on mobile');
      return;
    }
    try {
      if (!await FlutterContacts.requestPermission(readonly: true)) {
        if (mounted) {
          showToast(context, 'Contacts permission needed to share a contact',
              type: ToastType.info);
        }
        return;
      }
      if (!mounted) return;
      // Opens immediately (spinner while it loads names only) — no UI freeze.
      final picked = await showAdaptiveSheet<Contact>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        // No theme outline — this sheet draws its own card.
        shape: const RoundedRectangleBorder(),
        builder: (ctx) => ContactPickerSheet(
          initial: _contactsCache,
          onLoaded: (list) => _contactsCache = list,
        ),
      );
      if (picked == null) return; // user backed out
      // The list was loaded names-only for speed — fetch THIS contact's
      // numbers now (a single fast lookup).
      var contact = picked;
      if (contact.phones.isEmpty) {
        final full =
            await FlutterContacts.getContact(picked.id, withProperties: true);
        if (full != null) contact = full;
      }
      final name = contact.displayName.trim();
      final phones = contact.phones
          .map((p) => p.number.trim())
          .where((n) => n.isNotEmpty)
          .toList();
      if (name.isEmpty && phones.isEmpty) {
        if (mounted) showToast(context, 'That contact had no details to share');
        return;
      }
      var phone = phones.isNotEmpty ? phones.first : '';
      // Multiple numbers → let the user pick which one to share.
      if (phones.length > 1 && mounted) {
        final chosen = await _chooseNumber(name, phones);
        if (chosen == null) return;
        phone = chosen;
      }
      final payload = jsonEncode({
        'name': name,
        'phone': phone,
        'phones': phones,
      });
      await _sendStructured('contact', payload);
    } catch (_) {
      if (mounted) {
        showToast(context, 'Could not share that contact',
            type: ToastType.error);
      }
    }
  }

  /// Send a structured (non-media) message — `location` / `contact` — whose
  /// JSON payload lives in `content`. Mirrors [_sendGif]'s optimistic insert.
  /// The one-tap answer under a status nudge: wave back, or — for a music
  /// status — say yes to listening together.
  Widget _statusNudgeAnswer(bool music, Color tint) {
    final label = music ? '🎧 Let\'s listen' : '👋 Wave back';
    final reply = music ? '🎧 Yes! Let\'s listen together' : '👋';
    return Material(
      color: tint.withValues(alpha: 0.14),
      shape: StadiumBorder(side: BorderSide(color: tint.withValues(alpha: 0.5))),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: () => _sendStructured('text', reply),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Text(label,
              style: TextStyle(
                  color: tint, fontWeight: FontWeight.w700, fontSize: 12.5)),
        ),
      ),
    );
  }

  Future<void> _sendStructured(String type, String content) async {
    try {
      final sent = await appBusy.run(() => ApiService().sendMessage(
            widget.friendId,
            content,
            messageType: type,
            conversationId: widget.conversationId,
          ));
      if (sent != null && mounted) {
        setState(() {
          if (!_messages.any((m) => m['id'] == sent['id'])) {
            _messages.insert(0, sent);
          }
        });
        _scrollToBottom();
        _saveMessagesCache();
      } else if (mounted) {
        showToast(context, ApiService.lastSendRefusal ?? 'Could not send',
            type: ToastType.error);
      }
    } catch (_) {
      if (mounted) showToast(context, 'Could not send', type: ToastType.error);
    }
  }

  /// Send a GIF sticker chosen from the GIF tab. The GIF lives on GIPHY's CDN,
  /// so we send its remote URL as an image message — no upload needed, and the
  /// bubble's CachedNetworkImage animates it. Closes the panel afterwards.
  Future<void> _sendGif(String url) async {
    setState(() => _showEmoji = false);
    try {
      final sent = await appBusy.run(() => ApiService().sendMessage(
            widget.friendId,
            '',
            messageType: 'image',
            mediaUrl: url,
            mediaName: 'sticker.gif',
            mediaMime: 'image/gif',
            conversationId: widget.conversationId,
          ));
      if (sent != null && mounted) {
        setState(() {
          if (!_messages.any((m) => m['id'] == sent['id'])) {
            _messages.insert(0, sent);
          }
        });
        _scrollToBottom();
        _saveMessagesCache();
      } else if (mounted) {
        showToast(context, ApiService.lastSendRefusal ?? 'Could not send GIF',
            type: ToastType.error);
      }
    } catch (_) {
      if (mounted) showToast(context, 'Could not send GIF', type: ToastType.error);
    }
  }

  /// Pick a video from the gallery and send it. Large clips are compressed
  /// on-device (mobile only) so they fit the upload cap; desktop/web fall back
  /// to the original and a clear message if it's still too big.
  Future<void> _pickVideo() async {
    try {
      // Several clips at once where the platform supports it; one otherwise.
      List<XFile> picked;
      try {
        picked = await ImagePicker().pickMultiVideo();
      } catch (_) {
        final one = await ImagePicker().pickVideo(source: ImageSource.gallery);
        picked = one == null ? const [] : [one];
      }
      if (picked.isEmpty) return;
      await _sendVideoBatch(picked);
    } catch (_) {
      if (mounted) {
        showToast(context, 'Could not pick video', type: ToastType.error);
      }
    }
  }

  /// Compress (mobile), cap-check and send a video FILE as a 'video' message.
  /// Shared by the gallery picker and the in-app camera (recorded clips).
  /// Several videos, one after another ("Video i of N"), each with its
  /// caption; ✕ stops the rest and says how many weren't sent. Gallery picks
  /// and videos shared into Aluta both come through here.
  Future<void> _sendVideoBatch(List<XFile> videos) async {
    final many = videos.length > 1;
    for (var i = 0; i < videos.length; i++) {
      if (!mounted) return;
      final sent = await _processAndSendVideo(videos[i],
          note: many ? 'Video ${i + 1} of ${videos.length}' : null);
      final left = videos.length - i - 1;
      if (!sent && left > 0) {
        if (mounted) {
          showToast(
              context,
              left == 1
                  ? "1 more video wasn't sent"
                  : "$left more videos weren't sent");
        }
        return;
      }
    }
  }

  /// A picked clip's first frame and "0:24 · 3.2 MB" (phones; elsewhere just
  /// the size). Never holds the caption bar up for long.
  Future<({Uint8List? thumb, String meta})> _videoPeek(
      String path, int size) async {
    Uint8List? thumb;
    int? ms;
    if (!kIsWeb && _isMobile && path.isNotEmpty) {
      try {
        thumb = await VideoCompress.getByteThumbnail(path, quality: 60)
            .timeout(const Duration(seconds: 3));
      } catch (_) {}
      try {
        final info = await VideoCompress.getMediaInfo(path)
            .timeout(const Duration(seconds: 3));
        ms = info.duration?.round();
      } catch (_) {}
    }
    final parts = <String>[
      if (ms != null && ms > 0)
        '${ms ~/ 60000}:${((ms ~/ 1000) % 60).toString().padLeft(2, '0')}',
      _fmtBytes(size),
    ];
    return (thumb: thumb, meta: parts.join(' · '));
  }

  /// True once it's on its way; false when the caption bar was cancelled (or
  /// it couldn't be sent) — a batch then stops.
  Future<bool> _processAndSendVideo(XFile x, {String? note}) async {
    try {
      final name0 = x.name;
      final ext =
          name0.contains('.') ? name0.split('.').last.toLowerCase() : 'mp4';
      String mime = ext == 'mov'
          ? 'video/quicktime'
          : (ext == 'webm' ? 'video/webm' : 'video/mp4');
      String filename = name0.isNotEmpty
          ? name0
          : 'video_${DateTime.now().millisecondsSinceEpoch}.mp4';

      List<int> bytes = await x.readAsBytes();
      if (bytes.isEmpty) {
        if (mounted) {
          showToast(context, 'Could not read video', type: ToastType.error);
        }
        return false;
      }
      if (!mounted) return false;
      // A caption, like a photo's — in the composer slot, Send or ✕ —
      // with the clip's first frame, its length and size.
      final peek = await _videoPeek(x.path, bytes.length);
      if (!mounted) return false;
      final caption = await _askFileCaption(filename,
          icon: Icons.videocam_rounded,
          note: note,
          thumb: peek.thumb,
          meta: peek.meta);
      if (caption == null || !mounted) return false;
      final cap = PlanLimits.instance.fileBytes; // my plan's size
      const compressAbove = 12 * 1024 * 1024;

      // Large clips: shrink on-device so they fit the cap (mobile native only).
      if (!kIsWeb && _isMobile && bytes.length > compressAbove) {
        if (mounted) showToast(context, 'Compressing video…');
        try {
          final info = await VideoCompress.compressVideo(
            x.path,
            quality: VideoQuality.MediumQuality,
            deleteOrigin: false,
            includeAudio: true,
          );
          final cf = info?.file;
          if (cf != null) {
            final cb = await cf.readAsBytes();
            if (cb.isNotEmpty && cb.length < bytes.length) {
              bytes = cb;
              mime = 'video/mp4';
              final dot = filename.lastIndexOf('.');
              filename =
                  '${dot > 0 ? filename.substring(0, dot) : filename}.mp4';
            }
          }
        } catch (_) {/* keep the original bytes on any failure */}
      }

      if (bytes.length > cap) {
        if (mounted) {
          showToast(context, 'Video is too large to send (${PlanLimits.instance.fileNote}).',
              type: ToastType.error);
        }
        return false;
      }
      await _uploadAndSend(
          bytes: bytes,
          filename: filename,
          mime: mime,
          type: 'video',
          caption: caption.trim(),
          // Big clips ride ephemeral: purged from the server once the
          // recipient caches them (GlimpseVideo caches on play) or after the
          // TTL, so a 200 MB video never lives on the server long-term.
          ephemeral: bytes.length > 15 * 1024 * 1024);
      return true;
    } catch (_) {
      if (mounted) {
        showToast(context, 'Could not send video', type: ToastType.error);
      }
      return false;
    } finally {
      try {
        await VideoCompress.deleteAllCache();
      } catch (_) {}
    }
  }

  // ── Send to Wallet Diary ─────────────────────────────────────────────────

  /// A text (a money SMS someone sent), a photo, or a PDF — the kinds My
  /// Wallet Diary reads. Photos and PDFs only where they can be read here.
  bool _walletCanTake(Map<String, dynamic> msg) {
    if (!WalletForward.ready) return false;
    final type = (msg['message_type'] ?? 'text').toString();
    if (type == 'text') {
      return WalletForward.looksLikeMoney(
          _stripQuote((msg['content'] as String?) ?? ''));
    }
    // Photos: Windows, Android and the web; PDFs where they can be read.
    if (type == 'image') return WalletForward.readsPhotos;
    if (type != 'file' || !WalletForward.readsFiles) return false;
    final mime = (msg['media_mime'] ?? '').toString().toLowerCase();
    final name = (msg['media_name'] ?? '').toString().toLowerCase();
    return mime == 'application/pdf' || name.endsWith('.pdf');
  }

  /// This group's (or, in a DM, our) Our Wallet Diary is on and I'm in it.
  bool get _sharedWalletReady {
    final s = _isGroup
        ? OurWalletService.groupStates.value[widget.conversationId]
        : OurWalletService.pairStates.value[widget.friendId];
    return s != null && s['enabled'] == true && s['am_in'] == true;
  }

  /// A receipt (photo / PDF) or money message → an entry in the shared
  /// wallet, filled in for the person to check and save.
  Future<void> _addToSharedWallet(Map<String, dynamic> msg) async {
    final type = (msg['message_type'] ?? 'text').toString();
    ParsedMessage? money;
    try {
      if (type == 'text') {
        money = await WalletForward.moneyFrom(
            text: _stripQuote((msg['content'] as String?) ?? ''));
      } else {
        final rel = (msg['media_url'] as String?) ?? '';
        if (rel.isEmpty) return;
        showToast(context, 'Reading the receipt…');
        // 🔒 A sealed file is opened on this device first.
        money = await WalletForward.moneyFromUrl(fullMediaUrl(rel));
      }
    } catch (_) {}
    if (!mounted) return;
    if (money == null) {
      showToast(context, "Couldn't find an amount in it — add it by hand in the wallet",
          type: ToastType.info);
    }
    final prefill = money == null ? null : WalletEntryPrefill.fromParsed(money);
    if (_isGroup) {
      await openGroupWallet(context, widget.conversationId!,
          groupTitle: widget.groupTitle, prefill: prefill);
    } else {
      await openPairWallet(context, widget.friendId,
          name: _livePeerLabel, prefill: prefill);
    }
  }

  Future<void> _sendToWalletDiary(Map<String, dynamic> msg) async {
    final type = (msg['message_type'] ?? 'text').toString();
    if (type == 'text') {
      WalletForward.text(_stripQuote((msg['content'] as String?) ?? ''));
      return;
    }
    final rel = (msg['media_url'] as String?) ?? '';
    if (rel.isEmpty) return;
    showToast(context, 'Opening it in your Wallet Diary…');
    try {
      // 🔒 A sealed file comes locked and is opened on this device.
      if (await WalletForward.sendUrl(fullMediaUrl(rel))) return;
    } catch (_) {}
    if (mounted) {
      showToast(context, "Couldn't open that for the Wallet Diary — try again",
          type: ToastType.error);
    }
  }

  Future<void> _pickDocument() async {
    try {
      final res = await FilePicker.pickFiles(
        allowMultiple: true, // ignore: deprecated_member_use
      );
      if (res == null || res.files.isEmpty) return;
      final single = res.files.length == 1;
      for (final f in res.files) {
        if (!mounted) break;
        // readAsBytes() supersedes the deprecated withData/.bytes pair: it
        // reads from the file path on native (no eager whole-file load) while
        // still returning the in-memory bytes on web. A read failure throws
        // and is caught by the surrounding try/catch below.
        final bytes = await f.readAsBytes();
        if (bytes.isEmpty) {
          if (mounted) {
            showToast(context, 'Could not read ${f.name}',
                type: ToastType.error);
          }
          continue;
        }
        final ext = (f.extension ?? '').toLowerCase();
        const imgExt = ['jpg', 'jpeg', 'png', 'gif', 'webp'];
        if (single && imgExt.contains(ext)) {
          // One photo gets the caption preview, so a document-picked photo
          // can still be sent with a message in a single bubble.
          await _previewAndSendImage(bytes, f.name, _mimeForExt(ext));
        } else {
          await _uploadAndSend(
            bytes: bytes,
            filename: f.name,
            mime: _mimeForExt(ext),
            type: imgExt.contains(ext) ? 'image' : 'file',
            // Big files are purged from the server once cached.
            ephemeral: bytes.length > 15 * 1024 * 1024,
          );
        }
      }
    } catch (_) {
      if (mounted) showToast(context, 'Could not pick file', type: ToastType.error);
    }
  }

  /// Send song files — pick several at once; each goes out as a playable song
  /// card (ephemeral on the server, cached on both phones), like sharing from
  /// the player. 15 MB per song.
  Future<void> _pickMusic() async {
    try {
      final res = await FilePicker.pickFiles(
        allowMultiple: true, // ignore: deprecated_member_use
        type: FileType.custom,
        allowedExtensions: ['mp3', 'm4a', 'aac', 'wav', 'ogg', 'opus', 'flac'],
      );
      if (res == null || res.files.isEmpty) return;
      var tooBig = 0;
      for (final f in res.files) {
        if (!mounted) break;
        final bytes = await f.readAsBytes();
        if (bytes.isEmpty) continue;
        if (bytes.length > 15 * 1024 * 1024) {
          tooBig++;
          continue;
        }
        final ext = (f.extension ?? '').toLowerCase();
        final dot = f.name.lastIndexOf('.');
        final label = (dot > 0 ? f.name.substring(0, dot) : f.name)
            .replaceAll('_', ' ')
            .trim();
        await _uploadAndSend(
          bytes: bytes,
          filename: f.name,
          mime: _songMime(ext),
          type: 'song',
          caption: label,
          ephemeral: true,
        );
      }
      if (tooBig > 0 && mounted) {
        showToast(
            context,
            tooBig == 1
                ? '1 song was over 15 MB and was skipped'
                : '$tooBig songs were over 15 MB and were skipped',
            type: ToastType.info);
      }
    } catch (_) {
      if (mounted) {
        showToast(context, 'Could not pick songs', type: ToastType.error);
      }
    }
  }

  String _songMime(String ext) {
    switch (ext) {
      case 'm4a':
      case 'aac':
        return 'audio/mp4';
      case 'wav':
        return 'audio/wav';
      case 'ogg':
      case 'opus':
        return 'audio/ogg';
      case 'flac':
        return 'audio/flac';
      default:
        return 'audio/mpeg';
    }
  }

  // ── Voice notes ─────────────────────────────────────────────────────────
  String get _voiceKey => _isGroup ? 'c$_cid' : 's${widget.friendId}';

  void _onPendingListen() {
    if (!mounted || _isGroup || pendingListenTogether.value != _voiceKey) {
      return;
    }
    pendingListenTogether.value = null;
    // Let the thread settle first (the song picker opens over it).
    // A song asked for (a music status's "Listen together") starts it.
    final title = pendingListenTitle;
    pendingListenTitle = null;
    Future.delayed(const Duration(milliseconds: 450), () {
      if (mounted) _startListenTogether(presetTitle: title);
    });
  }

  void _onPendingVoice() {
    if (!mounted || pendingVoiceReply.value != _voiceKey) return;
    pendingVoiceReply.value = null;
    if (!kIsWeb && !_isRecording) {
      // Let the thread settle (and the mic permission prompt show over it).
      Future.delayed(const Duration(milliseconds: 450), () {
        if (mounted && !_isRecording) _startRecording();
      });
    }
  }

  Future<void> _startRecording() async {
    try {
      if (!await _recorder.hasPermission()) {
        if (mounted) {
          showToast(context, 'Microphone permission needed',
              type: ToastType.error);
        }
        return;
      }
      // A temp file on devices; in memory in a browser (VoiceRec).
      await VoiceRec.start(_recorder, 'voice');
      _recordMs = 0;
      _recordMsVN.value = 0;
      // Recording over music → remember the song for the note's caption.
      _recordSong = _nowPlayingTitle();
      if (!mounted) return;
      setState(() => _isRecording = true);
      // Tell peers I'm recording (refreshed so their indicator stays alive).
      _iTyping = false;
      _sendPresence('recording');
      _recordPresenceTimer?.cancel();
      _recordPresenceTimer = Timer.periodic(
          const Duration(seconds: 2), (_) => _sendPresence('recording'));
      _recordTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
        if (!mounted) return;
        _recordMs += 200;
        _recordMsVN.value = _recordMs;
        // A heart's voice clip is short: it seals itself at one minute.
        if (_heartMode && _recordMs >= _kHeartVoiceMaxMs) {
          _stopAndSendRecording();
        }
        // A voice hello is a few seconds, by design.
        if (_helloMode && _recordMs >= _kVoiceHelloMaxMs) {
          _stopAndSendRecording();
        }
      });
    } catch (_) {
      if (mounted) showToast(context, 'Could not start recording', type: ToastType.error);
    }
  }

  Future<void> _cancelRecording() async {
    _recordTimer?.cancel();
    _recordPresenceTimer?.cancel();
    try {
      await VoiceRec.discard(await _recorder.stop());
    } catch (_) {}
    if (mounted) {
      setState(() {
        _isRecording = false;
        _recordMs = 0;
        _helloMode = false;
        if (_pendingBed?['kind'] == 'voice') _pendingBed = null;
      });
    }
  }

  Future<void> _stopAndSendRecording() async {
    _recordTimer?.cancel();
    _recordPresenceTimer?.cancel();
    final durationMs = _recordMs;
    final hello = _helloMode;
    setState(() {
      _isRecording = false;
      _helloMode = false;
    });
    try {
      final path = await _recorder.stop();
      if (path == null) return;
      final bytes = await VoiceRec.bytesOf(path);
      await VoiceRec.discard(path);
      if (bytes.isEmpty || durationMs < 700) {
        if (mounted) showToast(context, 'Hold longer to record');
        return;
      }
      // Writing a heart → the recording goes INSIDE it, not out as a note.
      if (_heartMode) {
        rebuildWith(() => _heartAttach = _HeartAttach(
            bytes: bytes,
            name: 'heart_voice_$durationMs.${VoiceRec.ext}',
            mime: VoiceRec.mime,
            kind: 'voice',
            durationMs: durationMs));
        if (mounted) {
          showToast(context, 'Voice clip sealed in your heart 🎤💌');
        }
        _recordSong = null;
        return;
      }
      // A song from Our Playlist going softly under it (missed-call note).
      final bed = (!hello && _pendingBed?['kind'] == 'voice')
          ? _pendingBed
          : null;
      if (bed != null) rebuildWith(() => _pendingBed = null);
      await _uploadAndSend(
        bytes: bytes,
        filename: 'voice_$durationMs.${VoiceRec.ext}',
        mime: VoiceRec.mime,
        type: 'audio',
        durationMs: durationMs,
        caption: hello
            ? _kVoiceHello
            : bed != null
                ? '🎵 with “${_clip(sharedTrackNames(bed, playlistNotifier.value).$1, 48)}”'
                : _voiceMusicCaption(),
        meta: _metaFor(bed: bed),
      );
      _recordSong = null;
    } catch (_) {
      if (mounted) showToast(context, 'Could not send recording', type: ToastType.error);
    } finally {
      if (mounted) setState(() => _recordMs = 0);
    }
  }

  // One persisted-file future per image URL (memoised so rebuilds don't
  // re-download or flicker). Persisting the moment a bubble renders is what
  // lets images survive the server's store-and-forward purge.
  final Map<String, Future<File?>> _imgFileCache = {};

  // A fixed-width portrait thumbnail for the image+caption card.
  Widget _imageThumb(String url, double w, double ar) {
    return GestureDetector(
      onTap: () => _openImageViewer(url),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(Radii.lg),
        child: SizedBox(
          width: w,
          child: AspectRatio(aspectRatio: ar, child: _imageData(url)),
        ),
      ),
    );
  }

  // In-body photo viewer state (fills only the conversation card so the
  // header + composer stay live and the user can keep typing / replying).
  List<String>? _viewerImages;

  // Songs / Media / Links / Docs browser, shown inside the chat panel (under
  // the conversation header, above the composer) like the photo viewer.
  Widget? _mediaBrowser;
  // The history the open browser was built from (for "Show in chat").
  List<Map<String, dynamic>> _browserMsgs = const [];

  // One door, both ways: the panel slides in from the left (the way the
  // back arrow points) with a fade, and leaves back out through the same
  // side — the exit is the entry played in reverse, never a snap.
  AnimationController? _browserAnimMade;
  AnimationController get _browserAnim =>
      _browserAnimMade ??= (AnimationController(
      vsync: this,
      duration: Motion.emphasized,
      reverseDuration: Motion.standard));
  late final Animation<double> _browserIn = CurvedAnimation(
      parent: _browserAnim,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic);
  bool _browserClosing = false;
  Key? _browserKey;

  /// [instant]: already off screen (swiped away) — just remove it.
  void _closeMediaBrowser({bool instant = false}) {
    if (_mediaBrowser == null) return;
    chatMediaOpen.value = false;
    void remove() {
      if (!mounted) return;
      setState(() {
        _mediaBrowser = null;
        _browserMsgs = const [];
        _browserKey = null;
        _browserClosing = false;
      });
    }
    if (instant) {
      _browserAnim.value = 0;
      remove();
      return;
    }
    if (_browserClosing) return;
    _browserClosing = true;
    _browserAnim.reverse().whenComplete(() {
      if (_browserClosing) remove();
    });
  }

  // From the viewer opened out of the browser: close both, land on the message.
  void _showViewerItemInChat(Map<String, dynamic> msg) {
    final id = msg['id']?.toString() ?? '';
    final src = _browserMsgs;
    _closeViewer();
    _closeMediaBrowser();
    _jumpFromBrowser(id, src);
  }

  // A shared song row in the browser plays right there, with the same player
  // the chat bubble uses.
  Widget _browserSongPlayer(Map<String, dynamic> msg) {
    final scheme = Theme.of(context).colorScheme;
    final rel = (msg['media_url'] as String?) ?? '';
    final isMe = msg['sender_id']?.toString() == _myId;
    return _SongBubble(
      assetId: SongCache.assetId(rel),
      url: fullMediaUrl(rel),
      title: _songLabel(msg),
      fileName: msg['media_name'] as String?,
      mime: msg['media_mime'] as String?,
      isMe: isMe,
      accent: scheme.primary,
      onColor: scheme.onSurface,
      onDownload: _songDownload(msg),
    );
  }
  List<Map<String, dynamic>?> _viewerMsgs = const <Map<String, dynamic>?>[];
  List<ImageProvider> _viewerProviders = const <ImageProvider>[];
  int _viewerIndex = 0;
  bool _viewerChrome = true;
  PageController? _viewerPageCtrl;
  // Interactive swipe/drag-to-dismiss for the in-thread media viewer: the
  // stage follows the finger (or a desktop click-drag) down and fades, then
  // settles smoothly — a spring back up, or a slide off — instead of a flip.
  double _viewerDragDy = 0;
  AnimationController? _viewerDismissCtrl;
  // Anchors the attach menu so it rises out of the composer's "+" button.
  final GlobalKey _attachBtnKey = GlobalKey();

  Future<void> _openImageViewer(String tappedUrl,
      {List<Map<String, dynamic>>? source}) async {
    // Gather EVERY image shared in this thread (chronological order) so the
    // viewer is a swipeable gallery, not a single photo. Opening any image lets
    // the user page left/right through all of them, pinch-zoom each, and save.
    final images = <String>[];
    final imgMsgs = <Map<String, dynamic>?>[];
    for (final m in source ?? _messages) {
      final t = (m['message_type'] as String?);
      // The gallery now scrolls through photos AND videos (chronological).
      if (t == 'image' || t == 'video') {
        final rel = (m['media_url'] as String?) ?? '';
        // (A sealed one this device couldn't open has nothing to show.)
        final locked = m['media_mime'] == SealMedia.uploadMime &&
            !SealMedia.isSealed(rel);
        if (rel.isNotEmpty && !locked) {
          images.add(fullMediaUrl(rel));
          imgMsgs.add(m);
        }
      }
    }
    if (!images.contains(tappedUrl)) {
      images.insert(0, tappedUrl);
      imgMsgs.insert(0, null);
    }
    var initial = images.indexOf(tappedUrl);
    if (initial < 0) initial = 0;
    // Resolve each image to its on-device copy (cache-first) so the viewer and
    // download keep working after the server purges the bytes. The tapped image
    // is fetched if still missing; others use whatever is already cached.
    final providers = <ImageProvider>[];
    for (final u in images) {
      File? f;
      if (!kIsWeb) {
        try {
          f = (u == tappedUrl)
              ? await MediaStore.instance.getFile(u, mediaAuthHeaders(u))
              : await MediaStore.instance.cached(u);
        } catch (_) {}
      }
      providers.add(f != null
          ? cappedImage(FileImage(f))
          : authNetworkImageProvider(u, mediaAuthHeaders(u)));
    }
    if (!mounted) return;
    _viewerPageCtrl?.dispose();
    _viewerPageCtrl = PageController(initialPage: initial);
    setState(() {
      _viewerImages = images;
      _viewerMsgs = imgMsgs;
      _viewerProviders = providers;
      _viewerIndex = initial;
      _viewerChrome = true;
    });
  }

  void _closeViewer() {
    if (_viewerImages == null) return;
    setState(() {
      _viewerImages = null;
      _viewerMsgs = const <Map<String, dynamic>?>[];
      _viewerProviders = const <ImageProvider>[];
      _viewerDragDy = 0;
    });
  }

  // True when the media at viewer index [i] is a video (so the chrome can offer
  // the "watch fullscreen" control that opens the immersive theater player).
  bool _viewerIsVideo(int i) {
    final m = (i >= 0 && i < _viewerMsgs.length) ? _viewerMsgs[i] : null;
    return (m?['message_type'] as String?) == 'video';
  }

  // Release of a downward drag: animate the stage the rest of the way off to
  // close, or spring it back up — a smooth settle, never an instant flip.
  void _settleViewerDrag(bool close) {
    final ctrl = _viewerDismissCtrl;
    final startDy = _viewerDragDy;
    final target = close ? MediaQuery.of(context).size.height : 0.0;
    if (ctrl == null) {
      setState(() => _viewerDragDy = 0);
      if (close) _closeViewer();
      return;
    }
    ctrl
      ..stop()
      ..duration = Duration(milliseconds: close ? 200 : 260);
    final anim = Tween<double>(begin: startDy, end: target).animate(
        CurvedAnimation(
            parent: ctrl,
            curve: close ? Curves.easeInCubic : Curves.easeOutCubic));
    void tick() {
      if (mounted) setState(() => _viewerDragDy = anim.value);
    }
    anim.addListener(tick);
    ctrl.reset();
    ctrl.forward().whenComplete(() {
      anim.removeListener(tick);
      if (close) _closeViewer();
      if (mounted) setState(() => _viewerDragDy = 0);
    });
  }

  // A left/right page chevron for the media viewer (desktop/tablet friendly;
  // also handy on phones). Hidden at the ends and when chrome is tucked away.
  Widget _viewerArrow(IconData icon, bool enabled, VoidCallback onTap) {
    if (!enabled) return const SizedBox(width: 40);
    return IgnorePointer(
      ignoring: !_viewerChrome,
      child: AnimatedOpacity(
        opacity: _viewerChrome ? 1.0 : 0.0,
        duration: Motion.quick,
        child: Material(
          color: Colors.black.withAlpha(90),
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Icon(icon, color: Colors.white, size: 28),
            ),
          ),
        ),
      ),
    );
  }

  // Web: files pasted via the browser paste event arrive here already as
  // bytes (no file paths on the web). Routes them the same way as a native
  // file paste: images go through the preview, other files through the caption
  // bar + upload, with only the first file prompting for a caption.
  Future<void> _onWebPaste(List<webpaste.PastedFile> files) async {
    if (!mounted || files.isEmpty) return;
    const imgExt = ['jpg', 'jpeg', 'png', 'gif', 'webp'];
    final fileCap = PlanLimits.instance.fileBytes; // my plan's size
    const ephemeralOver = 15 * 1024 * 1024;
    // Photos go together, after the files, as one "Photo i of N" batch.
    final photos =
        <({Future<Uint8List> Function() load, String name, String mime})>[];
    var asked = false; // the first FILE (not photo) gets the caption sheet
    for (var i = 0; i < files.length; i++) {
      if (!mounted) return;
      final f = files[i];
      final bytes = f.bytes;
      if (bytes.isEmpty) continue;
      final name = f.name;
      final ext =
          name.contains('.') ? name.split('.').last.toLowerCase() : '';
      final isImage =
          f.mime.startsWith('image/') || imgExt.contains(ext);
      if (isImage) {
        final mime = f.mime.isNotEmpty ? f.mime : _mimeForExt(ext);
        photos.add((load: () async => bytes, name: name, mime: mime));
        continue;
      }
      if (bytes.length > fileCap) {
        if (mounted) {
          showToast(context, '"$name" is too large to send (${PlanLimits.instance.fileNote}).',
              type: ToastType.error);
        }
        continue;
      }
      String? caption = '';
      if (!asked) {
        asked = true;
        caption = await _askFileCaption(name);
        if (caption == null) return; // cancelled the whole paste
      }
      final mime = f.mime.isNotEmpty ? f.mime : _mimeForExt(ext);
      await _uploadAndSend(
        bytes: bytes,
        filename: name,
        mime: mime,
        type: 'file',
        caption: caption,
        ephemeral: bytes.length > ephemeralOver,
      );
    }
    if (photos.isNotEmpty) await _sendPhotoBatch(photos);
  }

  // A compact sheet to add a caption before sending a pasted file. Returns the
  // caption (possibly empty) on Send, or null if cancelled/dismissed.
  // Shows an inline caption bar inside the chat view and resolves once the
  // user taps Send (returns the caption, possibly empty) or Cancel (null).
  Future<String?> _askFileCaption(String filename,
      {IconData icon = Icons.insert_drive_file_rounded,
      String? note,
      Uint8List? thumb,
      String? meta}) async {
    // One at a time: a second request (another paste, a video) waits for the
    // caption in progress — it never cancels it.
    while (_captionCompleter != null && !_captionCompleter!.isCompleted) {
      await _captionCompleter!.future;
      if (!mounted) return null;
    }
    final ctrl = TextEditingController();
    final completer = Completer<String?>();
    if (mounted) {
      setState(() {
        _captionFileName = filename;
        _captionIcon = icon;
        _captionNote = note;
        _captionThumb = thumb;
        _captionMeta = meta;
        _captionCtrl = ctrl;
        _captionCompleter = completer;
      });
    }
    final result = await completer.future;
    if (mounted) {
      setState(() {
        _captionFileName = null;
        _captionThumb = null;
        _captionMeta = null;
        _captionCtrl = null;
        _captionCompleter = null;
      });
      // The caption bar is still on screen until this frame is built.
      WidgetsBinding.instance.addPostFrameCallback((_) => ctrl.dispose());
    } else {
      ctrl.dispose();
    }
    return result;
  }

  void _submitFileCaption() {
    final c = _captionCompleter;
    if (c == null || c.isCompleted) return;
    c.complete(_captionCtrl?.text ?? '');
  }

  void _cancelFileCaption() {
    final c = _captionCompleter;
    if (c == null || c.isCompleted) return;
    c.complete(null);
  }

  // In-body photo viewer: fills ONLY the conversation card (header + composer
  // stay live), so the user can keep typing / reply while the photo is open.
  // Tap toggles the top bar; swipe pages; pinch zooms.
  Widget _buildInlineViewer() {
    final imgs = _viewerImages;
    if (imgs == null || imgs.isEmpty) return const SizedBox.shrink();
    final accent = Theme.of(context).colorScheme.primary;
    final i = _viewerIndex.clamp(0, imgs.length - 1);
    final msg = (i < _viewerMsgs.length) ? _viewerMsgs[i] : null;
    final name = _viewerSenderName(i);
    final avRel = _viewerSenderAvatar(i);
    final av = avRel.isEmpty
        ? ''
        : (avRel.startsWith('http') ? avRel : fullMediaUrl(avRel));
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final stageColor = isDark ? Colors.black : Colors.white;
    void toggle() => setState(() => _viewerChrome = !_viewerChrome);
    final dragProg = (_viewerDragDy / 400).clamp(0.0, 1.0);
    final stageScale = 1 - dragProg * 0.06;
    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // The stage follows the finger (or a desktop click-drag) straight down
        // and fades as it goes, then settles smoothly on release — a spring
        // back up, or a slide the rest of the way off to close.
        onVerticalDragUpdate: (d) {
          final next = _viewerDragDy + d.delta.dy;
          setState(() => _viewerDragDy = next < 0 ? 0 : next);
        },
        onVerticalDragEnd: (d) {
          final v = d.primaryVelocity ?? 0;
          _settleViewerDrag(_viewerDragDy > 140 || v > 700);
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: ColoredBox(
                color: stageColor.withValues(alpha: 1 - dragProg * 0.92),
              ),
            ),
            Transform.translate(
              offset: Offset(0, _viewerDragDy),
              child: Transform.scale(
                scale: stageScale,
                child: Stack(
                  children: [
            PhotoViewGallery.builder(
              pageController: _viewerPageCtrl,
              itemCount: imgs.length,
              onPageChanged: (p) => setState(() => _viewerIndex = p),
              backgroundDecoration:
                  const BoxDecoration(color: Colors.transparent),
              loadingBuilder: (_, _) => Center(
                child: SizedBox(
                  width: 28,
                  height: 28,
                  child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: isDark ? Colors.white : accent),
                ),
              ),
              builder: (ctx2, p) {
                final vm = p < _viewerMsgs.length ? _viewerMsgs[p] : null;
                final isVideo =
                    (vm?['message_type'] as String?) == 'video';
                if (isVideo) {
                  return PhotoViewGalleryPageOptions.customChild(
                    child: _GalleryVideo(
                        key: ValueKey('galvid-${imgs[p]}'), url: imgs[p]),
                    minScale: PhotoViewComputedScale.contained,
                    maxScale: PhotoViewComputedScale.contained * 2,
                    initialScale: PhotoViewComputedScale.contained,
                    onTapUp: (_, _, _) => toggle(),
                  );
                }
                return PhotoViewGalleryPageOptions(
                  imageProvider: _viewerProviders[p],
                  minScale: PhotoViewComputedScale.contained,
                  maxScale: PhotoViewComputedScale.covered * 3,
                  initialScale: PhotoViewComputedScale.contained,
                  onTapUp: (_, _, _) => toggle(),
                );
              },
            ),
            // Top bar (sender · time · reply · save · close).
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: IgnorePointer(
                ignoring: !_viewerChrome,
                child: AnimatedOpacity(
                  opacity: _viewerChrome ? 1.0 : 0.0,
                  duration: Motion.quick,
                  child: Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.black.withAlpha(180),
                          Colors.black.withAlpha(0),
                        ],
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(6, 8, 4, 16),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(1.6),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(color: accent, width: 1.6),
                            ),
                            child: CircleAvatar(
                              radius: 15,
                              backgroundColor: Colors.white24,
                              backgroundImage: av.isNotEmpty
                                  ? authNetworkImageProvider(
                                      av, mediaAuthHeaders(av), cacheSize: 96)
                                  : null,
                              child: av.isEmpty
                                  ? Text(
                                      name.isNotEmpty
                                          ? name[0].toUpperCase()
                                          : '?',
                                      style: TextStyle(
                                          color: readableOn(accent),
                                          fontWeight: FontWeight.bold))
                                  : null,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  name.isEmpty ? 'Photo' : name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 14),
                                ),
                                Text(
                                  _viewerSentTime(i),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      color: Colors.white.withAlpha(180),
                                      fontSize: 11),
                                ),
                              ],
                            ),
                          ),
                          if (msg != null && _viewerIsVideo(i))
                            IconButton(
                              tooltip: 'Watch fullscreen',
                              onPressed: () => _openVideo(imgs[i], msg),
                              icon: const Icon(Icons.fullscreen_rounded,
                                  color: Colors.white),
                            ),
                          if (msg != null && _mediaBrowser != null)
                            IconButton(
                              tooltip: 'Show in chat',
                              onPressed: () => _showViewerItemInChat(msg),
                              icon: const Icon(Icons.forum_outlined,
                                  color: Colors.white),
                            ),
                          IconButton(
                            tooltip: 'Reply',
                            onPressed: msg == null
                                ? null
                                : () {
                                    setState(() => _replyTo = msg);
                                    _closeViewer();
                                    _closeMediaBrowser();
                                    FocusScope.of(context)
                                        .requestFocus(FocusNode());
                                  },
                            icon: const Icon(Icons.reply_rounded,
                                color: Colors.white),
                          ),
                          IconButton(
                            tooltip: 'Save',
                            onPressed: () {
                              if (msg != null) {
                                _saveMediaToDevice(msg);
                              } else {
                                _saveImage(imgs[i]);
                              }
                            },
                            icon: const Icon(Icons.download_rounded,
                                color: Colors.white),
                          ),
                          IconButton(
                            tooltip: 'Close',
                            onPressed: _closeViewer,
                            icon: const Icon(Icons.close_rounded,
                                color: Colors.white),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // Left / right page arrows (tap to page through the media).
            if (imgs.length > 1) ...[
              Positioned(
                left: 4,
                top: 0,
                bottom: 0,
                child: Center(
                  child: _viewerArrow(
                    Icons.chevron_left_rounded,
                    i > 0,
                    () => _viewerPageCtrl?.previousPage(
                        duration: Motion.standard,
                        curve: Curves.easeOut),
                  ),
                ),
              ),
              Positioned(
                right: 4,
                top: 0,
                bottom: 0,
                child: Center(
                  child: _viewerArrow(
                    Icons.chevron_right_rounded,
                    i < imgs.length - 1,
                    () => _viewerPageCtrl?.nextPage(
                        duration: Motion.standard,
                        curve: Curves.easeOut),
                  ),
                ),
              ),
            ],
            // Position counter.
            if (imgs.length > 1)
              Positioned(
                bottom: 12,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: _viewerChrome ? 1.0 : 0.0,
                    duration: Motion.quick,
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.black.withAlpha(120),
                          borderRadius: BorderRadius.circular(Radii.xl),
                        ),
                        child: Text('${i + 1} of ${imgs.length}',
                            style: const TextStyle(
                                color: Colors.white, fontSize: 13)),
                      ),
                    ),
                  ),
                ),
              ),
            // Pinned Keepsake "Keep" chip — follows the chrome toggle so it
            // clears away with the top bar when you tap to admire the photo
            // unobstructed, and returns with the rest of the controls.
            if (_canHarmony && msg != null)
              Positioned(
                right: 14,
                bottom: imgs.length > 1 ? 46 : 16,
                child: IgnorePointer(
                  ignoring: !_viewerChrome,
                  child: AnimatedOpacity(
                    opacity: _viewerChrome ? 1.0 : 0.0,
                    duration: Motion.quick,
                    child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: () => _keepsakeMessage(msg),
                    borderRadius: BorderRadius.circular(Radii.xxl),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 9),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(Radii.xxl),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.3),
                            blurRadius: Depth.sm,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.auto_awesome_rounded,
                              size: 16, color: Colors.white),
                          SizedBox(width: 6),
                          Text('Keep',
                              style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13)),
                        ],
                      ),
                    ),
                  ),
                ),
                  ),
                ),
              ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Native channel that writes a file straight into the public Downloads
  // folder (Android only), bypassing the system "Save to" picker.
  static const _downloadsCh = MethodChannel('aluta/downloads');

  /// Android only: save [data] directly into the device's Downloads folder via
  /// the native MediaStore channel. Returns a label like "Download/song.apk"
  /// on success, or null if it couldn't (the caller then shows the Save
  /// dialog). On iOS / desktop / web this returns null (no public Downloads).
  Future<String?> _saveToDownloads(Uint8List data, String fname) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    // MediaStore display names can't contain path separators.
    final safe = fname.replaceAll(RegExp(r'[\\/]+'), '_').trim();
    File? tmp;
    try {
      // Android 10+ uses MediaStore (no permission). Android 9 and below write
      // straight to the public Downloads dir, which needs WRITE_EXTERNAL_STORAGE
      // — request it, and if the user declines, fall back to the Save dialog.
      final sdk = await _downloadsCh.invokeMethod<int>('sdkInt') ?? 0;
      if (sdk > 0 && sdk < 29) {
        final st = await Permission.storage.request();
        if (!st.isGranted) return null;
      }
      final dir = await getTemporaryDirectory();
      tmp = File(
          '${dir.path}/dl_${DateTime.now().millisecondsSinceEpoch}_$safe');
      await tmp.writeAsBytes(data, flush: true);
      return await _downloadsCh.invokeMethod<String>('saveToDownloads', {
        'srcPath': tmp.path,
        'fileName': safe.isEmpty ? 'aluta_file' : safe,
        'mimeType': null, // let the native side infer from the extension
      });
    } catch (_) {
      return null;
    } finally {
      try {
        await tmp?.delete();
      } catch (_) {}
    }
  }

  // ── Message actions ───────────────────────────────────────────────────────

  /// Group → DM: open my chat with the sender, their group message waiting
  /// in the reply bar so the answer lands quoted and private.
  void _replyPrivately(Map<String, dynamic> msg) {
    final sm = (msg['sender'] as Map?) ?? const {};
    final sid = int.tryParse(msg['sender_id']?.toString() ?? '');
    if (sid == null) return;
    _openDmWith(sid, (sm['username'] ?? 'Friend').toString(),
        (sm['phone'] ?? '').toString(), (sm['avatar_url'] ?? '').toString(),
        replyTo: Map<String, dynamic>.from(msg));
  }

  void _showMessageMenu(BuildContext context, Map<String, dynamic> msg,
      {Offset? anchor}) {
    final isMe = msg['sender_id'].toString() == _myId;
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;

    final reactions = _reactionOrder();
    // Press-and-slide: the long-press that opened this menu can pick an
    // emoji by sliding onto it and letting go.
    _ReactSlide.pick = (e) {
      _ReactSlide.closeMenu?.call();
      _addReaction(msg, e);
    };

    final softShadow = <BoxShadow>[
      BoxShadow(
        color: Colors.black.withValues(alpha: isDark ? 0.55 : 0.20),
        blurRadius: Depth.xl,
        offset: const Offset(0, 14),
      ),
    ];

    // Capture the pressed bubble's on-screen rect so the spotlight keeps that
    // one bubble crisp while everything else is dimmed/blurred.
    Rect? bubbleRect;
    final box = _msgKeys[msg['id'].toString()]
        ?.currentContext
        ?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      bubbleRect = box.localToGlobal(Offset.zero) & box.size;
    }

    Widget reactionBar(BuildContext ctx) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.alphaBlend(
                  scheme.primary.withValues(alpha: isDark ? 0.10 : 0.06),
                  scheme.surface),
              scheme.surface,
            ],
          ),
          borderRadius: BorderRadius.circular(30),
          border: Border.all(
              color: scheme.outlineVariant
                  .withValues(alpha: isDark ? 0.45 : 0.30),
              width: 1),
          boxShadow: softShadow,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < reactions.length; i++)
              // The strip unrolls: each emoji pops in a beat after the last
              // (phones too), instead of the whole row snapping on.
              TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: Duration(milliseconds: 180 + 40 * i),
                curve: Curves.easeOutBack,
                builder: (_, t, child) => Opacity(
                  opacity: t.clamp(0.0, 1.0),
                  child: Transform.scale(scale: 0.4 + 0.6 * t, child: child),
                ),
                child: _ReactionButton(
                  emoji: reactions[i],
                  onTap: () {
                    Navigator.pop(ctx);
                    _addReaction(msg, reactions[i]);
                  },
                ),
              ),
          ],
        ),
      );
    }

    List<_MenuAction> buildFull(BuildContext ctx) {
      // A 🔒 copy this phone couldn't open is treated like a tombstone: no
      // reply / copy / forward of the placeholder text.
      final deleted = msg['is_deleted'] == true ||
          msg['seal_state'] != null ||
          // (sealed media this device can't open: same)
          (msg['media_mime'] == SealMedia.uploadMime &&
              !SealMedia.isSealed(msg['media_url'] as String?));
      final isTextMsg = (msg['message_type'] ?? 'text') == 'text';
      final isHeart = (msg['message_type'] ?? 'text') == 'heart';
      // A sent heart nobody has opened yet can still be taken back.
      final heartUnopened = isHeart &&
          (msg['opened_at'] ?? '').toString().isEmpty &&
          _heartOpens(msg).isEmpty;
      final hasMedia = (msg['message_type'] ?? 'text') != 'text' &&
          (msg['media_url'] as String? ?? '').isNotEmpty;
      // Harmony / Our Space actions sit at the TOP of the menu (only when the
      // two are bonded), with the usual chat actions below. A song can also be
      // dedicated or pinned into the shared playlist straight from its bubble.
      final canKeep = _canHarmony;
      final isSong = (msg['message_type'] ?? 'text') == 'song';
      final harmony = <_MenuAction>[];
      if (canKeep && !deleted) {
        harmony.add(_MenuAction('keepsake', Icons.auto_awesome_rounded,
            'Keepsake', () {
          Navigator.pop(ctx);
          _keepsakeMessage(msg);
        }));
        if (isSong) {
          harmony.add(_MenuAction('dedicate', Icons.favorite_rounded,
              'Dedicate', () {
            Navigator.pop(ctx);
            _dedicateSong(msg);
          }, color: scheme.primary));
          harmony.add(_MenuAction('addpl', Icons.playlist_add_rounded,
              'Add to Our Playlist', () {
            Navigator.pop(ctx);
            _addSongToPlaylist(msg);
          }));
        }
      }
      final rest = <_MenuAction>[
        // A heart locked for me (meant for another member) isn't mine to answer.
        if (isHeart && !isMe && !deleted && !_heartLockedForMe(msg))
          _MenuAction('heartback', Icons.favorite_rounded, 'Send a heart back',
              () {
            Navigator.pop(ctx);
            _startHeartBack(msg);
          }, short: 'Heart back', color: scheme.primary),
        if (isHeart && isMe && heartUnopened && !deleted)
          _MenuAction('takeback', Icons.undo_rounded, 'Take back (unopened)',
              () {
            Navigator.pop(ctx);
            _takeBackHeart(msg);
          }, short: 'Take back'),
        _MenuAction('reply', Icons.reply_rounded, 'Reply', () {
          Navigator.pop(ctx);
          setState(() => _replyTo = msg);
          FocusScope.of(context).requestFocus(FocusNode());
        }),
        // Make this bubble ring on their screen too ("look at this one").
        if (!deleted && !(msg['id']?.toString() ?? 'tmp-').startsWith('tmp-'))
          _MenuAction(
              'pulse',
              Icons.visibility_rounded,
              _isGroup
                  ? 'Show to the group'
                  : 'Show to ${_livePeerLabel.split(' ').first}', () {
            Navigator.pop(ctx);
            _pulseToOthers(msg);
          }, short: 'Show'),
        // Group: answer just this person, in your DM with them.
        if (_isGroup && !isMe && !deleted && !isHeart)
          _MenuAction('replyPrivately', Icons.forum_outlined, 'Reply privately',
              () {
            Navigator.pop(ctx);
            _replyPrivately(msg);
          }, short: 'Private'),
        if (!deleted)
          _MenuAction(
              'pin',
              _isPinned(msg) ? Icons.push_pin : Icons.push_pin_outlined,
              _isPinned(msg) ? 'Unpin' : 'Pin', () {
            Navigator.pop(ctx);
            if (_isPinned(msg)) {
              _unpinMessage(msg);
            } else {
              _showPinDurationSheet(msg);
            }
          }),
        // Copy / Forward would lift a secret heart's note out in plain text.
        if (!isHeart)
        _MenuAction('copy', Icons.copy_rounded, 'Copy', () {
          Navigator.pop(ctx);
          final album = _albumOf(msg);
          Clipboard.setData(ClipboardData(
              text: album != null
                  ? _albumCaptions(album)
                  : _stripQuote(_textOf(msg))));
          showToast(context, 'Copied');
        }),
        if (!deleted && !isHeart)
          _MenuAction('forward', Icons.forward_rounded, 'Forward', () {
            Navigator.pop(ctx);
            _showForwardPicker(msg);
          }),
        // A money message, a receipt photo or a PDF → My Wallet Diary.
        if (!deleted && !isHeart && _walletCanTake(msg))
          _MenuAction('wallet', Icons.account_balance_wallet_rounded,
              'Send to Wallet Diary', () {
            Navigator.pop(ctx);
            _sendToWalletDiary(msg);
          }, short: 'Wallet'),
        // …or into this group's / our shared Our Wallet Diary.
        if (!deleted && !isHeart && _sharedWalletReady && _walletCanTake(msg))
          _MenuAction(
              'sharedwallet',
              Icons.groups_2_rounded,
              _isGroup ? 'Add to the group’s wallet' : 'Add to our Wallet Diary',
              () {
            Navigator.pop(ctx);
            _addToSharedWallet(msg);
          }, short: 'Our wallet'),
        // Make it my status (text, photo/video/GIF, song — never a heart).
        if (_canShareAsStatus(msg))
          _MenuAction('status', Icons.amp_stories_rounded, 'Share as status',
              () {
            Navigator.pop(ctx);
            _shareMsgAsStatus(msg);
          }, short: 'Status'),
        // React with the song playing right now (a vinyl chip).
        if (!deleted && !isHeart && _nowPlayingTitle().isNotEmpty)
          _MenuAction('songreact', Icons.album_rounded,
              'React with “${_clip(_nowPlayingTitle(), 28)}”', () {
            Navigator.pop(ctx);
            _reactWithSong(msg);
          }, short: 'Song'),
        // Groups: dedicate a shared song to a member.
        if (!deleted && _isGroup && (msg['message_type'] ?? '') == 'song')
          _MenuAction('dedicate_member', Icons.card_giftcard_rounded,
              'Dedicate to a member…',
              () {
            Navigator.pop(ctx);
            _dedicateSongToMember(msg);
          }, short: 'Dedicate'),
        // Hearts: never from here — a heart's photo / clip / song is saved only
        // from its opened letter, and only when the sender allowed it.
        if (!deleted && hasMedia && !isHeart)
          _MenuAction('save', Icons.download_rounded,
              _saveAllLabel(msg) ?? 'Save to device', () {
            Navigator.pop(ctx);
            _saveAlbumOrOne(msg);
          }),
        if (isMe) ...[
          if (_isGroup && !deleted)
            _MenuAction('info', Icons.info_outline_rounded, 'Message info', () {
              Navigator.pop(ctx);
              _showMessageInfo(msg);
            }),
          if (isTextMsg && !deleted && _withinEditWindow(msg))
            _MenuAction('edit', Icons.edit_rounded, 'Edit', () {
              Navigator.pop(ctx);
              _startEditing(msg);
            }),
          _MenuAction('delme', Icons.delete_outline_rounded, 'Delete for me',
              () {
            Navigator.pop(ctx);
            // An album goes as a whole, like it came.
            final al = _albumOf(msg);
            if (al == null) {
              _deleteMessage(msg['id'], false);
            } else {
              for (final m in al) {
                // (A photo still uploading has no server id yet.)
                if (m['id'] is int) _deleteMessage(m['id'], false);
              }
            }
          }, short: 'Delete'),
          _MenuAction(
              'delall',
              Icons.delete_forever_rounded,
              // My timed heart that hasn't opened yet: take it back.
              (msg['message_type'] == 'heart' &&
                      (msg['unlock_at'] ?? '').toString().isNotEmpty &&
                      DateTime.now().isBefore(
                          parseServerTime(msg['unlock_at'].toString())))
                  ? 'Cancel before it opens'
                  : 'Delete for everyone', () {
            Navigator.pop(ctx);
            final al = _albumOf(msg);
            if (al == null) {
              _deleteMessage(msg['id'], true);
            } else {
              for (final m in al) {
                // (A photo still uploading has no server id yet.)
                if (m['id'] is int) _deleteMessage(m['id'], true);
              }
            }
          }, color: scheme.error),
        ],
      ];
      // Unsent (tmp-) bubbles have no server id yet: nothing to show, pin,
      // keep or forward.
      final unsent = (msg['id']?.toString() ?? 'tmp-').startsWith('tmp-');
      const needsId = {'pulse', 'forward', 'pin', 'keepsake'};
      bool ok(_MenuAction a) => !(unsent && needsId.contains(a.id));
      final h = harmony.where(ok).toList();
      return <_MenuAction>[
        ...h,
        if (h.isNotEmpty)
          _MenuAction('__div__', Icons.remove, '', () {}),
        ...rest.where(ok),
      ];
    }

    Widget actionCard(BuildContext ctx) {
      final full = buildFull(ctx);
      _MenuAction? pick(String id) {
        for (final a in full) {
          if (a.id == id) return a;
        }
        return null;
      }
      // The signature row. Reply is already a swipe on phones, so the row
      // leads with the bonding actions; Delete lives in More.
      final isHeart = (msg['message_type'] ?? 'text') == 'heart';
      final desktop = kIsWeb ||
          defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.linux;
      final List<_MenuAction?> slots;
      if (isHeart) {
        slots = [
          pick('keepsake') ?? pick('heartback') ?? pick('takeback'),
          pick('reply'),
        ];
      } else if (desktop) {
        // No swipe on a mouse: Reply + Forward stay up front.
        slots = [
          pick('reply'),
          pick('forward'),
          pick('copy'),
          pick('pulse'),
          pick('keepsake'),
        ];
      } else {
        slots = [
          pick('pulse'),
          pick('keepsake') ?? pick('pin'),
          pick('edit') ?? pick('save') ?? pick('copy'),
          pick('pin'),
          pick('forward'),
          pick('reply'),
        ];
      }
      final seen = <String>{};
      final quick = slots
          .whereType<_MenuAction>()
          .where((a) => seen.add(a.id))
          .take(desktop && !isHeart ? 5 : 4)
          .toList();
      return _MsgActionMenu(
        quick: quick,
        full: full,
        scheme: scheme,
        isDark: isDark,
        shadow: softShadow,
        // Reactions live INSIDE the same card (top strip), so the menu reads
        // as one "respond to this message" surface instead of two loose pills.
        header: Builder(builder: (_) {
          _ReactSlide.closeMenu = () => Navigator.pop(ctx);
          return _ReactionStrip(
            reactions: reactions,
            mine: _myReactionOn(msg),
            isDark: isDark,
            onPick: (e) {
              Navigator.pop(ctx);
              _addReaction(msg, e);
            },
          );
        }),
      );
    }

    final wide = MediaQuery.of(context).size.width >= 640;
    if (wide && anchor != null) {
      // Desktop / window: a dropdown anchored at the pointer (no full-screen
      // blur), WhatsApp-Web style.
      _showAnchoredDropdown(
        anchor: anchor,
        isMe: isMe,
        reactionBarBuilder: reactionBar,
        fullMenuBuilder: (ctx, maxH) => _FullMenuCard(
          actions: buildFull(ctx),
          scheme: scheme,
          isDark: isDark,
          shadow: softShadow,
          maxHeight: maxH,
        ),
      );
    } else {
      // Mobile: the spotlight (dim + hole over the bubble) with a quick-row.
      _showSpotlightPanel(
        bubbleRect: bubbleRect,
        isMe: isMe,
        reactionBarBuilder: reactionBar,
        actionCardBuilder: actionCard,
        // Reactions are part of the action card now (one unified card).
        separateBar: false,
      );
    }
  }

  // ── Quick reactions ──────────────────────────────────────────────────────
  static const List<String> _kBaseReactions = ['❤️', '👍', '😂', '😮', '😢', '🙏'];
  static const String _kReactCountKey = 'reaction_counts_v1';

  /// The six quick reactions, my most-used first (❤️ leads until Aluta
  /// learns otherwise).
  List<String> _reactionOrder() {
    Map<String, int> counts = {};
    try {
      final raw = prefsNow?.getString(_kReactCountKey);
      if (raw != null) {
        counts = (jsonDecode(raw) as Map)
            .map((k, v) => MapEntry(k.toString(), (v as num).toInt()));
      }
    } catch (_) {}
    final list = List<String>.from(_kBaseReactions);
    list.sort((a, b) {
      final d = (counts[b] ?? 0).compareTo(counts[a] ?? 0);
      return d != 0
          ? d
          : _kBaseReactions.indexOf(a).compareTo(_kBaseReactions.indexOf(b));
    });
    return list;
  }

  void _countReaction(String emoji) {
    if (!_kBaseReactions.contains(emoji)) return;
    try {
      final p = prefsNow;
      if (p == null) return;
      final raw = p.getString(_kReactCountKey);
      final m = raw == null
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(jsonDecode(raw) as Map);
      m[emoji] = ((m[emoji] as num?)?.toInt() ?? 0) + 1;
      p.setString(_kReactCountKey, jsonEncode(m));
    } catch (_) {}
  }

  /// A tap on the conversation (or on a bubble): the keyboard and the emoji
  /// sheet go away.
  void _leaveTyping() {
    FocusScope.of(context).unfocus();
    setState(() => _showEmoji = false);
  }

  /// Double-tap a message → ❤️ (double-tap again takes it back).
  void _quickHeart(Map<String, dynamic> msg) {
    if (msg['is_deleted'] == true) return;
    if ((msg['id']?.toString() ?? 'tmp-').startsWith('tmp-')) return;
    Haptics.lightImpact();
    _addReaction(msg, '❤️');
  }

  /// Someone reacted to a message in this chat (live over the socket).
  /// Update the bubble, and when it's THEIR new reaction on a message here,
  /// play its fountain on my screen too — their ❤️ / 😂 lands while I watch.
  Future<void> _reactionChain = Future.value();

  Future<void> _onLiveReaction(Map<String, dynamic> event) async {
    final data = (event['data'] as Map?)?.cast<String, dynamic>();
    if (data == null) return;
    // 🔒 Their sealed reaction opened first, so it lands with its fountain.
    await SealReacts.openAll(data['reactions']);
    if (!mounted) return;
    final id = data['message_id']?.toString();
    if (id == null) return;
    final i = _messages.indexWhere((m) => m['id']?.toString() == id);
    if (i < 0) return;
    final msg = _messages[i];
    // (🔒 sealed reactions opened on this device)
    final before = _reactionMap(msg);
    final after = SealReacts.opened(data['reactions'],
        onOpened: _repaintReactions);
    String? landed;
    after.forEach((who, e) {
      if (who.toString() != _myId && before[who] != e) landed = e.toString();
    });
    setState(() =>
        msg['reactions'] =
            _reactionsIn(id, data['reactions'], msg['reactions'], live: true));
    final e = landed;
    if (e != null && mounted && ModalRoute.of(context)?.isCurrent != false) {
      // Centre of THIS chat panel (not the whole window on desktop).
      final box = context.findRenderObject();
      final mid = box is RenderBox && box.hasSize
          ? box.localToGlobal(box.size.center(Offset.zero))
          : MediaQuery.sizeOf(context).center(Offset.zero);
      HeartBurst.react(context, e, origin: mid);
    }
  }

  /// The emoji I've already reacted with on [msg] (highlighted in the menu).
  String? _myReactionOn(Map<String, dynamic> msg) =>
      _myId == null ? null : _reactionMap(msg)[_myId];

  /// 🔒 What to send for [emoji]: sealed for the chat when it's a sealed
  /// one and every device can open a sealed reaction; the emoji itself
  /// otherwise. Null when it should be sealed but can't be right now (the
  /// reaction isn't sent, never in the clear).
  Future<String?> _reactionValue(String emoji) async {
    final me = int.tryParse(_myId ?? '');
    if (me == null) return emoji;
    try {
      if (_isGroup) {
        final cid = widget.conversationId!;
        final members = await ApiService().groupMembers(cid);
        if (members == null) return null;
        if (!await SealIngress.canSealGroupMedia(cid, members, cap: 'm2')) {
          return emoji;
        }
        return await SealReacts.seal(members, emoji,
            stay: await SealIngress.groupSealedBefore(me, cid), cid: cid);
      }
      if (!await SealIngress.canSealMedia(widget.friendId, cap: 'm2')) {
        return emoji;
      }
      return await SealReacts.seal([me, widget.friendId], emoji);
    } on SealSpaceNotReady {
      return emoji; // their Aluta can't read sealed reactions yet
    } catch (_) {
      return null;
    }
  }

  // ── My reactions: one queue per message ────────────────────────────────
  //
  // Taps show at once; the server is told in order, one request at a time,
  // and always toward the LAST tap (three quick taps send at most what the
  // last one wants, never a stale toggle). While my change is on its way,
  // anything that arrives for that message (a live update, a fetch, my own
  // earlier reply) keeps everyone else's reactions but never repaints mine,
  // so my reaction can't flicker back and forth.

  /// Message id → the reaction I want there (null = none), while queued.
  final Map<String, String?> _reactWant = {};

  /// Message id → the reactions JSON as the server last confirmed it.
  final Map<String, String?> _reactBase = {};

  /// Message id → the newest reactions JSON seen (reply, live or fetch).
  final Map<String, String?> _reactLatest = {};

  /// Whether my reaction on [id] is still on its way (keep mine as shown).
  bool _reactBusy(String id) => _reactWant.containsKey(id);

  /// Message id → my reaction as the server confirmed it, after it settles.
  /// A fetch that STARTED before it landed (a slow connection), or a late
  /// live copy of one of my earlier taps, may still carry an old one: it
  /// must not flip mine back. A fetch started after, or a live change that
  /// isn't one of my own earlier taps (my other device), ends the hold.
  final Map<String,
          ({String? mine, Set<String?> echoes, DateTime at})>
      _reactHold = {};

  /// Message id → each value mine had on the server during the queue.
  final Map<String, Set<String?>> _reactEchoes = {};

  /// [server] (others' reactions) with mine as this phone shows it.
  String? _withMyReaction(Object? server, Object? shown) {
    final me = _myId;
    final out = Map<String, String>.from(SealReacts.raw(server));
    if (me == null) return out.isEmpty ? null : jsonEncode(out);
    out.remove(me);
    final mine = SealReacts.raw(shown)[me];
    if (mine != null) out[me] = mine;
    return out.isEmpty ? null : jsonEncode(out);
  }

  /// Incoming reactions for [id] from anywhere: while my change is queued,
  /// keep mine as shown. After, see [_reactHold]. [fetchedAt]: when the
  /// fetch carrying them was asked for; [live]: it came over the socket.
  Object? _reactionsIn(String id, Object? incoming, Object? shown,
      {DateTime? fetchedAt, bool live = false}) {
    final me = _myId;
    if (_reactBusy(id)) {
      _reactLatest[id] = incoming?.toString();
      if (me != null) {
        (_reactEchoes[id] ??= <String?>{}).add(SealReacts.raw(incoming)[me]);
      }
      return _withMyReaction(incoming, shown);
    }
    final hold = _reactHold[id];
    if (hold == null || me == null) return incoming;
    final theirs = SealReacts.raw(incoming)[me];
    if (theirs == hold.mine) return incoming; // agrees: nothing to guard
    final stale = live
        ? hold.echoes.contains(theirs)
        : (fetchedAt == null || !fetchedAt.isAfter(hold.at));
    // A minute on, nothing in flight can still be that old.
    if (!stale ||
        DateTime.now().difference(hold.at) > const Duration(minutes: 1)) {
      _reactHold.remove(id);
      return incoming;
    }
    return _withMyReaction(
        incoming, hold.mine == null ? null : jsonEncode({me: hold.mine}));
  }

  Map<String, dynamic>? _msgById(String id) {
    for (final m in _messages) {
      if (m['id']?.toString() == id) return m;
    }
    return null;
  }

  // Toggle my reaction on a message: shown at once, then sent in order.
  Future<void> _addReaction(Map<String, dynamic> tapped, String emoji) async {
    final id = tapped['id']?.toString();
    final myId = _myId;
    if (id == null || myId == null) return;
    // Not sent yet itself: nothing to react to on the server.
    if (tapped['__pending'] == true) return;
    // (a fetch may have swapped the bubble's map since the menu opened)
    final msg = _msgById(id) ?? tapped;
    final shown = _reactionMap(msg)[myId];
    final want = shown == emoji ? null : emoji;
    // Adding a reaction → its fountain (hearts: the full heart show; other
    // emojis: a lighter burst of that emoji). Removing → nothing.
    if (want != null) {
      HeartBurst.react(context, emoji);
      _countReaction(emoji);
    }
    final first = !_reactBusy(id);
    if (first) {
      _reactBase[id] = msg['reactions']?.toString();
      _reactLatest[id] = _reactBase[id];
      _reactEchoes[id] = {SealReacts.raw(_reactBase[id])[myId]};
      _reactHold.remove(id);
    }
    _reactWant[id] = want;
    setState(() {
      final map = Map<String, String>.from(SealReacts.raw(msg['reactions']));
      if (want == null) {
        map.remove(myId);
      } else {
        map[myId] = emoji;
      }
      msg['reactions'] = map.isEmpty ? null : jsonEncode(map);
    });
    if (first) await _sendReactions(id);
  }

  /// Sends my reaction on [id] until the server matches the last tap.
  Future<void> _sendReactions(String id) async {
    final me = _myId;
    final mid = int.tryParse(id);
    if (me == null || mid == null) {
      _reactWant.remove(id);
      return;
    }
    var failed = false;
    var matched = false;
    for (var guard = 0; guard < 6; guard++) {
      final want = _reactWant[id];
      final base = _reactBase[id];
      final heldRaw = SealReacts.raw(base)[me];
      if (heldRaw != null && SealScope.isSealed(heldRaw)) {
        await SealReacts.openAll(base);
      }
      final held = SealReacts.opened(base)[me];
      if (want == held) {
        matched = true; // the server already shows the last tap
        break;
      }
      try {
        // Taking mine back: the server matches the value it holds (a
        // sealed reaction is a fresh lock each time).
        var value = want == null ? heldRaw : await _reactionValue(want);
        String? updated;
        for (var attempt = 0; attempt < 2; attempt++) {
          if (value == null) throw StateError('no value');
          try {
            // Set mine / take mine off: never a toggle, so a view that's
            // out of date (my other device changed it) can't be misread.
            updated = await ApiService()
                .reactToMessage(mid, value, remove: want == null);
            break;
          } on KeyMovedOn {
            // 🔒 The group's members changed since this phone looked: seal
            // it for them as they are now, once.
            final cid = widget.conversationId;
            if (attempt > 0 || want == null || !_isGroup || cid == null) {
              rethrow;
            }
            ApiService.forgetGroupMembers(cid);
            SealSpace.instance.forgetScope(SealScope.group(cid));
            value = await _reactionValue(want);
          }
        }
        _reactBase[id] = updated;
        _reactLatest[id] = updated;
        (_reactEchoes[id] ??= <String?>{}).add(SealReacts.raw(updated)[me]);
      } catch (_) {
        failed = true;
        break;
      }
      if (!mounted) break;
    }
    // Tapping on and on faster than the server answers (6 rounds): stop
    // and show what the server has rather than chase it forever.
    if (!matched && mounted) failed = true;
    // Settle: the server's newest reactions, mine as it confirmed them.
    final base = _reactBase[id];
    final latest = _reactLatest[id];
    _reactWant.remove(id);
    _reactBase.remove(id);
    _reactLatest.remove(id);
    final confirmed = SealReacts.raw(base)[me];
    _reactHold[id] = (
      mine: confirmed,
      echoes: (_reactEchoes.remove(id) ?? <String?>{})..remove(confirmed),
      at: DateTime.now(),
    );
    if (!mounted) return;
    final msg = _msgById(id);
    if (msg != null) {
      setState(() => msg['reactions'] = _withMyReaction(latest, base));
    }
    if (failed) {
      showToast(context, 'Couldn’t react right now — try again',
          type: ToastType.error);
    }
  }

  // ── Edit in place ──────────────────────────────────────────────────────────

  // Editing is only allowed within this window after a message is posted; the
  // server enforces the same limit (returns 403 past it).
  static const Duration _editWindow = Duration(hours: 1);

  /// Whether [msg] is still within the edit window. Falls back to allowing the
  /// action when the timestamp can't be parsed, so the server has the final say.
  bool _withinEditWindow(Map<String, dynamic> msg) {
    final ts = msg['timestamp']?.toString();
    if (ts == null || ts.isEmpty) return true;
    final t = DateTime.tryParse(ts);
    if (t == null) return true;
    return DateTime.now().toUtc().difference(t.toUtc()) <= _editWindow;
  }

  void _startEditing(Map<String, dynamic> msg) {
    final raw = (msg['content'] as String?) ?? '';
    final lines = raw.split('\n');
    final qc = lines.takeWhile((l) => l.startsWith('> ')).length;
    // Keep any reply-quote prefix (quote lines + blank separator) so editing
    // only touches the actual message text.
    _editQuotePrefix = qc > 0 ? '${lines.take(qc + 1).join('\n')}\n' : '';
    final editable = qc > 0 ? lines.skip(qc + 1).join('\n') : raw;
    setState(() {
      _replyTo = null;
      _editing = msg;
      _showEmoji = false;
      _ctrl.text = editable;
      _ctrl.selection =
          TextSelection.fromPosition(TextPosition(offset: _ctrl.text.length));
    });
  }

  void _cancelEditing() {
    setState(() {
      _editing = null;
      _editQuotePrefix = '';
      _ctrl.clear();
    });
  }

  Future<void> _saveEdit() async {
    final editing = _editing;
    if (editing == null) return;
    final newText = _ctrl.text.trim();
    if (newText.isEmpty) return;
    final id = editing['id'];
    final newContent = '$_editQuotePrefix$newText';
    setState(() {
      final idx = _messages.indexWhere((m) => m['id'] == id);
      if (idx != -1) {
        _messages[idx]['content'] = newContent;
        _messages[idx]['edited'] = true;
      }
      _editing = null;
      _editQuotePrefix = '';
      _ctrl.clear();
    });
    try {
      await ApiService().editMessage(
          id is int ? id : int.parse(id.toString()), newContent,
          // 🔒 A sealed message is edited sealed.
          sealedFor:
              editing['e2ee'] != null && !_isGroup ? widget.friendId : null,
          sealedGroup:
              editing['e2ee_group'] != null && _isGroup ? _cid : null);
    } catch (_) {
      if (mounted) {
        showToast(context, "Couldn't edit message", type: ToastType.error);
      }
    }
  }

  /// Tap a status quote → open that very status (still up), else say it's
  /// gone. [ownerIsMe]: whose status it is (a nudge comes from its owner, a
  /// reply goes to the owner).
  Future<void> _openQuotedStatus(String quoted, bool ownerIsMe) async {
    final ownerId = ownerIsMe ? int.tryParse(_myId ?? '') : widget.friendId;
    final raw = await ApiService().fetchStoriesFeed();
    if (!mounted) return;
    final groups = raw.map(StoryGroup.fromJson).toList();
    final gi = groups.indexWhere((g) => g.authorId == ownerId);
    if (ownerId == null || gi < 0 || groups[gi].stories.isEmpty) {
      showToast(context, 'That status has expired or was deleted',
          type: ToastType.info);
      return;
    }
    // Which status: the quote's last line is "📷 Status: caption",
    // "🎵 Status: Title — Artist", "💬 Status: text"…
    final line = quoted.split('\n').last.trim();
    final kind = line.startsWith('🎬')
        ? 'video'
        : line.startsWith('🎵')
            ? 'music'
            : line.startsWith('💬')
                ? 'text'
                : line.startsWith('✨')
                    ? 'sticker'
                    : 'photo';
    final colon = line.indexOf(': ');
    String norm(String t) => t
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll('…', '')
        .trim()
        .toLowerCase();
    final hint = colon > 0 ? norm(line.substring(colon + 2)) : '';
    final stories = groups[gi].stories;
    StoryItem? match;
    for (final st in stories.reversed) {
      if (st.kind != kind) continue;
      final hay = norm(kind == 'music'
          ? '${st.musicTitle ?? ''} — ${st.musicArtist ?? ''}'
          : (st.caption ?? ''));
      if (hint.isEmpty || hay.startsWith(hint) || hint.startsWith(hay)) {
        match = st;
        if (hint.isNotEmpty) break;
      }
    }
    if (match == null) {
      showToast(context, 'That status has expired or was deleted',
          type: ToastType.info);
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => StoryViewerScreen(
          groups: [groups[gi]],
          startGroup: 0,
          startStoryId: match!.id,
          apiBase: _apiBase,
          myUserId: int.tryParse(_myId ?? ''),
        ),
      ),
    );
  }

  void _jumpToQuoted(String quoted, {String? fromId}) {
    // Quoted from an older Aluta that showed only the "update" note in
    // place of an encrypted message: it can't say which one it was.
    // (The note said "update Aluta" before the rename, "update Ozily" after.)
    if (quoted.trim().startsWith('🔒 Encrypted message — update ')) {
      showToast(context,
          'They replied before updating Ozily — that message can\'t be found',
          type: ToastType.info);
      return;
    }
    final target = _findQuotedMessage(quoted, replyId: fromId);
    if (target == null) {
      showToast(context, 'That message isn\'t on this device anymore',
          type: ToastType.info);
      return;
    }
    final targetId = target['id'].toString();
    if (_isRepeatJump(targetId)) {
      // Same quote tapped again: just keep the way back up a little longer.
      if (_jumpOrigin != null) _refreshPill();
      return;
    }
    // Chained jumps keep the very first starting point.
    final origin = _jumpOrigin ?? fromId;
    _jumpToMessage(targetId).then((landed) {
      // A way back to the reply I tapped, for a few seconds.
      if (!mounted || origin == null || !landed) return;
      _showPill('Back to reply', Icons.reply_rounded, () {
        _lastJumpTarget = origin;
        _lastJumpAt = DateTime.now();
        _jumpToMessage(origin);
      });
      _jumpOrigin = origin; // after _showPill (which clears it)
    });
  }

  /// True when [id] is the same place we jumped to under 3 s ago (a double
  /// tap) — then the caller skips the jump. Records this jump otherwise.
  bool _isRepeatJump(String id) {
    final now = DateTime.now();
    if (_lastJumpTarget == id &&
        _lastJumpAt != null &&
        now.difference(_lastJumpAt!) < const Duration(seconds: 3)) {
      return true;
    }
    _lastJumpTarget = id;
    _lastJumpAt = now;
    return false;
  }

  /// Jump for banners / search: a quick repeat tap on the same target is
  /// ignored (no second scroll, no second ripple), and an open "Back to
  /// reply" pill stays put.
  void _jumpDebounced(String id) {
    if (_isRepeatJump(id)) {
      if (_jumpOrigin != null) _refreshPill();
      return;
    }
    _jumpToMessage(id);
  }

  void _refreshPill({Duration hold = const Duration(seconds: 8)}) {
    if (_pill == null) return;
    _pillTimer?.cancel();
    _pillTimer = Timer(hold, _hidePill);
  }

  /// A floating pill over the thread; tapping it runs [onTap] and hides it.
  void _showPill(String label, IconData icon, VoidCallback onTap,
      {Duration hold = const Duration(seconds: 8)}) {
    _pillTimer?.cancel();
    _jumpOrigin = null; // only one pill: a new one replaces the way back
    setState(() => _pill = (
          label: label,
          icon: icon,
          onTap: () {
            _hidePill();
            onTap();
          },
        ));
    _pillTimer = Timer(hold, _hidePill);
  }

  void _hidePill() {
    _pillTimer?.cancel();
    _jumpOrigin = null;
    if (mounted && _pill != null) setState(() => _pill = null);
  }

  /// "Show to …": make this bubble ring on the other side's screen too, if
  /// they have this chat open — a wordless "look at this one". Whether it
  /// reached anyone comes back as msg_pulse_result (see _onPulseResult).
  void _pulseToOthers(Map<String, dynamic> msg) {
    final now = DateTime.now();
    if (_lastPulseSent != null &&
        now.difference(_lastPulseSent!) < const Duration(seconds: 4)) {
      return; // gentle: no spamming someone's screen
    }
    _lastPulseSent = now;
    final id = msg['id']?.toString();
    if (id == null || id.startsWith('tmp-')) return; // not sent yet
    try {
      _ws.sendEvent(_isGroup
          ? {'type': 'msg_pulse', 'conv': _cid, 'message_id': id}
          : {'type': 'msg_pulse', 'to': widget.friendId, 'message_id': id});
    } catch (_) {}
    // My own rings wait for the answer (_onPulseResult): they mean "it
    // reached them", not "I pressed the button".
    _pulsePending = id;
  }

  String? _pulsePending; // the message my last "Show to …" was about

  String get _peerFirst => _livePeerLabel.split(' ').first;

  /// Who was there for my "Show to …" — no queueing: if nobody had the chat
  /// open, just say so and stop.
  void _onPulseResult(Map<String, dynamic> e) {
    final here = (e['here'] as num?)?.toInt() ?? 0;
    final away = (e['away'] as num?)?.toInt() ?? 0;
    final String line;
    if (e['found'] == false) {
      line = "That message can't be shown anymore";
    } else if (here > 0 || away > 0) {
      // Reached them: in this chat it rings now; elsewhere in Aluta they
      // get a "· See" nudge that brings them straight to it.
      line = _isGroup
          ? (here > 0
              ? 'Showing it to ${here + away} ${here + away == 1 ? 'person' : 'people'} 👀'
              : 'Nudged ${away == 1 ? '1 person' : '$away people'} to look 👀')
          : here > 0
              ? 'Showing it to $_peerFirst 👀'
              : "Nudged $_peerFirst to look — they'll see it in a tap 👀";
      final id = _pulsePending ?? e['message_id']?.toString();
      if (id != null) _jumpToMessage(id);
    } else {
      final fid = widget.friendId;
      if (!_isGroup && fid > 0) {
        // DM, they're offline → offer the one-shot "tell me when online".
        final first = _peerFirst;
        _showPill("$first is offline · Tell me when they're back",
            Icons.notifications_active_rounded, () async {
          final res = OnlineWatchList.instance.isWatching(fid)
              ? 'watching'
              : await OnlineWatchList.instance.toggle(fid);
          if (!mounted) return;
          showToast(
              context,
              res == 'online'
                  ? '$first is online now — show it again'
                  : res == 'watching'
                      ? "We'll tell you when $first is online"
                      : "Couldn't set that up — try again",
              type: res == null ? ToastType.error : ToastType.success);
        }, hold: const Duration(seconds: 6));
        return;
      }
      line = _isGroup
          ? 'Everyone else is offline — try again when they\'re back'
          : "$_peerFirst is offline — try again when they're back";
    }
    showToast(context, line,
        type: here > 0 ? ToastType.success : ToastType.info);
  }

  /// "a photo from 12 Mar" — what it is and when, never what it says.
  String _kindWhen(Map<String, dynamic> e) {
    final kind = (e['kind'] ?? 'message').toString();
    final art = RegExp(r'^[aeiou]', caseSensitive: false).hasMatch(kind)
        ? 'an'
        : 'a';
    final raw = (e['sent_at'] ?? '').toString();
    if (raw.isEmpty) return '$art $kind';
    final at = parseServerTime(raw);
    final now = DateTime.now();
    final d = DateTime(at.year, at.month, at.day);
    final today = DateTime(now.year, now.month, now.day);
    final diff = today.difference(d).inDays;
    final when = diff == 0
        ? 'today'
        : diff == 1
            ? 'yesterday'
            : 'from ${DateFormat(at.year == now.year ? 'd MMM' : 'd MMM y').format(at)}';
    return '$art $kind $when';
  }

  /// The person behind a pulse / request, as I know them.
  String _eventWho(Map<String, dynamic> e) => _isGroup
      ? ContactNames.instance
          .displayName(
              phone: (e['phone'] ?? '').toString(),
              userId: e['user_id'],
              registered: (e['name'] ?? 'Someone').toString())
          .split(' ')
          .first
      : _peerFirst;

  /// Is this event about THIS open chat?
  bool _eventIsHere(Map<String, dynamic> e) {
    final conv = e['conversation_id']?.toString();
    final from = e['user_id']?.toString();
    return _isGroup
        ? (conv != null && conv == _cid.toString())
        : (conv == null && from == widget.friendId.toString());
  }

  /// A message I actually hold (not a swept placeholder with nothing in it).
  Map<String, dynamic>? _heldMessage(String id) {
    final i = _messages.indexWhere((m) => m['id'].toString() == id);
    if (i == -1) return null;
    final m = _messages[i];
    final empty = (m['content'] ?? '').toString().trim().isEmpty &&
        (m['media_url'] ?? '').toString().isEmpty;
    if (m['purged'] == true && empty) return null;
    // Locked here too (this phone was set up after it): nothing to resend.
    if (_cantOpen(m)) return null;
    return m;
  }

  /// Not in my loaded thread → look deeper on the server (like search does)
  /// before deciding it's gone.
  Future<Map<String, dynamic>?> _findOrFetch(String id) async {
    final have = _heldMessage(id);
    if (have != null) return have;
    try {
      _searchDeepLoaded = false;
      await _searchDeepLoad();
    } catch (_) {}
    if (!mounted) return null;
    return _heldMessage(id);
  }

  /// My other device's messages arrived ("Bring my messages"): open the
  /// ones this device couldn't before, in place.
  Future<void> _onHistoryArrived() async {
    if (_isGroup) return; // (a group's locks open on its next load)
    final locked = _messages
        .where((m) => m['seal_state'] == 'nokey' && m['e2ee'] != null)
        .toList();
    if (locked.isEmpty) return;
    for (final m in locked) {
      try {
        await SealIngress.open(m);
      } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  /// Someone is pointing at a message in THIS chat: ring it if it's on
  /// screen, otherwise offer to go there (never scroll them unasked). If it
  /// isn't on my phone anymore, offer to ask them to send it again.
  Future<void> _onPulseReceived(Map<String, dynamic> e) async {
    final id = e['message_id']?.toString();
    if (id == null || !_eventIsHere(e)) return;
    final who = _eventWho(e);
    final what = _kindWhen(e);
    final have = await _findOrFetch(id);
    if (!mounted) return;
    if (have == null) {
      _showPill(
          '$who is showing you $what · not on your phone — Ask to resend',
          Icons.history_rounded,
          () => _askResend(int.tryParse(e['user_id']?.toString() ?? ''), id,
              who: who),
          hold: const Duration(seconds: 15));
      return;
    }
    final ctx = _msgKeys[id]?.currentContext;
    final box = ctx?.findRenderObject() as RenderBox?;
    var onScreen = false;
    if (box != null && box.hasSize && box.attached) {
      final top = box.localToGlobal(Offset.zero).dy;
      final h = MediaQuery.of(context).size.height;
      onScreen = top > 60 && top < h - 120;
    }
    if (onScreen) {
      setState(() {
        _highlightedId = id;
        _ringPulse++;
      });
      Haptics.selectionClick();
      Future.delayed(const Duration(milliseconds: 1200), () {
        if (mounted && _highlightedId == id) {
          setState(() => _highlightedId = null);
        }
      });
      showToast(context, '$who is showing you this 👀');
    } else {
      _showPill('$who is showing you $what · See', Icons.visibility_rounded,
          () => _jumpToMessage(id),
          hold: const Duration(seconds: 12));
    }
  }

  /// "I don't have this anymore — could you send it again?" to [holderId]
  /// (who has it). Live only: if they aren't in the chat, I'm told to try
  /// again (resend_result → _onResendResult).
  void _askResend(int? holderId, String messageId, {String? who}) {
    if (holderId == null) return;
    _resendAskedOf = who;
    try {
      _ws.sendEvent({
        'type': 'resend_request',
        'to': holderId,
        'message_id': messageId,
        if (_isGroup) 'conv': _cid,
      });
    } catch (_) {}
  }

  String? _resendAskedOf;

  void _onResendResult(Map<String, dynamic> e) {
    final who = _resendAskedOf ?? _peerFirst;
    final here = (e['here'] as num?)?.toInt() ?? 0;
    final away = (e['away'] as num?)?.toInt() ?? 0;
    final line = e['found'] == false
        ? "That message can't be found anymore"
        : here > 0
            ? 'Asked $who to send it again 🙏'
            : away > 0
                ? "$who isn't in your chat right now — try again in a moment"
                : "$who is offline — try again when they're back";
    showToast(context, line,
        type: here > 0 ? ToastType.success : ToastType.info);
  }

  /// They lost a message I have: ring my copy and offer a one-tap resend
  /// (a FRESH copy from my phone, so the server's purge doesn't matter). In a
  /// group it goes to them privately, not to everyone again.
  void _onResendRequest(Map<String, dynamic> e) {
    final id = e['message_id']?.toString();
    if (id == null || !_eventIsHere(e)) return;
    final who = _eventWho(e);
    final kind = (e['kind'] ?? 'message').toString();
    final requester = int.tryParse(e['user_id']?.toString() ?? '');
    final msg = _heldMessage(id);
    if (msg == null || requester == null) {
      showToast(context,
          '$who asked you to resend a $kind, but it isn\'t on your phone either',
          type: ToastType.info);
      return;
    }
    _jumpToMessage(id, flash: true);
    // A text in our chat goes back into its own place on their side (a
    // carrier, hidden here and there); anything else arrives as a new copy.
    final inPlace =
        !_isGroup && (msg['message_type'] ?? 'text') == 'text';
    _showPill(
        inPlace
            // a text is never swept: it's a device set up after it
            ? "$who can't open this on their new device · Resend"
            : "$who doesn't have this $kind anymore · Resend",
        Icons.send_rounded, () async {
      await _forwardTo(msg, {'id': _isGroup ? requester : widget.friendId},
          doneToast: 'Sent it again to $who 💌',
          meta: inPlace ? jsonEncode({'resent_of': int.tryParse(id) ?? id}) : null);
    }, hold: const Duration(seconds: 15));
  }

  /// A file / song that's gone from the server and not on this phone: offer
  /// to ask whoever has it (not for my own sends — I'd be asking myself).
  void _offerResendPill(Map<String, dynamic> msg) {
    if (msg['sender_id']?.toString() == _myId && _isGroup) return;
    _showPill('Not on your phone · Ask to resend', Icons.history_rounded,
        () => _askResendFor(msg),
        hold: const Duration(seconds: 10));
  }

  /// On a placeholder (swept before this phone saved it): ask whoever has it.
  void _askResendFor(Map<String, dynamic> msg) {
    final mine = msg['sender_id']?.toString() == _myId;
    // Someone else's → they have it. Mine (lost here) → my DM friend has it.
    final holder = mine
        ? (_isGroup ? null : widget.friendId)
        : int.tryParse(msg['sender_id']?.toString() ?? '');
    if (holder == null) {
      showToast(context, "It isn't on this phone anymore",
          type: ToastType.info);
      return;
    }
    final sm = (msg['sender'] as Map?) ?? const {};
    final who = _isGroup && !mine
        ? ContactNames.instance
            .displayName(
                of: sm, registered: (sm['username'] ?? 'them').toString())
            .split(' ')
            .first
        : _peerFirst;
    _askResend(holder, msg['id'].toString(), who: who);
  }

  Future<void> _deleteMessage(int id, bool forAll) async {
    if (forAll) {
      // Optimistic tombstone: keep the bubble, blank its content.
      final backup = Map<String, dynamic>.from(
          _messages.firstWhere((m) => m['id'] == id));
      setState(() {
        final idx = _messages.indexWhere((m) => m['id'] == id);
        if (idx != -1) {
          _messages[idx]['is_deleted'] = true;
          _messages[idx]['content'] = '';
          _messages[idx]['message_type'] = 'text';
          _messages[idx]['media_url'] = null;
          _messages[idx]['reactions'] = null;
        }
      });
      try {
        await ApiService().deleteSingleMessage(id, deleteForAll: true);
        SealIngress.dropOpenedMedia(backup['media_url']);
        if (mounted) {
          showToast(context, 'Deleted for everyone', type: ToastType.info);
        }
      } catch (_) {
        if (mounted) {
          setState(() {
            final idx = _messages.indexWhere((m) => m['id'] == id);
            if (idx != -1) _messages[idx] = backup;
          });
        }
      }
      return;
    }
    // Delete for me: remove locally.
    final backup = Map<String, dynamic>.from(
        _messages.firstWhere((m) => m['id'] == id));
    setState(() => _messages.removeWhere((m) => m['id'] == id));
    try {
      await ApiService().deleteSingleMessage(id, deleteForAll: false);
      SealIngress.dropOpenedMedia(backup['media_url']);
      if (mounted) {
        showToast(context, 'Deleted for you', type: ToastType.info);
      }
    } catch (_) {
      if (mounted) setState(() => _messages.insert(0, backup));
    }
  }

  Future<void> _pinMessage(Map<String, dynamic> msg, int hours) async {
    final id = msg['id'];
    // Optimistic: single active pin, so clear any other local pins first.
    final optimisticUntil =
        DateTime.now().toUtc().add(Duration(hours: hours)).toIso8601String();
    setState(() {
      for (final m in _messages) {
        m['pinned_until'] = null;
      }
      final idx = _messages.indexWhere((m) => m['id'] == id);
      if (idx != -1) _messages[idx]['pinned_until'] = optimisticUntil;
    });
    final res = await ApiService().pinMessage(_asId(id), hours);
    if (!mounted) return;
    if (res != null && res['pinned_until'] != null) {
      setState(() {
        final idx = _messages.indexWhere((m) => m['id'] == id);
        if (idx != -1) _messages[idx]['pinned_until'] = res['pinned_until'];
      });
      showToast(context, 'Message pinned');
    } else {
      showToast(context, 'Could not pin message', type: ToastType.error);
    }
    _saveMessagesCache();
  }

  Future<void> _unpinMessage(Map<String, dynamic> msg) async {
    final id = msg['id'];
    setState(() {
      final idx = _messages.indexWhere((m) => m['id'] == id);
      if (idx != -1) _messages[idx]['pinned_until'] = null;
    });
    final ok = await ApiService().unpinMessage(_asId(id));
    if (mounted) {
      showToast(context, ok ? 'Message unpinned' : 'Could not unpin',
          type: ok ? ToastType.info : ToastType.error);
    }
    _saveMessagesCache();
  }

  /// Opened from a message notification: scroll to + highlight that message
  /// once it's rendered. The target is usually the newest message (bottom), so
  /// after the initial load + auto-scroll its key is built; retry a few times
  /// in case the list is still settling.
  void _maybeInitialJump([String? id]) {
    final target = id ?? widget.initialJumpMessageId;
    if (target == null || target.isEmpty) return;
    var tries = 0;
    void attempt() {
      if (!mounted) return;
      // Built → jump. Loaded but far up (not built yet) → jump anyway:
      // _jumpToMessage walks the list to it (a search hit from home is
      // usually old).
      if (_msgKeys[target]?.currentContext != null ||
          (tries >= 2 && _messages.any((m) => m['id'].toString() == target))) {
        _jumpToMessage(target);
        return;
      }
      if (tries++ < 8) {
        Future.delayed(const Duration(milliseconds: 250), attempt);
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) => attempt());
  }

  /// Scroll to a message by id, then FLASH it so the eye lands on it.
  ///
  /// The list is lazy, so a far-away message may not be built yet (no
  /// context): step the list toward it a screen at a time until it is, then
  /// centre it. The flash only starts once the scroll has settled — two soft
  /// pulses of the accent band + a little lift of the bubble, then a fade.
  /// Returns true once the message is centred (and ringing, if [flash]).
  Future<bool> _jumpToMessage(String id, {bool flash = true}) async {
    final seq = ++_flashSeq;
    // A photo shown inside an album's grid has no bubble of its own: go to
    // the album (its newest photo's bubble).
    var at = _messages.indexWhere((m) => m['id'].toString() == id);
    if (at > 0 && _albumHidden(at)) {
      while (at > 0 && _albumHidden(at)) {
        at--;
      }
      id = _messages[at]['id'].toString();
    }
    // A resend has no bubble either: go to the message it filled in.
    if (at != -1) {
      final orig = _resentOf(_messages[at]);
      if (orig != null && _messages.any((m) => m['id'].toString() == orig)) {
        id = orig;
      }
    }
    var ctx = _msgKeys[id]?.currentContext;
    if (ctx == null && _scrollCtrl.hasClients) {
      final idx = _messages.indexWhere((m) => m['id'].toString() == id);
      if (idx == -1) {
        // Deleted, expired, or not on this device: say so instead of
        // silently doing nothing.
        if (flash && mounted) {
          showToast(context, "That message isn't available anymore",
              type: ToastType.info);
        }
        return false;
      }
      // reverse:true list → older messages (larger index) sit at LARGER
      // offsets. Pick the direction from what's built right now: the target
      // is newer than everything on screen → scroll down, else up.
      var minBuilt = -1;
      for (var k = 0; k < _messages.length; k++) {
        if (_msgKeys[_messages[k]['id'].toString()]?.currentContext != null) {
          minBuilt = k;
          break;
        }
      }
      final towardOlder = minBuilt == -1 || idx > minBuilt;
      for (var i = 0; i < 60 && ctx == null; i++) {
        final pos = _scrollCtrl.position;
        if (towardOlder && pos.pixels >= pos.maxScrollExtent) break;
        if (!towardOlder && pos.pixels <= pos.minScrollExtent) break;
        final step = pos.viewportDimension * 0.9 * (towardOlder ? 1 : -1);
        final next = (pos.pixels + step)
            .clamp(pos.minScrollExtent, pos.maxScrollExtent);
        _scrollCtrl.jumpTo(next);
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || seq != _flashSeq) return false;
        ctx = _msgKeys[id]?.currentContext;
      }
    }
    if (ctx == null || !ctx.mounted) return false;
    await Scrollable.ensureVisible(
      ctx,
      duration: Motion.emphasized,
      alignment: 0.4,
      curve: Curves.easeOutCubic,
    );
    if (!mounted || seq != _flashSeq) return false;
    if (!flash) return true;
    // "Here it is": the bubble breathes once in its own outline and colour
    // (JumpRings, the same calm breath as ⌖ in the playlist), then settles.
    // No colour band, no jump in size, and one light tick.
    setState(() {
      _highlightedId = id;
      _ringPulse++;
    });
    Haptics.selectionClick();
    await Future.delayed(const Duration(milliseconds: 1200));
    if (mounted && seq == _flashSeq) {
      setState(() => _highlightedId = null);
    }
    return true;
  }

  // Open the per-conversation Media / Links / Docs browser. Pulls a window of
  // history, sorts shared items into the three tabs, and — when the user taps
  // an item — jumps back to that message in the thread so playback / saving
  // reuses the thread's own handling. Links open directly.
  // The header button toggles: open the panel, or close it if it's showing.
  void _onMediaRequest() {
    if (!mounted) return;
    if (_mediaBrowser != null && !_browserClosing) {
      _closeMediaBrowser();
    } else {
      _openMediaBrowser();
    }
  }

  Future<void> _openMediaBrowser() async {
    // Open at once from what the thread already holds (no wait, no spinner),
    // then fold in the longer history when it arrives — same panel, same tab.
    final key = UniqueKey();
    _browserKey = key;
    _browserClosing = false;
    _closeViewer();
    _showBrowserFrom(_merge(const [], _messages), key);
    chatMediaOpen.value = true;
    _browserAnim.forward();

    List<Map<String, dynamic>> msgs = const [];
    try {
      if (_isGroup) {
        msgs = await ApiService()
            .fetchConversationMessages(_cid, skip: 0, limit: 300);
      } else {
        final uid = int.tryParse(_myId ?? '') ?? 0;
        msgs = await ApiService()
            .fetchMessagesBetween(uid, widget.friendId, skip: 0, limit: 300);
      }
    } catch (_) {}
    if (!mounted || _browserKey != key || _browserClosing) return;
    // Newest first (the gallery reads top-down from now), de-duplicated,
    // plus anything newer the thread already has.
    msgs = _merge(_merge(const [], _messages), msgs);
    _showBrowserFrom(msgs, key);
  }

  void _showBrowserFrom(List<Map<String, dynamic>> msgs, Key key) {
    String shortDate(String iso) {
      // Read as UTC like every chat time (a naive one near midnight could
      // land on the wrong day).
      if (iso.trim().isEmpty) return '';
      final d = parseServerTime(iso);
      const mon = [
        'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
        'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
      ];
      return '${d.day} ${mon[d.month - 1]} ${d.year}';
    }

    final media = <MediaItem>[];
    final mediaMsgs = <Map<String, dynamic>>[];
    final songMsgs = <String, Map<String, dynamic>>{};
    final links = <LinkItem>[];
    final docs = <DocItem>[];
    final songs = <SongItem>[];
    final linkRe = RegExp(r'https?://[^\s]+');

    for (final m in msgs) {
      final id = m['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      final type = (m['message_type'] ?? '').toString();
      final rel = (m['media_url'] ?? '').toString();
      final content = (m['content'] ?? '').toString();
      final ts = (m['timestamp'] ?? '').toString();

      // 🔒 Sealed media this device couldn't open: nothing to show here (the
      // thread shows its locked tile).
      if (m['media_mime'] == SealMedia.uploadMime && !SealMedia.isSealed(rel)) {
        continue;
      }
      if ((type == 'image' || type == 'video') && rel.isNotEmpty) {
        final full = fullMediaUrl(rel);
        // A sealed clip has no server poster (the server can't see it).
        final thumb = type != 'video'
            ? full
            : SealMedia.isSealed(full)
                ? ''
                : '$full/thumb';
        final d = ts.isEmpty ? null : parseServerTime(ts);
        const months = [
          'January', 'February', 'March', 'April', 'May', 'June', 'July',
          'August', 'September', 'October', 'November', 'December'
        ];
        mediaMsgs.add(m);
        media.add(MediaItem(
          messageId: id,
          thumbUrl: thumb,
          headers: mediaAuthHeaders(thumb),
          isVideo: type == 'video',
          monthLabel: d == null ? '' : '${months[d.month - 1]} ${d.year}',
          dayLabel: d == null
              ? ''
              : '${d.day} ${months[d.month - 1].substring(0, 3)}',
          dateLabel: shortDate(ts),
        ));
      } else if (type == 'song') {
        final mine = m['sender_id']?.toString() == _myId;
        final sender = mine
            ? 'You'
            : _isGroup
                ? ContactNames.instance.displayName(
                    of: m['sender'] as Map?,
                    registered: ((m['sender'] as Map?)?['username'] ?? 'Someone')
                        .toString())
                : widget.friendName.split(' ').first;
        final t = content.trim().isNotEmpty
            ? content.trim()
            : ((m['media_name'] as String?)?.trim() ?? 'Song');
        if (rel.isNotEmpty) songMsgs[id] = m;
        songs.add(SongItem(
          messageId: id,
          title: t,
          sender: sender,
          mine: mine,
          dateLabel: shortDate(ts),
        ));
        continue; // a song's title isn't a link
      } else if (type == 'file' || type == 'document') {
        final name = (m['media_name'] as String?)?.trim();
        final size = (m['media_size'] as num?)?.toInt();
        docs.add(DocItem(
          messageId: id,
          name: (name == null || name.isEmpty)
              ? (type == 'song' ? 'Song' : 'File')
              : name,
          sizeLabel: (size != null && size > 0) ? _fmtBytes(size) : '',
          icon: type == 'song'
              ? Icons.music_note_rounded
              : _fileIcon(name ?? ''),
          dateLabel: shortDate(ts),
        ));
      }
      // A link can ride on any text message or caption.
      for (final match in linkRe.allMatches(content)) {
        links.add(LinkItem(
          messageId: id,
          url: match.group(0)!,
          snippet: content.trim(),
          dateLabel: shortDate(ts),
        ));
      }
    }

    if (!mounted) return;
    setState(() {
      _browserMsgs = msgs;
      _mediaBrowser = ConversationMediaScreen(
        key: key,
        title: _isGroup ? widget.groupTitle : widget.friendName,
        media: media,
        links: links,
        docs: docs,
        songs: songs,
        // Esc closes the viewer first when one is open over the browser.
        onClose: () =>
            _viewerImages != null ? _closeViewer() : _closeMediaBrowser(),
        // A swipe already carried it off screen through the same side.
        onSwipedAway: () => _closeMediaBrowser(instant: true),
        // Photos / videos open in the in-panel viewer, paging through
        // everything shared (newest first); closing it returns here.
        onOpenMedia: (i) {
          if (i < 0 || i >= mediaMsgs.length) return;
          final rel = (mediaMsgs[i]['media_url'] ?? '').toString();
          _openImageViewer(fullMediaUrl(rel), source: mediaMsgs);
        },
        songPlayer: (id) {
          final m = songMsgs[id];
          return m == null ? null : _browserSongPlayer(m);
        },
        onJump: (id) {
          _closeMediaBrowser();
          _jumpFromBrowser(id, msgs);
        },
      );
    });
  }

  Future<void> _jumpFromBrowser(
      String jumpId, List<Map<String, dynamic>> msgs) async {
    if (jumpId.isNotEmpty && mounted) {
      // The browser reaches further back than the thread holds — fold that
      // history in first so the jump can land on older items too.
      if (!_messages.any((m) => m['id'].toString() == jumpId)) {
        final merged = _merge(
            _messages, msgs.where((m) => m['purged'] != true).toList());
        setState(() => _messages = merged);
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;
      }
      _jumpToMessage(jumpId);
    }
  }

  // ── Build helpers ─────────────────────────────────────────────────────────

  // ── Runs of calls ──────────────────────────────────────────────────────────
  // Back-to-back call logs (nothing else between, same day) fold into one
  // bubble: "📞 4 calls · 0:36 talked · 3:19–3:48 PM", tap to unfold.

  bool _isCallAt(int i) =>
      i >= 0 &&
      i < _messages.length &&
      _messages[i]['message_type'] == 'call' &&
      _messages[i]['is_deleted'] != true;

  bool _callLinked(int newer, int older) =>
      _isCallAt(newer) &&
      _isCallAt(older) &&
      _sameDay((_messages[newer]['timestamp'] ?? '').toString(),
          (_messages[older]['timestamp'] ?? '').toString());

  /// (newest, oldest) index of the run [i] sits in — only for 2+ calls.
  (int, int)? _callRun(int i) {
    if (!_isCallAt(i)) return null;
    var head = i;
    while (_callLinked(head - 1, head)) {
      head--;
    }
    var tail = i;
    while (_callLinked(tail, tail + 1)) {
      tail++;
    }
    return tail > head ? (head, tail) : null;
  }

  Widget _callRunSummary(int head, int tail, bool open, bool isDark) {
    final scheme = Theme.of(context).colorScheme;
    final calls = [for (var i = head; i <= tail; i++) _messages[i]];
    var talked = 0, missed = 0;
    for (final m in calls) {
      final secs = (m['media_duration'] as num?)?.toInt() ?? 0;
      talked += secs;
      final mine = m['sender_id'].toString() == _myId;
      if (secs == 0 && !mine) missed++;
    }
    // The icon tells how it ended: green if the latest call connected, red if
    // it was one I missed, neutral otherwise.
    final last = calls.first;
    final lastSecs = (last['media_duration'] as num?)?.toInt() ?? 0;
    final lastMine = last['sender_id'].toString() == _myId;
    final Color tone = lastSecs > 0
        ? const Color(0xFF2BB673)
        : (!lastMine ? const Color(0xFFE53935) : scheme.onSurfaceVariant);
    // A quiet note in the timeline, the same size and look as the date
    // chips ("Today") — it must never compete with the Message box. Colour
    // lives only in the small icon and the "missed" words; the times are in
    // the unfolded rows.
    final lineColor = scheme.onSurface.withAlpha(35);
    final muted = scheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.fromLTRB(40, 6, 40, 4),
      child: Center(
        child: Material(
          color: scheme.surface,
          shape: StadiumBorder(side: BorderSide(color: lineColor)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () {
              Haptics.selectionClick();
              setState(() {
                final k = _messages[head]['id'].toString();
                if (!_openCallRuns.remove(k)) _openCallRuns.add(k);
              });
            },
            child: Padding(
              padding: EdgeInsets.fromLTRB(12, 5, _isGroup ? 8 : 4, 5),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.call_rounded, size: 13, color: tone),
                const SizedBox(width: 6),
                Flexible(
                  child: Text.rich(
                    TextSpan(children: [
                      TextSpan(
                          text: '${calls.length} calls',
                          style: TextStyle(
                              color: scheme.onSurface,
                              fontWeight: FontWeight.w700)),
                      if (missed > 0)
                        TextSpan(
                            text: ' · $missed missed',
                            style: const TextStyle(color: Color(0xFFE53935))),
                      if (talked > 0)
                        TextSpan(text: ' · ${_fmtCallDur(talked)}'),
                    ]),
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.3,
                        color: muted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 2),
                AnimatedRotation(
                  turns: open ? 0.5 : 0,
                  duration: Motion.standard,
                  child: Icon(Icons.expand_less_rounded,
                      size: 16, color: muted),
                ),
                if (!_isGroup) ...[
                  Container(
                      width: 1,
                      height: 12,
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      color: lineColor),
                  // Call back: a small icon inside the chip, not a button
                  // of its own.
                  Tooltip(
                    message: 'Call back',
                    child: InkResponse(
                      onTap: _callFriend,
                      radius: 14,
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(Icons.call_rounded,
                            size: 14, color: accentInk(scheme)),
                      ),
                    ),
                  ),
                ],
              ]),
            ),
          ),
        ),
      ),
    );
  }

  static String _fmtCallDur(int secs) {
    final m = secs ~/ 60;
    final s = secs % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  // Renders a call-log message (message_type 'call'). media_duration holds the
  // connected length in SECONDS; 0 means the call never connected (no answer /
  // missed). isMe = I placed the call (outgoing), else incoming.
  Widget _callLogContent(Map<String, dynamic> msg, bool isMe, Color textColor) {
    final secs = (msg['media_duration'] as num?)?.toInt() ?? 0;
    final connected = secs > 0;
    // Outcome tag stored in content (answered/declined/busy/unreachable/failed/
    // cancelled/missed). Empty on older logs → fall back to duration only.
    final outcome = (msg['content'] as String?)?.trim() ?? '';
    final IconData icon;
    final String label;
    if (connected) {
      icon = isMe ? Icons.call_made_rounded : Icons.call_received_rounded;
      label =
          '${isMe ? 'Outgoing' : 'Incoming'} call · ${_fmtCallDur(secs)}';
    } else {
      // Not connected → describe why, from the caller's and callee's viewpoint.
      switch (outcome) {
        case 'declined':
          icon = isMe ? Icons.call_end_rounded : Icons.call_missed_rounded;
          label = isMe ? 'Call declined' : 'Missed call';
          break;
        case 'busy':
          icon = Icons.phone_disabled_rounded;
          label = isMe ? 'Line busy' : 'Missed call';
          break;
        case 'unreachable':
          icon = Icons.signal_cellular_off_rounded;
          label = isMe ? 'Couldn’t reach — offline' : 'Missed call';
          break;
        case 'failed':
          icon = Icons.phone_disabled_rounded;
          label = isMe ? 'Call failed' : 'Missed call';
          break;
        case 'cancelled':
          icon = isMe ? Icons.call_made_rounded : Icons.call_missed_rounded;
          label = isMe ? 'Call cancelled' : 'Missed call';
          break;
        default: // 'missed' / unknown
          icon = isMe ? Icons.call_made_rounded : Icons.call_missed_rounded;
          label = isMe ? 'Call — no answer' : 'Missed call';
      }
    }
    // Highlight a genuinely missed incoming call in red; otherwise match bubble.
    final color = (!connected && !isMe) ? const Color(0xFFE53935) : textColor;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
              color: color, fontSize: 14, fontWeight: FontWeight.w500),
        ),
      ],
    );
  }

  // Renders a "listen together" log message (message_type 'live'). The outcome
  // is stored in content: listened / declined / noanswer. media_duration holds
  // the session length in seconds.
  Widget _liveLogContent(Map<String, dynamic> msg, bool isMe, Color textColor) {
    final outcome = (msg['content'] as String?)?.trim() ?? '';
    final secs = (msg['media_duration'] as num?)?.toInt() ?? 0;
    IconData icon = Icons.headphones_rounded;
    String label;
    Color color = textColor;
    switch (outcome) {
      case 'listened':
        label = secs > 0
            ? 'Listened together · ${_fmtCallDur(secs)}'
            : 'Listened together';
        break;
      case 'declined':
        icon = Icons.headset_off_rounded;
        label = isMe ? 'Listen together declined' : 'You declined to listen';
        color = !isMe ? const Color(0xFFE53935) : textColor;
        break;
      case 'noanswer':
        icon = Icons.headset_off_rounded;
        label = isMe ? 'Listen together — no answer' : 'Missed listen invite';
        color = !isMe ? const Color(0xFFE53935) : textColor;
        break;
      default:
        label = 'Listen together ended';
    }
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
              color: color, fontSize: 14, fontWeight: FontWeight.w500),
        ),
      ],
    );
    if (outcome != 'listened') return row;
    // A keepsake: the song we shared under it, and a tap opens what to do
    // with the memory (play again · listen again · Our Playlist · keep).
    final song = (msg['media_name'] as String?)?.trim() ?? '';
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _listenedSheet(msg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          row,
          if (song.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 22, top: 2),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 220),
                child: Text('♪ $song',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: color.withValues(alpha: 0.8),
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600)),
              ),
            ),
        ],
      ),
    );
  }

  // A secret-heart message (message_type 'heart'): the covered, pulsing heart
  // that reveals the note on tap (short → in-heart, long → genie card).
  /// Fetch my own timed heart's sealed contents so I can read it now.
  Future<bool> _peekSealedHeart(Map<String, dynamic> msg) async {
    final id = int.tryParse(msg['id'].toString());
    if (id == null) return false;
    final res = await ApiService().heartSealedPreview(id);
    if (!mounted) return false;
    if (res == null) {
      showToast(context, 'Couldn’t open it — check your connection',
          type: ToastType.error);
      return false;
    }
    final ua = (msg['unlock_at'] ?? '').toString();
    final when = ua.isEmpty ? null : parseServerTime(ua);
    setState(() => _sealedPeek[msg['id'].toString()] = {
          'content': (res['content'] ?? '').toString(),
          for (final c in const [
            'media_url',
            'media_name',
            'media_mime',
            'media_size',
            'media_duration'
          ])
            c: res[c],
        });
    showToast(
        context,
        when == null
            ? 'Only you can see this until it opens'
            : isTogetherSeal(when)
                ? 'Only you can see this until you’re both here'
                : 'Only you can see this until ${heartOpensLabel(when, prefix: '')}',
        type: ToastType.info);
    return true;
  }

  Widget _buildHeartBubble(Map<String, dynamic> msg, bool isMe, bool isDark,
      bool showAvatar, bool isFirst, {bool groupEdge = true}) {
    final scheme = Theme.of(context).colorScheme;
    // My own timed heart I've peeked at: the HEART draws its sealed contents
    // with no countdown (hv). Everything else — reply, menu, the "Opens …"
    // pill — keeps using the real message, so nothing leaks into a quote.
    final peek = isMe ? _sealedPeek[msg['id'].toString()] : null;
    final hv = peek == null ? msg : {...msg, ...peek, 'unlock_at': null};
    final text = (hv['content'] as String?) ?? '';
    final accent = scheme.primary;
    final msgId = msg['id'].toString();
    final Map senderMap = (msg['sender'] as Map?) ?? const {};
    final rxAvatar = _isGroup
        ? (senderMap['avatar_url'] ?? '').toString()
        : _friendAvatar;
    final rxName =
        _isGroup ? (senderMap['username'] ?? '').toString() : widget.friendName;
    // Registered like any bubble so a reply quote / pin / notification can
    // jump here and flash it.
    final key = _msgKeys.putIfAbsent(msgId, () => GlobalKey());
    _prefetchHeartSong(msg, isMe);
    // Jumped to → the heart ripples rings in its own shape + mood colour.
    final ringFor = _highlightedId == msgId ? _ringPulse : 0;
    return Container(
      key: key,
      padding: EdgeInsets.only(
          // A heart right after another message of the same run gets a
          // breath of space, so it stands on its own (not as that message's
          // picture).
          top: groupEdge ? 6 : 14, left: isMe ? 56 : 6, right: isMe ? 6 : 56),
      child: Column(
        crossAxisAlignment:
            isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          // Swipe right to reply — same gesture as every other bubble.
          // (A swipe moves the finger, so it never counts as hold-to-open.)
          _SwipeToReply(
            isMe: isMe,
            onReply: () {
              Haptics.selectionClick();
              setState(() => _replyTo = msg);
              FocusScope.of(context).requestFocus(FocusNode());
            },
            child: Row(
            mainAxisAlignment:
                isMe ? MainAxisAlignment.end : MainAxisAlignment.start,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (!isMe)
                SizedBox(
                  width: 30,
                  child: showAvatar
                      ? CircleAvatar(
                          radius: 13,
                          backgroundColor: scheme.primaryContainer,
                          backgroundImage: rxAvatar.isNotEmpty
                              ? authNetworkImageProvider(fullMediaUrl(rxAvatar),
                                  mediaAuthHeaders(fullMediaUrl(rxAvatar)), cacheSize: 78)
                              : null,
                          child: rxAvatar.isNotEmpty
                              ? null
                              : Text(
                                  rxName.isNotEmpty
                                      ? rxName[0].toUpperCase()
                                      : '?',
                                  style: TextStyle(
                                      color: scheme.onPrimaryContainer,
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold)),
                        )
                      : const SizedBox(),
                ),
              if (!isMe) const SizedBox(width: 4),
              GestureDetector(
                // Right-click menu (desktop). Long-press is handled inside the
                // heart: on a covered heart holding is the opening ritual.
                onSecondaryTapDown: (d) =>
                    _showMessageMenu(context, msg, anchor: d.globalPosition),
                child: HeartBubble(
                  key: ValueKey('heart-$msgId'),
                  jumpPulse: ringFor,
                  // @mentions read as I know each member (phone-book name,
                  // else profile name), like every other bubble.
                  text: displayMentions(text),
                  isMe: isMe,
                  // "from …" on the letter: my phone-book name for them, else
                  // their profile name.
                  senderName: () {
                    final phone = _isGroup
                        ? (senderMap['phone'] ?? '').toString()
                        : _friendPhone;
                    final saved = phone.isNotEmpty
                        ? ContactNames.instance.nameFor(phone)
                        : null;
                    final n = (saved != null && saved.trim().isNotEmpty)
                        ? saved.trim()
                        : rxName.trim();
                    return n.isEmpty ? null : n.split(' ').first;
                  }(),
                  accent: accent,
                  bonded: _canHarmony,
                  heartKeySeed: msgId,
                  mood: msg['heart_mood']?.toString(),
                  sentAt: (msg['timestamp'] ?? '').toString().isEmpty
                      ? null
                      : parseServerTime(msg['timestamp'].toString()),
                  unlockAt: (hv['unlock_at'] ?? '').toString().isEmpty
                      ? null
                      : parseServerTime(hv['unlock_at'].toString()),
                  // Sender: has anyone opened it. Receiver: have *I* (in a
                  // group someone else opening it mustn't silence my heart).
                  openedAt: isMe
                      ? ((msg['opened_at'] ?? '').toString().isEmpty
                          ? null
                          : parseServerTime(msg['opened_at'].toString()))
                      : _myHeartOpen(msg),
                  // Stays true for the stamp's 1.2s (removed by a timer, not
                  // here, so a rebuild mid-animation doesn't cut it short).
                  justSent: _freshHearts.contains(msgId),
                  // Only ever a long-press on the heart → the hold buzz.
                  onMenu: (pos) {
                    Haptics.hold();
                    _showMessageMenu(context, msg, anchor: pos);
                  },
                  showStatus: false, // merged into the pill below
                  // Respond from the letter card (long notes open there).
                  onReply: () {
                    setState(() => _replyTo = msg);
                    FocusScope.of(context).requestFocus(FocusNode());
                  },
                  onReact: (e) => _addReaction(msg, e),
                  onKeep: _canHarmony ? () => _keepsakeMessage(msg) : null,
                  onSendBack: () => _startHeartBack(msg),
                  onFirstOpen: () => _reportHeartOpened(msg),
                  // A good-night lullaby plays softly as it opens.
                  onOpen: _bedOf(msg) == null ? null : () => _playLullaby(msg),
                  onUnsealDue: () => _unsealHeart(msg),
                  onSealedPeek: isMe ? () => _peekSealedHeart(msg) : null,
                  // Bonded-space gesture: double-tap to love back (❤ reaction).
                  onLoveBack:
                      _canHarmony ? () => _addReaction(msg, '❤️') : null,
                  // Photo / clip / voice sealed inside, and group hearts
                  // meant for one member (locked for everyone else).
                  media: _heartMediaBuilder(hv),
                  mediaKind: _heartMediaKind(hv),
                  // Cover: "for Neema" / "for you", or "for everyone" on a
                  // heart sent to the whole group.
                  forName: _heartForLabel(msg) ?? (_isGroup ? 'everyone' : null),
                  locked: _heartLockedForMe(msg),
                  // Clip length → the letter stays open long enough for it
                  // (a clip without a known length gets a full 30 s).
                  mediaMs: switch (_heartMediaKind(hv)) {
                    'video' || 'voice' || 'song' =>
                      (hv['media_duration'] as num?)?.toInt() ?? 30000,
                    _ => null,
                  },
                  onLocked: () => showToast(context,
                      'This heart is for ${_heartForLabel(msg) ?? 'someone else'} 💌'),
                ),
              ),
            ],
          ),
          ),
          // Reactions on a heart (❤️ 😍 … from the letter card or the menu)
          // — they were saved but never drawn under hearts.
          Builder(builder: (_) {
            final rx = _reactionsOf(msg);
            if (rx.isEmpty) return const SizedBox.shrink();
            return Padding(
              padding: EdgeInsets.only(top: 2, left: isMe ? 0 : 34),
              child: Wrap(
                spacing: 3,
                children: [
                  for (final e in rx)
                    GestureDetector(
                      onTap: () => _addReaction(msg, e),
                      child: _isSongReaction(e)
                          ? _songReactionChip(e, scheme)
                          : Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: scheme.surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(Radii.md),
                                border: Border.all(
                                    color:
                                        scheme.outlineVariant.withAlpha(80)),
                              ),
                              child: AnimatedReaction(emoji: e, size: 15),
                            ),
                    ),
                ],
              ),
            );
          }),
          // ONE frosted pill under the heart: its status (receipt / opens-at)
          // and the time + ticks, side by side. Frosted + dark so it reads
          // the same on any wallpaper, light or dark.
          Builder(builder: (_) {
            final st = heartStatus(
              isMe: isMe,
              unlockAt: (msg['unlock_at'] ?? '').toString().isEmpty
                  ? null
                  : parseServerTime(msg['unlock_at'].toString()),
              openedAt: (msg['opened_at'] ?? '').toString().isEmpty
                  ? null
                  : parseServerTime(msg['opened_at'].toString()),
              sentAt: (msg['timestamp'] ?? '').toString().isEmpty
                  ? null
                  : parseServerTime(msg['timestamp'].toString()),
              isGroup: _isGroup,
              // Group heart for one member → "Only Neema can open it" /
              // "Neema opened it"; for everyone → "For everyone · 2 of 5".
              forName: _heartForLabel(msg),
              forMe: (msg['heart_for']?.toString() ?? '') == (_myId ?? '-'),
              targetOpened: _heartOpens(msg)
                  .containsKey(msg['heart_for']?.toString() ?? '-'),
              iOpened: _myHeartOpen(msg) != null,
              openCount: _heartOpens(msg).length,
              // A heart for one member has exactly one possible opener.
              openTotal: (msg['heart_for']?.toString() ?? '').isNotEmpty
                  ? 1
                  : (_groupMembers.length > 1
                      ? _groupMembers.length - 1
                      : null),
            );
            final showTime = showAvatar || isFirst;
            if (st == null && !showTime) return const SizedBox.shrink();
            final warm = st?.warm == true;
            // My heart's opened receipt speaks the shared book: closed while
            // waiting, opening in colour when they open it (one book — it
            // replaces both the receipt icon and the delivery ticks).
            final receipt = isMe &&
                st != null &&
                st.icon != Icons.hourglass_top_rounded &&
                st.icon != Icons.lock_rounded &&
                const {'sending', 'failed', 'queued'}
                    .every((x) => msg['status']?.toString() != x);
            // A quiet, near-colourless frosted pill (like a bubble's own
            // timestamp, not a badge): frosted glass in the page's tone with
            // neutral grey text — dark grey on light, soft white on dark — so
            // it reads on any wallpaper or theme without competing.
            final ink = isDark
                ? Colors.white.withValues(alpha: 0.78)
                : const Color(0xFF5E5A5C);
            final inkSoft = isDark
                ? Colors.white.withValues(alpha: 0.55)
                : const Color(0xFF8A8587);
            // Opened: the theme colour, toned to stay subtle.
            final rose = isDark
                ? Color.lerp(accent, Colors.white, 0.45)!
                : Color.lerp(accent, Colors.black, 0.15)!;
            return Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Align(
                alignment:
                    isMe ? Alignment.centerRight : Alignment.centerLeft,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(Radii.md),
                  // No live blur: re-blurring under the text whenever
                  // anything near it repainted made the time shimmer on
                  // desktop. A slightly firmer frost reads the same.
                  child: RepaintBoundary(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 9, vertical: 3.5),
                      decoration: BoxDecoration(
                        color: isDark
                            ? Colors.black.withValues(alpha: 0.42)
                            : Colors.white.withValues(alpha: 0.74),
                        borderRadius: BorderRadius.circular(Radii.md),
                        border: Border.all(
                            color: isDark
                                ? Colors.white.withValues(alpha: 0.08)
                                : Colors.black.withValues(alpha: 0.05)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (st != null) ...[
                            if (receipt)
                              _heartBook(msg,
                                  muted: inkSoft,
                                  read: rose,
                                  total: (msg['heart_for']?.toString() ?? '')
                                          .isNotEmpty
                                      ? 1
                                      : (_groupMembers.length > 1
                                          ? _groupMembers.length - 1
                                          : null))
                            else
                              Icon(st.icon,
                                  size: 11.5,
                                  color: warm ? rose : inkSoft),
                            const SizedBox(width: 4),
                            // Long names ("Only … can open it") ellipsize
                            // instead of pushing the pill off-screen.
                            Flexible(
                              child: Text(st.text,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: 0.2,
                                      color: warm ? rose : ink)),
                            ),
                            if (showTime)
                              Container(
                                width: 3,
                                height: 3,
                                margin:
                                    const EdgeInsets.symmetric(horizontal: 6),
                                decoration: BoxDecoration(
                                  color: inkSoft,
                                  shape: BoxShape.circle,
                                ),
                              ),
                          ],
                          if (showTime) ...[
                            Text(_timeOnly(msg['timestamp'] ?? ''),
                                style: TextStyle(
                                    fontSize: 10.5, color: ink)),
                            if (isMe && !receipt) ...[
                              const SizedBox(width: 3),
                              _buildStatusIcon(msg,
                                  muted: inkSoft, read: rose),
                            ],
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildBubble(Map<String, dynamic> msg, bool isMe, bool isDark,
      bool showAvatar, bool isFirst, bool showTail) {
    final scheme = Theme.of(context).colorScheme;
    final content = msg['content'] as String? ?? '';
    final hasQuote = content.startsWith('> ');
    String? quotedText;
    String mainText = content;

    if (hasQuote) {
      final lines = content.split('\n');
      final quoteLines = lines
          .takeWhile((l) => l.startsWith('> '))
          .map((l) => l.substring(2))
          .toList();
      quotedText = quoteLines.join('\n');
      mainText = lines.skip(quoteLines.length + 1).join('\n').trim();
    }

    // Tombstone: delete-for-everyone keeps the row but blanks its content.
    final tomb = msg['is_deleted'] == true;
    // 🔒 Sent before this device was set up: the friend who has it can send
    // it again — it then shows right here, marked "Resent".
    final lockedHere = !tomb &&
        !_isGroup &&
        (msg['message_type'] ?? 'text') == 'text' &&
        content.trim() == SealIngress.lockedNoKey;
    final resent = lockedHere ? _resentTextFor(msg['id'].toString()) : null;
    if (resent != null) mainText = resent;
    final reactions = tomb ? const <String>[] : _reactionsOf(msg);
    // Media attachment?
    final msgType = (msg['message_type'] as String?) ?? 'text';
    if (!tomb && msgType == 'heart') {
      return _buildHeartBubble(msg, isMe, isDark, showAvatar, isFirst,
          groupEdge: showTail);
    }
    final mediaRel = msg['media_url'] as String?;
    // A pending (optimistic) media message has no server URL yet, but it IS a
    // media bubble — render it from its local preview / placeholder.
    final pending = msg['__pending'] == true;
    final pendingMedia = pending &&
        (msgType == 'image' ||
            msgType == 'video' ||
            msgType == 'audio' ||
            msgType == 'song' ||
            msgType == 'file');
    final isMedia = !tomb &&
        msgType != 'text' &&
        ((mediaRel != null && mediaRel.isNotEmpty) || pendingMedia);
    // A call-log entry (auto-posted when an Aluta call ends).
    final isCall = !tomb && msgType == 'call';
    // A "listen together" log entry (posted when a live session ends/declines).
    final isLive = !tomb && msgType == 'live';
    // Shared location / contact cards (attach sheet). Their JSON lives in
    // `content`; the card renders it, so the raw text is suppressed below.
    final isLocation = !tomb && msgType == 'location';
    final isContact = !tomb && msgType == 'contact';
    final isPoll = !tomb && msgType == 'poll';
    // A lone fraction — the auto-converted glyph "½" OR a still-raw "1/2" —
    // renders big and bubble-less too, like a single emoji. Apply fraction
    // glyphs first so the test (and the big Text below) use the glyph form
    // regardless of whether the composer already converted it or the platform
    // fired the auto-convert at all.
    final emojiMain = applyFractions(mainText);
    final emojiOnly =
        !tomb && !hasQuote && !isMedia && _isEmojiOnly(emojiMain);
    // Image + caption: _imageCaption adapts per caption length — float (photo
    // left, text beside then below) when the text is long enough to fill the
    // side, else stacked under the photo — so there is never a blank gap. Both
    // render text through FloatColumn/WrappableText for a consistent font.
    // Photos sent together: this (the album's newest) shows them all as one
    // grid, its caption under it.
    // (Not tied to isMedia: a member still uploading, or one that failed,
    // still belongs to its grid.)
    final album = !tomb && msgType == 'image' ? _albumOf(msg) : null;
    if (album != null) {
      // Each photo can carry its own caption: all of them show under the
      // grid, oldest first.
      mainText = _albumCaptions(album);
    }
    final imgCap = isMedia &&
        !pending &&
        album == null &&
        msgType == 'image' &&
        mainText.trim().isNotEmpty;

    // ── Bubble colours ──────────────────────────────────────────────────────
    // Sent messages use the brand red family (not WhatsApp green): a soft warm
    // rose on light, a deep muted maroon on dark — both easy on the eyes and
    // clearly "mine". Received bubbles stay a clean neutral (white / charcoal).
    // Honour the user's custom bubble theme (Appearance → Message bubbles):
    // their picks apply to every chat, with text/links derived for contrast so
    // the same colour reads well in both light and dark mode.
    final bool customBubbles = bubbleCustomEnabled;
    final bool onPhoto = chatBackgroundSmart(_convKey,
            isGroup: _isGroup, bonded: _bondedHere)
        .isPhoto;
    final Color sentBubble = customBubbles
        ? bubbleSentColor
        : (isDark ? const Color(0xFF4C2328) : const Color(0xFFFBDCDB));
    final Color recvBubble = customBubbles
        ? bubbleRecvColor
        : (isDark ? const Color(0xFF241E20) : Colors.white);
    final bubbleColor = isMe ? sentBubble : recvBubble;
    // Warm near-white text on the dark maroon; deep maroon text on the rose.
    final Color onSent = customBubbles
        ? bubbleTextOn(sentBubble)
        : (isDark ? const Color(0xFFF6E1E1) : const Color(0xFF4A141A));
    final Color onRecv =
        customBubbles ? bubbleTextOn(recvBubble) : scheme.onSurface;
    final textColor = isMe ? onSent : onRecv;
    // Tappable links: readable + clearly a link on either bubble colour.
    final Color linkColor = customBubbles
        ? bubbleLinkOn(isMe ? sentBubble : recvBubble)
        : (isDark
            ? const Color(0xFF9FD0FF)
            : (isMe ? const Color(0xFF0B4EA2) : const Color(0xFF1565C0)));
    // Accent for the quote bar / quoted author / Glow card, kept readable on
    // this very bubble (any custom bubble theme or accent).
    final quoteBarColor = bubbleTintOn(
        isMe
            ? (isDark ? const Color(0xFFFF8A93) : scheme.primary)
            : scheme.primary,
        isMe ? sentBubble : recvBubble,
        min: 3.6);
    // Cap the quoted-reply preview so a long quote can't stretch the bubble
    // past what the actual message needs: size it to the message's own width
    // (a readable minimum, up to the bubble max). The quote truncates with an
    // ellipsis and stays tappable (via _jumpToQuoted) to read the original.
    double quoteMaxWidth = double.infinity;
    if (quotedText != null) {
      final screenW = MediaQuery.of(context).size.width;
      final bubbleMax = (screenW * 0.72).clamp(220.0, 560.0);
      final mp = TextPainter(
        text: TextSpan(text: mainText, style: _capStyle(textColor)),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      quoteMaxWidth = (mp.width + 20).clamp(160.0, bubbleMax);
    }
    // Muted + "read" accent for the timestamp/ticks, tuned per bubble.
    // Derived from the ACTUAL bubble colour (default or custom, light or dark)
    // so the time and ticks always stay readable — fixed greys/blues vanished
    // on some custom colours and after switching theme.
    final sentMuted = bubbleMutedOn(sentBubble);
    final recvMuted = bubbleMutedOn(recvBubble);
    // Opened book: the theme colour, nudged to stay readable on this bubble.
    final sentRead = bubbleTintOn(
        accentInk(Theme.of(context).colorScheme), sentBubble,
        min: 3.0);
    // Sent/delivered ticks: the muted colour; read ones switch to sentRead.
    final tickGray = sentMuted;
    // Subtle border to lift each bubble off the wallpaper.
    final bubbleBorder = customBubbles
        ? bubbleBorderOn(isMe ? sentBubble : recvBubble)
        : (isMe
            ? (isDark
                ? Colors.white.withAlpha(16)
                : scheme.primary.withAlpha(46))
            : (isDark
                ? Colors.white.withAlpha(20)
                : Colors.black.withAlpha(14)));

    // ── Bubble shape: a little beak/tail on the FIRST bubble of each group
    // (top-most / oldest of the run), pointing to its sender's side. Every
    // bubble reserves the same tail-side gutter so the run aligns straight.
    const tailSize = 7.0;
    final bubbleShape = _BubbleBorder(
      radius: 18,
      tailSize: tailSize,
      tailOnRight: isMe,
      showTail: showTail,
      side: BorderSide(color: bubbleBorder, width: 0.8),
    );

    // ── Spacing: tighter between grouped messages ──────────────────────────
    // A clear breath where the sender changes; snug inside a run. Keyed off
    // the group edge (showTail), not the avatar — my own bubbles never show
    // an avatar, so they used to sit tight even minutes apart.
    final topPad = showTail ? 10.0 : 2.0;

    // In a GROUP, received bubbles carry the sender's own name + avatar (so you
    // can tell who said what). For DMs these are unused (the friend is implied).
    final Map senderMap = (msg['sender'] as Map?) ?? const {};
    final String senderName = (senderMap['username'] ?? '').toString();
    final String senderAvatar = (senderMap['avatar_url'] ?? '').toString();
    final String senderPhone = (senderMap['phone'] ?? '').toString();
    // Which avatar/name/phone to show on this received bubble.
    final String rxAvatar = _isGroup ? senderAvatar : _friendAvatar;
    final String rxName = _isGroup ? senderName : widget.friendName;
    final String rxPhone = _isGroup ? senderPhone : '';
    // Personal touch: if this sender's number is saved in the user's phone book,
    // show YOUR saved name for them (clean, no ~/number). Otherwise fall back to
    // their app username with a ~ and the number.
    final String? savedName =
        rxPhone.isNotEmpty ? ContactNames.instance.nameFor(rxPhone) : null;
    final bool inPhonebook = savedName != null && savedName.isNotEmpty;
    final String headerName = inPhonebook ? savedName : '~ $rxName';

    final msgId = msg['id'].toString();
    final key = _msgKeys.putIfAbsent(msgId, () => GlobalKey());
    // Jumped to → the bubble ripples rings in its own outline + colour.
    final ringFor = _highlightedId == msgId ? _ringPulse : 0;
    return Container(
      key: key,
      padding: EdgeInsets.only(
        top: topPad,
        left: isMe ? 56 : 6,
        right: isMe ? 6 : 56,
      ),
      child: Column(
        crossAxisAlignment:
            isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          _SwipeToReply(
            isMe: isMe,
            onReply: () {
              Haptics.selectionClick();
              setState(() => _replyTo = msg);
              FocusScope.of(context).requestFocus(FocusNode());
            },
            // Swipe left → Forward (not for unsent, deleted or call/live logs).
            onForward: (tomb ||
                    isCall ||
                    isLive ||
                    msgId.startsWith('tmp-') ||
                    pending)
                ? null
                : () => _showForwardPicker(msg),
            child: _HoverChevron(
              enabled: MediaQuery.of(context).size.width >= 640,
              isMe: isMe,
              onOpen: (pos) =>
                  _showMessageMenu(context, msg, anchor: pos),
              reactions: (tomb || pending || msgId.startsWith('tmp-'))
                  ? const []
                  : _reactionOrder(),
              mine: _myReactionOn(msg),
              onReact: (e) => _addReaction(msg, e),
              onReply: (tomb || pending || msgId.startsWith('tmp-'))
                  ? null
                  : () {
                      setState(() => _replyTo = msg);
                      _composerFocus.requestFocus();
                    },
              // Double-tap a text message → ❤️ (again → take it back) —
              // watched without holding back the taps inside (links, the
              // quoted reply, Read more fire at once).
              child: QuickDoubleTap(
              onDoubleTap: ((msg['message_type'] ?? 'text') == 'text' &&
                      !tomb &&
                      !pending)
                  ? () => _quickHeart(msg)
                  : null,
              // A single tap still does what a tap on the conversation does.
              onTap: _leaveTyping,
              child: GestureDetector(
              // Press → the menu opens with the emoji strip; keep the finger
              // down and SLIDE onto an emoji, let go → reacted. Let go
              // elsewhere → the menu simply stays open.
              onLongPressStart: (d) {
                Haptics.hold(); // the long-press landed
                _ReactSlide.begin();
                _showMessageMenu(context, msg, anchor: d.globalPosition);
              },
              onLongPressMoveUpdate: (d) =>
                  _ReactSlide.move(d.globalPosition),
              onLongPressEnd: (_) => _ReactSlide.end(),
              onSecondaryTapDown: (d) =>
                  _showMessageMenu(context, msg, anchor: d.globalPosition),
              child: Row(
              mainAxisAlignment:
                  isMe ? MainAxisAlignment.end : MainAxisAlignment.start,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                // Avatar (friend only, last message in each group)
                if (!isMe)
                  SizedBox(
                    width: 30,
                    child: showAvatar
                        ? CircleAvatar(
                            radius: 13,
                            backgroundColor: scheme.primaryContainer,
                            backgroundImage: rxAvatar.isNotEmpty
                                ? authNetworkImageProvider(fullMediaUrl(rxAvatar), mediaAuthHeaders(fullMediaUrl(rxAvatar)), cacheSize: 78)
                                : null,
                            child: rxAvatar.isNotEmpty
                                ? null
                                : Text(
                                    rxName.isNotEmpty
                                        ? rxName[0].toUpperCase()
                                        : '?',
                                    style: TextStyle(
                                      color: scheme.onPrimaryContainer,
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                          )
                        : const SizedBox(),
                  ),
                if (!isMe) const SizedBox(width: 4),

                // Keepsake quick icon — hugs the bubble's inner side (left for
                // my bubbles): hover-revealed on desktop, persistent on phone.
                if (isMe && _canHarmony && _isQuickKeepBubble(msg)) ...[
                  _KeepSideButton(
                    isPhone: MediaQuery.of(context).size.width < 640,
                    starsOn: _quickStarsOn,
                    onKeep: () => _keepsakeMessage(msg),
                  ),
                  const SizedBox(width: 3),
                ],

                // ── Emoji-only: no bubble, just big emoji ─────────────
                if (emojiOnly)
                  // Neon red, like every ordinary bubble, in a soft rounded
                  // outline around the emoji.
                  JumpRings(
                    trigger: ringFor,
                    color: JumpRings.neonRed,
                    neon: true,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      // Its own small time beside it — a message of its
                      // own, not a caption for what comes next.
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            emojiMain,
                            // A fraction is drawn a little smaller than an
                            // emoji, so it doesn't shout.
                            style: TextStyle(
                                fontSize: _isFractionOnly(emojiMain) ? 30 : 40,
                                height: 1.2),
                          ),
                          const SizedBox(width: 6),
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Text(
                              _timeOnly((msg['timestamp'] ?? '').toString()),
                              style: TextStyle(
                                fontSize: 11,
                                color: scheme.onSurfaceVariant
                                    .withValues(alpha: 0.85),
                              ),
                            ),
                          ),
                          // Mine: the same book as a bubble's (sent →
                          // delivered → opened when read).
                          if (isMe) ...[
                            const SizedBox(width: 3),
                            Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: _buildStatusIcon(msg,
                                  muted: scheme.onSurfaceVariant,
                                  read: accentInk(scheme)),
                            ),
                          ],
                        ],
                      ),
                    ),
                  )
                else
                // ── Normal bubble ─────────────────────────────────────
                // Capped so a long message on a wide screen stays a
                // readable column (like any chat app), not a full-width bar.
                Flexible(
                  child: ConstrainedBox(
                  constraints: BoxConstraints(
                      maxWidth: isMedia ? double.infinity : 520),
                  // A reaction rides on the bubble's bottom-left corner.
                  child: _withReactionChip(msg, isMe, reactions, scheme,
                      isDark, JumpRings(
                    trigger: ringFor,
                    shape: bubbleShape,
                    // Aluta's signature: every ordinary bubble ripples in
                    // neon red, whatever the theme or bubble colour (hearts
                    // keep their own mood colour).
                    color: JumpRings.neonRed,
                    neon: true,
                    child: Container(
                    decoration: ShapeDecoration(
                      color: bubbleColor,
                      shape: bubbleShape,
                      // On a PHOTO wallpaper (any brightness, any busyness)
                      // lift bubbles harder so text never sinks into the
                      // picture; patterns keep the light shadow.
                      shadows: onPhoto
                          ? [
                              BoxShadow(
                                color: Colors.black.withAlpha(isDark ? 110 : 56),
                                blurRadius: Depth.md,
                                offset: const Offset(0, 4),
                              ),
                              BoxShadow(
                                color: Colors.black.withAlpha(isDark ? 60 : 24),
                                blurRadius: Depth.xs,
                                offset: const Offset(0, 1),
                              ),
                            ]
                          : [
                              BoxShadow(
                                color: Colors.black.withAlpha(isDark ? 46 : 20),
                                blurRadius: Depth.sm,
                                offset: const Offset(0, 3),
                              ),
                            ],
                    ),
                    // Reserve the tail-side gutter on EVERY bubble (not just
                    // the one with the beak) so a grouped run aligns straight.
                    padding: EdgeInsets.only(
                        left: 11 + (!isMe ? tailSize : 0),
                        right: 11 + (isMe ? tailSize : 0),
                        top: 8,
                        bottom: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // ── Group sender header INSIDE the top of the first
                        // bubble of each sender's run. If the number is saved in
                        // your phone book we show YOUR name for them; otherwise
                        // their app username (~) and number, WhatsApp-style. ──
                        if (_isGroup && !isMe && isFirst && rxName.isNotEmpty && !tomb)
                          // Sender identity gets its own zone — a coloured
                          // accent tab, a quiet label typeface, and a hairline
                          // that dissolves toward the edge — so it never reads
                          // as the first line of the message. Tap to open the
                          // member's profile.
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => _openMemberProfile(
                                rxName,
                                rxPhone,
                                senderAvatar,
                                int.tryParse(
                                    msg['sender_id']?.toString() ?? '')),
                            child: Padding(
                              padding:
                                  const EdgeInsets.only(bottom: 6, right: 6),
                              // Cap the sender header so a long name + number
                              // can't stretch a media bubble wider than its
                              // media (which leaves a blank gap on desktop).
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                    maxWidth: isMedia ? 248 : 320),
                                child: IntrinsicWidth(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.center,
                                      children: [
                                        Container(
                                          width: 3,
                                          height: 12,
                                          decoration: BoxDecoration(
                                            color: _senderColor(
                                                inPhonebook
                                                    ? headerName
                                                    : rxName,
                                                isDark,
                                                on: bubbleColor),
                                            borderRadius:
                                                BorderRadius.circular(2),
                                          ),
                                        ),
                                        const SizedBox(width: 7),
                                        Flexible(
                                          child: Text(
                                            headerName,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w700,
                                              letterSpacing: 0.25,
                                              height: 1.0,
                                              color: _senderColor(
                                                  inPhonebook
                                                      ? headerName
                                                      : rxName,
                                                  isDark,
                                                  on: bubbleColor),
                                            ),
                                          ),
                                        ),
                                        if (_isMemberAdmin(
                                            msg['sender_id'])) ...[
                                          const SizedBox(width: 6),
                                          _adminTag(scheme, on: bubbleColor),
                                        ],
                                        // 👑 the group's jam DJ this week.
                                        if (_isGroup &&
                                            _jamDjId() ==
                                                msg['sender_id']
                                                    ?.toString()) ...[
                                          const SizedBox(width: 6),
                                          _djTag(scheme, on: bubbleColor),
                                        ],
                                        if (!inPhonebook &&
                                            rxPhone.isNotEmpty) ...[
                                          const SizedBox(width: 10),
                                          Text(
                                            rxPhone,
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w400,
                                              letterSpacing: 0.2,
                                              color: bubbleMutedOn(bubbleColor),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Container(
                                      height: 1,
                                      margin: const EdgeInsets.only(left: 10),
                                      decoration: BoxDecoration(
                                        gradient: LinearGradient(
                                          colors: [
                                            _senderColor(
                                                    inPhonebook
                                                        ? headerName
                                                        : rxName,
                                                    isDark,
                                                    on: bubbleColor)
                                                .withAlpha(
                                                    isDark ? 120 : 95),
                                            Colors.transparent,
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              ),
                            ),
                          ),
                        // ── Deleted tombstone ─────────────────────────
                        if (tomb)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.do_not_disturb_alt_rounded,
                                  size: 15, color: textColor.withAlpha(120)),
                              const SizedBox(width: 6),
                              Text(
                                'This message was deleted',
                                style: TextStyle(
                                  color: textColor.withAlpha(160),
                                  fontStyle: FontStyle.italic,
                                  fontSize: 14,
                                ),
                              ),
                            ],
                          ),
                        // ── Text the server swept before THIS device saved
                        // it (older store-and-forward behaviour): say so instead
                        // of showing an empty bubble with only a time. ──
                        if (!tomb &&
                            msgType == 'text' &&
                            msg['purged'] == true &&
                            content.trim().isEmpty)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.history_toggle_off_rounded,
                                  size: 15, color: textColor.withAlpha(120)),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  'Message not saved on this device',
                                  style: TextStyle(
                                    color: textColor.withAlpha(160),
                                    fontStyle: FontStyle.italic,
                                    fontSize: 14,
                                  ),
                                ),
                              ),
                              // Whoever has it can send it again.
                              TextButton(
                                style: TextButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8)),
                                onPressed: () => _askResendFor(msg),
                                child: const Text('Ask to resend'),
                              ),
                            ],
                          ),
                        // ── Quoted reply (tap to jump to original) ─────
                        if (!tomb && quotedText != null)
                          GestureDetector(
                            // A status quote opens the status itself.
                            onTap: () => _isStatusQuote(quotedText!)
                                ? _openQuotedStatus(
                                    quotedText,
                                    _isStatusNudgeQuote(quotedText)
                                        ? isMe
                                        : !isMe)
                                : _jumpToQuoted(quotedText, fromId: msgId),
                            child: ConstrainedBox(
                              constraints:
                                  BoxConstraints(maxWidth: quoteMaxWidth),
                              child: Container(
                            margin: const EdgeInsets.only(bottom: 7),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                              color: Colors.black.withAlpha(30),
                              borderRadius: BorderRadius.circular(Radii.md),
                              border: Border(
                                left: BorderSide(
                                    color: quoteBarColor, width: 3),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _quotedAuthor(quotedText, isMe, replyId: msgId),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: quoteBarColor,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  quotedText,
                                  style: TextStyle(
                                    color: textColor.withAlpha(175),
                                    fontSize: 12,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                            ),
                            ),
                          ),

                        // ── Message body (media and/or text) ──────────
                        if (isCall) _callLogContent(msg, isMe, textColor),
                        if (isLive) _liveLogContent(msg, isMe, textColor),
                        if (isLocation)
                          _locationContent(msg, isMe, textColor, scheme),
                        if (isContact)
                          _contactContent(msg, isMe, textColor, scheme),
                        if (isPoll)
                          _pollContent(msg, isMe, textColor, scheme),
                        if (album != null)
                          _albumGrid(album)
                        else if (isMedia && !imgCap)
                          _mediaContent(msgType, mediaRel ?? '', msg, isMe,
                              textColor, scheme,
                              caption: msgType == 'video' ? mainText : null),
                        if (imgCap)
                          _imageCaption(fullMediaUrl(mediaRel ?? ''), mainText,
                              textColor, linkColor),
                        // A shared song shows its title inside the card, so skip
                        // the duplicate text line. Call/live logs store their
                        // outcome in `content` (rendered above), so skip that too.
                        if (!tomb &&
                            msgType != 'song' &&
                            msgType != 'call' &&
                            msgType != 'live' &&
                            msgType != 'location' &&
                            msgType != 'contact' &&
                            msgType != 'poll' &&
                            msgType != 'video' &&
                            !imgCap &&
                            mainText.trim().isNotEmpty)
                          Padding(
                            padding: EdgeInsets.only(top: isMedia ? 6 : 0),
                            // A Glow card shared from the Glow feed renders
                            // as a little card, not a plain paragraph.
                            child: _glowCardBubble(
                                    mainText, textColor, quoteBarColor) ??
                                _bubbleTextOnly(
                                    mainText, textColor, linkColor),
                          ),
                        // Someone nudged you about their status: answer in
                        // one tap (shown while it's the newest message).
                        if (lockedHere)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: resent != null
                                ? Text('↻ Resent by $_peerFirst',
                                    style: TextStyle(
                                        fontSize: 11,
                                        fontStyle: FontStyle.italic,
                                        color: textColor.withValues(alpha: 0.7)))
                                : Wrap(
                                    spacing: 12,
                                    children: [
                                      InkWell(
                                        borderRadius:
                                            BorderRadius.circular(Radii.md),
                                        onTap: () => _askResendFor(msg),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                              vertical: 3),
                                          child: Text(
                                              'Ask $_peerFirst to send it again',
                                              style: TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w700,
                                                  color: linkColor)),
                                        ),
                                      ),
                                      // Or from my own other device, which
                                      // can still read it.
                                      InkWell(
                                        borderRadius:
                                            BorderRadius.circular(Radii.md),
                                        onTap: () => Navigator.of(context).push(
                                            MaterialPageRoute(
                                                builder: (_) =>
                                                    const BringMessagesScreen())),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                              vertical: 3),
                                          child: Text('From my other device',
                                              style: TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w700,
                                                  color: linkColor)),
                                        ),
                                      ),
                                    ],
                                  ),
                          ),
                        if (!isMe &&
                            !tomb &&
                            quotedText != null &&
                            (quotedText.startsWith('👀 Caught you on my status') ||
                                quotedText.startsWith('👀 You viewed my status')) &&
                            _messages.isNotEmpty &&
                            _messages.first['id'] == msg['id'])
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: _statusNudgeAnswer(
                                quotedText.contains('🎵'), quoteBarColor),
                          ),

                        // ── Time + delivery status ────────────────────
                        // Shown only on last message of group (showAvatar)
                        // or standalone, to reduce visual noise.
                        if (showAvatar || isFirst || (isMe && pending))
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              mainAxisAlignment: isMe
                                  ? MainAxisAlignment.end
                                  : MainAxisAlignment.start,
                              children: [
                                if (msg['edited'] == true && !tomb) ...[
                                  Text(
                                    'edited',
                                    style: TextStyle(
                                      fontSize: 9.5,
                                      fontStyle: FontStyle.italic,
                                      color: isMe ? sentMuted : recvMuted,
                                    ),
                                  ),
                                  const SizedBox(width: 5),
                                ],
                                Text(
                                  _timeOnly(msg['timestamp'] ?? ''),
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: isMe ? sentMuted : recvMuted,
                                  ),
                                ),
                                if (isMe) ...[
                                  const SizedBox(width: 3),
                                  _buildStatusIcon(msg,
                                      muted: tickGray, read: sentRead),
                                ],
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                  )), // JumpRings
                  ),
                ),
                if (!isMe && _canHarmony && _isQuickKeepBubble(msg)) ...[
                  const SizedBox(width: 3),
                  _KeepSideButton(
                    isPhone: MediaQuery.of(context).size.width < 640,
                    starsOn: _quickStarsOn,
                    onKeep: () => _keepsakeMessage(msg),
                  ),
                ],
              ],
            ),
            ))),
          ),
          // Reactions sit ON the bubble's bottom edge (half over it), not on
          // a row of their own — and the "seen" photo rides beside them —
          // so a reacted message takes barely more room than a plain one.
          // Emoji-only messages have no bubble → their reactions keep the
          // strip below; a reacted bubble's "seen" photo sits on that line.
          if (reactions.isNotEmpty && emojiOnly)
            _reactionOverlap(msg, isMe, scheme, isDark,
                seen: isMe &&
                    !_isGroup &&
                    msg['id'].toString() == _seenByFriendId),
        ],
      ),
    );
  }

  /// Who reacted with what: {userId: emoji}.
  /// (🔒 Sealed reactions opened on this device.)
  Map<String, String> _reactionMap(Map<String, dynamic> msg) =>
      SealReacts.opened(msg['reactions'], onOpened: _repaintReactions);

  void _repaintReactions() {
    if (mounted) setState(() {});
  }

  String _reactorName(String uid) {
    if (uid == _myId) return 'You';
    if (!_isGroup) return _livePeerLabel;
    for (final m in _groupMembers) {
      if ((m['id'] ?? m['user_id'])?.toString() == uid) {
        return ContactNames.instance.displayName(
            of: m, registered: (m['username'] ?? 'Member').toString());
      }
    }
    return 'Member';
  }

  /// The reaction chip, overlapping the bubble's bottom corner: one pill with
  /// the emojis (each once, most-used first) + a count when more than one
  /// person reacted; song reactions keep their own chip beside it. Tap → who
  /// reacted with what. [seen] adds the friend's tiny "seen" photo next to it.
  Widget? _reactionChipRow(
      Map<String, dynamic> msg, ColorScheme scheme, bool isDark) {
    final map = _reactionMap(msg);
    final counts = <String, int>{};
    for (final e in map.values) {
      if (!_isSongReaction(e)) counts[e] = (counts[e] ?? 0) + 1;
    }
    final emojis = counts.keys.toList()
      ..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    final songs = map.values.where(_isSongReaction).toSet().toList();
    final mineOn = map[_myId];

    final pill = emojis.isEmpty
        ? null
        : GestureDetector(
            onTap: () => _showReactors(msg),
            child: TweenAnimationBuilder<double>(
              // A small pop whenever the set of reactions changes.
              key: ValueKey('rx_${msg['id']}_${map.length}_${emojis.join()}'),
              tween: Tween(begin: 0.6, end: 1),
              duration: Motion.emphasized,
              curve: Curves.easeOutBack,
              builder: (_, s, child) =>
                  Transform.scale(scale: s, child: child),
              child: Container(
                height: 24,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                // One clean edge only (the accent outline + a drop shadow
                // read as a double line under the emoji). Mine → a soft
                // accent tint inside instead of a coloured outline.
                decoration: BoxDecoration(
                  color: mineOn != null && counts.containsKey(mineOn)
                      ? Color.alphaBlend(
                          scheme.primary.withValues(alpha: isDark ? 0.22 : 0.12),
                          isDark ? scheme.surfaceContainerHigh : scheme.surface)
                      : (isDark ? scheme.surfaceContainerHigh : scheme.surface),
                  borderRadius: BorderRadius.circular(Radii.md),
                  border: Border.all(
                      width: 0.8,
                      color: scheme.outlineVariant.withValues(alpha: 0.35)),
                ),
                // Each emoji with ITS OWN count (❤️ 3 · 😂 2) — in a group you
                // see how many people picked each one; "+n" when more kinds
                // than fit.
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  for (var k = 0; k < emojis.length && k < 4; k++) ...[
                    if (k > 0) const SizedBox(width: 5),
                    AnimatedReaction(emoji: emojis[k], size: 14),
                    if (counts[emojis[k]]! > 1)
                      Padding(
                        padding: const EdgeInsets.only(left: 2),
                        child: Text('${counts[emojis[k]]}',
                            style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: emojis[k] == mineOn
                                    ? scheme.primary
                                    : scheme.onSurfaceVariant,
                                fontFeatures: const [
                                  FontFeature.tabularFigures()
                                ])),
                      ),
                  ],
                  if (emojis.length > 4)
                    Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Text('+${emojis.length - 4}',
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: scheme.onSurfaceVariant)),
                    ),
                ]),
              ),
            ),
          );

    final row = Row(mainAxisSize: MainAxisSize.min, children: [
      for (final s in songs)
        Padding(
          padding: const EdgeInsets.only(right: 4),
          child: GestureDetector(
            onTap: () => _addReaction(msg, s),
            child: _songReactionChip(s, scheme),
          ),
        ),
      ?pill,
    ]);
    return (pill == null && songs.isEmpty) ? null : row;
  }

  Widget _reactionOverlap(
      Map<String, dynamic> msg, bool isMe, ColorScheme scheme, bool isDark,
      {bool seen = false}) {
    final row = _reactionChipRow(msg, scheme, isDark) ?? const SizedBox();

    // Emoji-only messages (no bubble): a short strip lifted up under the
    // emoji, on its side.
    return SizedBox(
      height: 17,
      width: double.infinity,
      child: Stack(clipBehavior: Clip.none, children: [
        Positioned(
          top: -8,
          right: isMe ? (seen ? 34 : 10) : null,
          left: isMe ? null : 40,
          child: row,
        ),
        // The friend's "seen" photo on the same line, at the outer edge.
        if (seen)
          Positioned(
            top: 1,
            right: 10,
            child: _buildSeenAvatar(scheme, inline: true),
          ),
      ]),
    );
  }

  /// The bubble + its reaction chip overlapping the bottom-left corner (the
  /// chip area counts as part of the row, so the whole chip is tappable).
  Widget _withReactionChip(Map<String, dynamic> msg, bool isMe,
      List<String> reactions, ColorScheme scheme, bool isDark, Widget bubble) {
    if (reactions.isEmpty) return bubble;
    final chip = _reactionChipRow(msg, scheme, isDark);
    if (chip == null) return bubble;
    // Mine: bottom-RIGHT corner, with the friend's "seen" photo right
    // beside it on the same compact line (dipping only a little into the
    // bubble, below the time + ticks). Theirs: bottom-left, past the tail.
    final at = _messages.indexOf(msg);
    final seen = isMe &&
        !_isGroup &&
        (at >= 0 ? _seenHere(at) : msg['id'].toString() == _seenByFriendId);
    return Stack(clipBehavior: Clip.none, children: [
      Padding(
          padding: EdgeInsets.only(bottom: isMe ? 18 : 14), child: bubble),
      Positioned(
        bottom: 0,
        right: isMe ? 0 : null,
        left: isMe ? null : 22,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          chip,
          if (seen) ...[
            const SizedBox(width: 4),
            _buildSeenAvatar(scheme, inline: true),
          ],
        ]),
      ),
    ]);
  }

  /// Tap a reaction chip → who reacted with what (tap mine to remove it).
  void _showReactors(Map<String, dynamic> msg) {
    final map = _reactionMap(msg);
    if (map.isEmpty) return;
    final scheme = Theme.of(context).colorScheme;
    // Grouped by emoji (most-picked first), me first within each.
    final perEmoji = <String, int>{};
    for (final v in map.values) {
      if (!_isSongReaction(v)) perEmoji[v] = (perEmoji[v] ?? 0) + 1;
    }
    final entries = map.entries
        .where((e) => !_isSongReaction(e.value))
        .toList()
      ..sort((a, b) {
        final c = perEmoji[b.value]!.compareTo(perEmoji[a.value]!);
        if (c != 0) return c;
        if (a.value != b.value) return a.value.compareTo(b.value);
        return a.key == _myId ? -1 : (b.key == _myId ? 1 : 0);
      });
    showAdaptiveSheet<void>(
      context: context,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            margin: const EdgeInsets.only(top: 8, bottom: 6),
            width: 40,
            height: 4,
            decoration: BoxDecoration(
                color: scheme.outlineVariant,
                borderRadius: BorderRadius.circular(2)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                  [
                    entries.length == 1
                        ? '1 reaction'
                        : '${entries.length} reactions',
                    for (final e in perEmoji.entries) '${e.key} ${e.value}',
                  ].join('   '),
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: scheme.onSurface)),
            ),
          ),
          for (final e in entries)
            ListTile(
              leading: Text(e.value, style: const TextStyle(fontSize: 24)),
              title: Text(_reactorName(e.key)),
              subtitle: e.key == _myId ? const Text('Tap to remove') : null,
              onTap: e.key == _myId
                  ? () {
                      Navigator.pop(ctx);
                      _addReaction(msg, e.value);
                    }
                  : null,
            ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  Widget _buildReplyPreview(Map<String, dynamic> msg) {
    final scheme = Theme.of(context).colorScheme;
    final isFromMe = msg['sender_id'].toString() == _myId;
    final msgType = (msg['message_type'] as String?) ?? 'text';
    final mediaRel = msg['media_url'] as String?;
    final isMedia =
        msgType != 'text' && mediaRel != null && mediaRel.isNotEmpty;
    final caption = _stripQuote(msg['content'] as String? ?? '');

    IconData? typeIcon;
    String label = caption;
    if (isMedia) {
      switch (msgType) {
        case 'image':
          typeIcon = Icons.photo_rounded;
          label = caption.isNotEmpty ? caption : 'Photo';
          break;
        case 'video':
          typeIcon = Icons.videocam_rounded;
          label = caption.isNotEmpty ? caption : 'Video';
          break;
        case 'audio':
          typeIcon = Icons.mic_rounded;
          label = caption.isNotEmpty ? caption : 'Voice message';
          break;
        case 'song':
          // The same tidy "Title — Artist" the bubble shows.
          typeIcon = Icons.music_note_rounded;
          label = _songLabel(msg);
          break;
        default:
          typeIcon = Icons.insert_drive_file_rounded;
          label = caption.isNotEmpty
              ? caption
              : (msg['media_name'] as String? ?? 'File');
      }
    } else if (msgType == 'location') {
      typeIcon = Icons.location_on_rounded;
      label = 'Location';
    } else if (msgType == 'contact') {
      typeIcon = Icons.person_rounded;
      label = 'Contact';
    } else if (msgType == 'poll') {
      typeIcon = Icons.poll_rounded;
      label = 'Poll: ${(msg['content'] ?? '').toString()}';
    } else if (msgType == 'live') {
      // Not the raw outcome word ("listened") — what the bubble says.
      typeIcon = Icons.headphones_rounded;
      label = _replyQuoteText(msg).replaceFirst('🎧 ', '');
    } else if (msgType == 'call') {
      typeIcon = Icons.call_rounded;
      label = _replyQuoteText(msg).replaceFirst('📞 ', '');
    }

    // The quote sits in its own softly tinted box inside the composer, so
    // "what I'm replying to" never reads as part of what I'm typing.
    final dark = scheme.brightness == Brightness.dark;
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 8, 8, 2),
      padding: const EdgeInsets.fromLTRB(10, 7, 2, 7),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: dark ? 0.13 : 0.07),
        borderRadius: BorderRadius.circular(Radii.md),
        border: Border.all(
            color: scheme.primary.withValues(alpha: dark ? 0.22 : 0.14)),
      ),
      child: Row(
          children: [
            // Accent bar.
            Container(
              width: 3.5,
              height: 36,
              decoration: BoxDecoration(
                color: scheme.primary,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
            const SizedBox(width: 10),
            // Thumbnail for an image reply.
            if (isMedia && msgType == 'image')
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(Radii.sm),
                  child: authNetworkImage(cacheWidth: 150, 
                    url: fullMediaUrl(mediaRel),
                    headers: mediaAuthHeaders(fullMediaUrl(mediaRel)),
                    width: 40,
                    height: 40,
                    fit: BoxFit.cover,
                    placeholder: (_) => Container(
                        width: 40,
                        height: 40,
                        color: scheme.surfaceContainerHigh),
                    error: (_) => Container(
                        width: 40,
                        height: 40,
                        color: scheme.surfaceContainerHigh,
                        child: Icon(Icons.photo_rounded,
                            size: 18, color: scheme.onSurfaceVariant)),
                  ),
                ),
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Icon(Icons.reply_rounded,
                          size: 13, color: accentInk(scheme)),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          isFromMe
                              ? 'Replying to yourself'
                              : 'Replying to ${_isGroup && _replyTo != null ? _groupMemberLabel(_replyTo!) : widget.friendName}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: accentInk(scheme),
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      if (typeIcon != null) ...[
                        Icon(typeIcon,
                            size: 13, color: scheme.onSurface.withAlpha(150)),
                        const SizedBox(width: 4),
                      ],
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: scheme.onSurface.withAlpha(165),
                              fontSize: 12.5),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(Icons.close_rounded, size: 18),
              color: scheme.onSurfaceVariant,
              onPressed: () => setState(() => _replyTo = null),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      );
  }

  // True when we have this friend's phone number but no saved phone-book name
  // for it, so we should offer to add them (one-to-one chats only).
  bool get _needsContactSave {
    if (_isGroup || widget.friendId <= 0) return false;
    if (_friendPhone.trim().isEmpty) return false;
    if (!ContactNames.isSupported) return false;
    // Offer to save unless it's already under a real phone-book name (a contact
    // saved as just the number doesn't count).
    return !ContactNames.instance.hasRealName(_friendPhone);
  }

  // Opens the phone's native "new contact" screen pre-filled with this
  // friend's number (WhatsApp-style). After the user saves, re-read the
  // address book so the name resolves across the app right away.
  Future<void> _addFriendToContacts() async {
    final phone = _friendPhone.trim();
    if (phone.isEmpty) return;
    try {
      final contact = Contact()..phones = [Phone(phone)];
      await FlutterContacts.openExternalInsert(contact);
    } catch (e) {
      if (mounted) {
        showToast(context, "Couldn't open Contacts", type: ToastType.error);
      }
      return;
    }
    // Whether or not they saved, refresh so a new entry is picked up.
    try {
      await ContactNames.instance.refresh();
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Widget _buildInput(bool isDark) {
    final scheme = Theme.of(context).colorScheme;
    // A pending file caption takes over the composer slot (only) with a
    // compact caption panel, so it never covers the chat list or player.
    if (_captionFileName != null) {
      return SafeArea(
        top: false,
        bottom: widget.showAppBar,
        child: _buildFileCaptionBar(scheme),
      );
    }
    // A heart carrying a photo / clip can go without words.
    final hasText = _ctrl.text.trim().isNotEmpty ||
        (_heartMode && _heartAttach != null);

    return SafeArea(
      top: false,
      // When embedded on the phone home layout (no app bar), the player bar +
      // footer below already handle the bottom safe area — adding it here just
      // opens a gap between the composer and that module.
      bottom: widget.showAppBar,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _OfflineBanner(
            isOffline: _isUserOffline,
            isReconnecting: _isReconnecting,
            onReconnect: _reconnect,
          ),
          // @-mention picker: inline, so it rides above the keyboard with the
          // composer instead of floating somewhere the keyboard can cover.
          // Secret heart: mood · seal-until · note starters.
          // Rituals: good night (bonded DM, late) · on this day.
          _buildRitualChips(scheme, isDark),
          if (_heartMode && !_isRecording && _editing == null)
            Align(
              alignment: Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: _buildHeartTray(scheme, isDark),
              ),
            ),
          if (_isGroup && _mentionQuery != null && !_isRecording)
            Align(
              alignment: Alignment.centerLeft,
              child: _buildMentionPicker(scheme, isDark),
            ),
          if (_editing != null)
            _EditBanner(
              text: _stripQuote((_editing!['content'] as String?) ?? ''),
              onCancel: _cancelEditing,
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: _isRecording
                ? ValueListenableBuilder<int>(
                    valueListenable: _recordMsVN,
                    builder: (_, ms, _) => _RecordingBar(
                      durationLabel: _fmtDur(ms),
                      onCancel: _cancelRecording,
                      onSend: _stopAndSendRecording,
                    ),
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      // Rounded input field: emoji · text · attach · camera.
                      Expanded(
                        child: AnimatedContainer(
                          duration: Motion.quick,
                          curve: Curves.easeOut,
                          // Matches the 48px mic/send disc beside it.
                          constraints: const BoxConstraints(minHeight: 48),
                          // Centre the 40px icon/text row in the 48px pill
                          // (it sat at the top, looking nudged upward). A
                          // multi-line message still grows the pill evenly.
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 2, vertical: 4),
                          // Solid, lifted pill: readable on ANY wallpaper (no
                          // see-through), with a soft drop shadow + hairline so
                          // it floats like a card.
                          decoration: BoxDecoration(
                            color: isDark
                                ? Color.alphaBlend(
                                    Colors.white.withValues(alpha: 0.06),
                                    scheme.surface)
                                : scheme.surface,
                            borderRadius: BorderRadius.circular(Radii.xxl),
                            // Focused → a clear brand ring + soft brand glow
                            // (you're typing here); idle → a quiet hairline.
                            // Subtle, like the original focus line: a thin
                            // brand hairline, no thicker than idle.
                            border: Border.all(
                                width: 1.0,
                                color: _composerFocused
                                    ? scheme.primary
                                        .withValues(alpha: isDark ? 0.55 : 0.45)
                                    : (isDark
                                        ? Colors.white.withValues(alpha: 0.10)
                                        : Colors.black.withValues(alpha: 0.06))),
                            boxShadow: [
                              if (_composerFocused)
                                BoxShadow(
                                  color: scheme.primary
                                      .withValues(alpha: isDark ? 0.14 : 0.08),
                                  blurRadius: Depth.sm,
                                ),
                              BoxShadow(
                                color: Colors.black
                                    .withValues(alpha: isDark ? 0.45 : 0.16),
                                blurRadius: Depth.md,
                                offset: const Offset(0, 5),
                              ),
                              BoxShadow(
                                color: Colors.black
                                    .withValues(alpha: isDark ? 0.25 : 0.06),
                                blurRadius: Depth.xs,
                                offset: const Offset(0, 1),
                              ),
                            ],
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (_held.isNotEmpty && !_isGroup)
                                _buildHeldStrip(scheme),
                              if (_replyTo != null)
                                _buildReplyPreview(_replyTo!),
                              if (emojiFloats(context))
                                EmojiColonSuggest(
                                    key: _colonKey,
                                    controller: _ctrl,
                                    focus: _composerFocus),
                              Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              // Side actions collapse while typing so the
                              // field uses the full width; they re-appear when
                              // the text is sent / cleared.
                              // Side actions DISSOLVE (fade + collapse) when
                              // typing, leaving a clean box with just the heart
                              // (left) and send (right).
                              AnimatedSwitcher(
                                duration: Motion.standard,
                                switchInCurve: Curves.easeOut,
                                switchOutCurve: Curves.easeIn,
                                transitionBuilder: (child, anim) =>
                                    SizeTransition(
                                  axis: Axis.horizontal,
                                  alignment: Alignment.centerLeft,
                                  sizeFactor: anim,
                                  child:
                                      FadeTransition(opacity: anim, child: child),
                                ),
                                // While the panel is open the ⌨ stays, even
                                // with text (picking emoji IS typing) — so the
                                // way back to the keyboard is always one tap.
                                // (Desktop: always there, like WhatsApp —
                                // the card floats, nothing to make room for.)
                                child: hasText &&
                                        !_showEmoji &&
                                        !_emojiFloats(context)
                                    ? const SizedBox.shrink(
                                        key: ValueKey('emoji-off'))
                                    : TapRegion(
                                        key: const ValueKey('emoji-on'),
                                        groupId: _emojiCardGroup,
                                        child: Builder(
                                          builder: (btnCtx) => IconButton(
                                        key: _emojiBtnKey,
                                        tooltip: _showEmoji
                                            ? 'Keyboard'
                                            : _emojiFloats(context)
                                                ? 'Emoji (Ctrl+E)'
                                                : 'Emoji',
                                        icon: Icon(
                                          _showEmoji
                                              ? Icons.keyboard_rounded
                                              : _emojiCard != null
                                                  ? Icons.emoji_emotions_rounded
                                                  : Icons
                                                      .emoji_emotions_outlined,
                                          color: _emojiCard != null
                                              ? scheme.primary
                                              : scheme.onSurfaceVariant,
                                        ),
                                        onPressed: () =>
                                            _toggleEmojiKeyboard(btnCtx),
                                        visualDensity: VisualDensity.compact,
                                      ),
                                        ),
                                      ),
                              ),
                              // Secret-heart toggle — stays visible while
                              // typing so you can mark a note as a secret ❤.
                              // Bonded: HOLD it and they feel a lub-dub
                              // (both holding → one heart, both screens).
                              GestureDetector(
                                onLongPressStart:
                                    _bondedHere ? (_) => _holdStart() : null,
                                onLongPressEnd:
                                    _bondedHere ? (_) => _holdEnd() : null,
                                onLongPressCancel:
                                    _bondedHere ? _holdEnd : null,
                                child: IconButton(
                                // (No long-press tooltip on phones when the
                                // hold means "let them feel you".)
                                tooltip: (_bondedHere && !emojiFloats(context))
                                    ? null
                                    : _heartMode
                                        ? 'Secret heart: on'
                                        : _bondedHere
                                            ? 'Secret heart · hold: let them feel you'
                                            : 'Send as a secret heart',
                                icon: Icon(
                                  _heartMode
                                      ? Icons.favorite_rounded
                                      : Icons.favorite_border_rounded,
                                  color: _heartMode
                                      ? scheme.primary
                                      : scheme.onSurfaceVariant,
                                ),
                                onPressed: () => setState(() {
                                  _heartMode = !_heartMode;
                                  if (!_heartMode) {
                                    _heartMood = 'love';
                                    _heartUnlockAt = null;
                                  }
                                }),
                                visualDensity: VisualDensity.compact,
                              ),
                              ),
                              // Text field. Desktop: Enter=send, Shift+Enter=newline.
                              Expanded(
                                child: Focus(
                                  // Ring the pill while you're typing.
                                  onFocusChange: (f) {
                                    if (f != _composerFocused) {
                                      setState(() => _composerFocused = f);
                                    }
                                  },
                                  onKeyEvent: (node, event) {
                                    // ":hea" strip open: Tab / Enter / ↑ ↓ /
                                    // Esc belong to it first.
                                    if (_colonKey.currentState
                                            ?.handleKey(event) ==
                                        KeyEventResult.handled) {
                                      return KeyEventResult.handled;
                                    }
                                    if (event is KeyDownEvent &&
                                        event.logicalKey ==
                                            LogicalKeyboardKey.enter &&
                                        !HardwareKeyboard
                                            .instance.isShiftPressed &&
                                        !HardwareKeyboard
                                            .instance.isControlPressed) {
                                      if (_ctrl.text.trim().isNotEmpty) {
                                        if (_editing != null) {
                                          _saveEdit();
                                        } else {
                                          _sendMessage();
                                        }
                                      }
                                      return KeyEventResult.handled;
                                    }
                                    return KeyEventResult.ignored;
                                  },
                                  child: TextField(
                                    controller: _ctrl,
                                    focusNode: _composerFocus,
                                    minLines: 1,
                                    maxLines: 5,
                                    textInputAction: TextInputAction.newline,
                                    keyboardType: TextInputType.multiline,
                                    decoration: InputDecoration(
                                      // Desktop keyboards benefit from the
                                      // Shift+Enter hint; on mobile it just
                                      // clutters the compact field, so there
                                      // we show a plain "Message" placeholder.
                                      hintText: _heartMode
                                          ? (_heartAttach != null
                                              ? 'Add a caption…'
                                              : 'Secret message…')
                                          : 'Message',
                                      hintMaxLines: 1,
                                      hintStyle: TextStyle(
                                          color: scheme.onSurfaceVariant
                                              .withValues(alpha: 0.7)),
                                      isDense: true,
                                      // No inner box: the pill IS the field
                                      // (overrides any app-wide filled /
                                      // outlined input theme).
                                      filled: false,
                                      border: InputBorder.none,
                                      enabledBorder: InputBorder.none,
                                      focusedBorder: InputBorder.none,
                                      disabledBorder: InputBorder.none,
                                      contentPadding: const EdgeInsets.symmetric(
                                          vertical: 10, horizontal: 4),
                                    ),
                                  ),
                                ),
                              ),
                              AnimatedSwitcher(
                                duration: Motion.standard,
                                switchInCurve: Curves.easeOut,
                                switchOutCurve: Curves.easeIn,
                                transitionBuilder: (child, anim) =>
                                    SizeTransition(
                                  axis: Axis.horizontal,
                                  alignment: Alignment.centerRight,
                                  sizeFactor: anim,
                                  child:
                                      FadeTransition(opacity: anim, child: child),
                                ),
                                child: hasText
                                    ? const SizedBox(
                                        width: 4, key: ValueKey('trail-off'))
                                    : Padding(
                                        key: const ValueKey('trail-on'),
                                        padding:
                                            const EdgeInsets.only(right: 2),
                                        child: IconButton(
                                          key: _attachBtnKey,
                                          // One quiet "+" opens Share, which
                                          // already holds Camera, Listen
                                          // together, Gallery, Video and more —
                                          // so the resting field keeps its full
                                          // width instead of being boxed in by
                                          // a row of icons.
                                          tooltip: 'Share',
                                          icon: Icon(Icons.add_rounded,
                                              color: scheme.onSurfaceVariant),
                                          onPressed: _openAttachSheet,
                                          visualDensity: VisualDensity.compact,
                                        ),
                                      ),
                              ),
                            ],
                          ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      // Mic (idle) ↔ Send (typing). Sends never block here —
                      // per-bubble spinners show upload progress instead.
                      // Sized to match the input pill so the two read as one
                      // unit. The idle mic wears only a faint brand tint (soft
                      // pink fill + red icon) so it complements — rather than
                      // competes with — the solid-red player FAB in the footer.
                      // Send is an action, so it keeps the solid red for
                      // emphasis while the user is typing.
                      Tooltip(
                              message: hasText
                                  ? (_editing != null ? 'Save edit' : 'Send')
                                  : 'Record voice note',
                              child: GestureDetector(
                                onTap: hasText
                                    ? (_editing != null
                                        ? _saveEdit
                                        : _sendMessage)
                                    : _startRecording,
                                // Hold Send (DM) → "Deliver at their morning".
                                // Hold Mic (DM, idle) → a 5-second voice hello.
                                onLongPress: (hasText && _canHoldForMorning)
                                    ? _showSendOptions
                                    : (!hasText &&
                                            !_isGroup &&
                                            !_heartMode &&
                                            _editing == null)
                                        ? _startVoiceHello
                                        : null,
                                // Same height + lift as the pill, so the two
                                // read as one floating row. Idle mic: a SOLID
                                // light disc (never see-through) with a soft
                                // brand ring; typing → solid brand send.
                                child: AnimatedContainer(
                                  duration: Motion.quick,
                                  width: 48,
                                  height: 48,
                                  decoration: BoxDecoration(
                                    color: hasText
                                        ? scheme.primary
                                        : Color.alphaBlend(
                                            scheme.primary.withValues(
                                                alpha: isDark ? 0.18 : 0.10),
                                            isDark
                                                ? Color.alphaBlend(
                                                    Colors.white.withValues(
                                                        alpha: 0.06),
                                                    scheme.surface)
                                                : scheme.surface),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: hasText
                                          ? Colors.transparent
                                          : scheme.primary.withValues(
                                              alpha: isDark ? 0.40 : 0.28),
                                      width: 1,
                                    ),
                                    boxShadow: [
                                      BoxShadow(
                                        color: (hasText
                                                ? scheme.primary
                                                : Colors.black)
                                            .withValues(
                                                alpha: hasText
                                                    ? 0.40
                                                    : (isDark ? 0.45 : 0.16)),
                                        blurRadius: Depth.md,
                                        offset: const Offset(0, 5),
                                      ),
                                    ],
                                  ),
                                  child: Icon(
                                    hasText
                                        ? Icons.send_rounded
                                        : Icons.mic_rounded,
                                    color: hasText
                                        ? Colors.white
                                        : (isDark
                                            ? const Color(0xFFFF8A93)
                                            : scheme.primary),
                                    size: 20,
                                  ),
                                ),
                              ),
                            ),
                    ],
                  ),
          ),
          // Emoji picker — themed to the brand (no stock blue), rounded top,
          // sitting flush on the input like a sheet.
          // Built the first time it opens, then kept for a quick reopen —
          // not built (hidden) with every chat that's opened.
          Offstage(
            offstage: !_showEmoji,
            // Keyboard ⇄ panel hand over IN PLACE: while the keyboard drops
            // (😊) or rises (⌨ / a tap on the box), the panel shows only the
            // part the keyboard doesn't cover — so the composer stays still
            // instead of jumping up by a panel and back down.
            child: !(_emojiBuilt |= _showEmoji)
                ? const SizedBox.shrink()
                : Builder(builder: (context) {
              final full = _panelFull;
              // The REAL keyboard height, this frame. (The page's own
              // MediaQuery reports 0 here — the Scaffold has already lifted
              // the page by it — so reading that showed the full panel on
              // top of a dropping keyboard and the composer jumped.)
              final inset = _keyboardNow(context);
              // Any keyboard but the panel's own search: show only the part
              // it doesn't cover (rising for the box, or dropping after 😊).
              final shown = _emojiPanelFocus.hasFocus
                  ? full
                  : (full - inset).clamp(0.0, full);
              return AnimatedContainer(
                duration: inset > 0
                    ? Duration.zero // follows the keyboard frame by frame
                    : const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                height: shown,
                child: ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.topCenter,
                    minHeight: full,
                    maxHeight: full,
                    child: _emojiPanel(context, full),
                  ),
                ),
              );
            }),
          ),
        ],
      ),
    );
  }

  /// The emoji / GIF panel itself (full height; the caller shows part of it
  /// while the keyboard hands over).
  Widget _emojiPanel(BuildContext context, double full) {
    final scheme = Theme.of(context).colorScheme;
    // A focus scope around the panel: when ITS search field (emoji or GIF)
    // takes the keyboard, didChangeMetrics keeps the panel open.
    return Focus(
              focusNode: _emojiPanelFocus,
              canRequestFocus: false,
              child: Container(
              height: full,
              decoration: BoxDecoration(
                color: scheme.surface,
                border: Border(
                  top: BorderSide(color: scheme.outlineVariant.withAlpha(90)),
                ),
              ),
              child: Column(
                children: [
                  // Emoji / GIFs switcher.
                  _emojiTabBar(scheme),
                  Expanded(
                    child: _emojiTab == 0
                        ? _emojiPickerFor(scheme, _ctrl,
                            height: full - _kEmojiTabBarH)
                        : GifPicker(onSelected: (g) => _sendGif(g.fullUrl)),
                  ),
                ],
              ),
            ));
  }

  static const double _kEmojiTabBarH = 50;

  // Emoji / GIFs: Aluta's one sliding bar (as Circle, Glow, search).
  Widget _emojiTabBar(ColorScheme scheme) {
    const tabs = [
      (Icons.emoji_emotions_rounded, 'Emoji'),
      (Icons.gif_box_rounded, 'GIFs'),
    ];
    return Container(
      height: _kEmojiTabBarH,
      color: scheme.surfaceContainerHighest,
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
      child: SlideTrack(
        count: tabs.length,
        selected: _emojiTab,
        landingTick: true,
        segment: (context, i, selected, labelled, onKey) => SlideTrackSegment(
          icon: tabs[i].$1,
          label: tabs[i].$2,
          selected: selected,
          labelled: labelled,
          onKey: onKey,
          onTap: () {
            if (_emojiTab == i) return;
            // Leaving the GIF tab → drop the search keyboard so it doesn't
            // hang over the emoji grid.
            if (i == 0 && _emojiCard == null) FocusScope.of(context).unfocus();
            setState(() => _emojiTab = i);
            _emojiCard?.markNeedsBuild();
          },
        ),
      ),
    );
  }

  // ── Main build ────────────────────────────────────────────────────────────

  /// One row per message id. Each bubble carries a GlobalKey by its id (so
  /// a quote / pin can jump to it); the same id twice in the list — a copy
  /// from the cache meeting the server's, a resend arriving — made Flutter
  /// throw "Duplicate GlobalKey" and the chat stop drawing. The later copy
  /// (the fresher one) stays, in the earlier one's place.
  // Where each message sits in the list now (rebuilt every build, after
  // [_dedupeMessages]) — so the list moves a bubble WITH its message when
  // new ones come in, instead of handing its row to the next message.
  Map<String, int> _rowOfId = const {};

  void _dedupeMessages() {
    final seen = <String, int>{};
    List<int>? drop;
    for (var i = 0; i < _messages.length; i++) {
      final id = '${_messages[i]['id']}';
      final at = seen[id];
      if (at != null) {
        _messages[at] = _messages[i];
        (drop ??= []).add(i);
      } else {
        seen[id] = i;
      }
    }
    if (drop != null) {
      for (final i in drop.reversed) {
        _messages.removeAt(i);
      }
    }
    _rowOfId = {
      for (var i = 0; i < _messages.length; i++) '${_messages[i]['id']}': i,
    };
  }

  @override
  Widget build(BuildContext context) {
    _dedupeMessages();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;
    // Returning from a pushed screen makes this the current route again — keep
    // the active-chat marker in sync so suppression stays correct.
    if (ModalRoute.of(context)?.isCurrent ?? true) {
      if (_isGroup) {
        ActiveChat.instance.enterGroup(_cid.toString());
      } else {
        ActiveChat.instance.enterDm(widget.friendId.toString());
      }
    }
    // On phones the conversation goes edge-to-edge and flush at the bottom (only
    // its top corners round, meeting the header); on wider screens it stays an
    // inset, fully-rounded card within the split panel.
    final isPhone = MediaQuery.of(context).size.width < 640;

    final body = Column(
      children: [
        // Pinned-message banner (empty widget when nothing is pinned).
        _buildPinnedBanner(),
        // "Add to contacts" prompt when this friend's number isn't in the
        // phone book yet (empty widget otherwise).
        _buildSaveContactBanner(),
        // Message list
        Expanded(
          // Rounded, bordered conversation card — consistent with the app's
          // other cards/boxes instead of a sharp-cornered full-bleed panel.
          child: Container(
            margin: isPhone
                ? EdgeInsets.zero
                : const EdgeInsets.fromLTRB(6, 6, 6, 6),
            decoration: BoxDecoration(
              borderRadius: isPhone
                  ? const BorderRadius.vertical(top: Radius.circular(Radii.xl))
                  : BorderRadius.circular(Radii.xl),
              border: isPhone
                  ? Border(
                      top: BorderSide(
                          color: scheme.outlineVariant.withAlpha(70)))
                  : Border.all(color: scheme.outlineVariant.withAlpha(70)),
            ),
            clipBehavior: Clip.antiAlias,
            // The wallpaper fills the WHOLE card — under the composer too —
            // so the typing area floats on it. Messages stay above the
            // composer and dissolve into the wallpaper just before it.
            // PixelSnap: when the chat runs full-screen (its own route) the
            // thread still starts on a whole pixel.
            child: PixelSnap(child: Stack(
              children: [
                // ── Chat wallpaper background ─────────────────────────────
                // On its own layer: the wallpaper is drawn once and reused,
                // instead of being redrawn (a hundred doodles, or a large
                // photo) every time something small animates in the chat.
                Positioned.fill(
                  child: RepaintBoundary(child: ValueListenableBuilder<int>(
                    valueListenable: chatBgRevision,
                    builder: (ctx, _, _) {
                      final bg = chatBackgroundSmart(_convKey,
                          isGroup: _isGroup, bonded: _bondedHere);
                      if (bg.isPhoto) {
                        return _chatPhotoWallpaper(bg, isDark);
                      }
                      if (bg.isMotif) {
                        return _chatMotifWallpaper(scheme, isDark);
                      }
                      if (bg.isWatermark) {
                        return ValueListenableBuilder<double>(
                          valueListenable: motifStrength,
                          builder: (_, v, _) => AlutaWatermarkWallpaper(
                              tint: scheme.primary,
                              isDark: isDark,
                              strength: v,
                              // The big centre mark drifts a touch with the
                              // chat — a hint of depth behind the bubbles.
                              scroll: _scrollCtrl,
                              // Centre on the message area above the
                              // floating composer (~64px incl. margins).
                              bottomInset: 64),
                        );
                      }
                      return ValueListenableBuilder<double>(
                        valueListenable: motifStrength,
                        builder: (_, v, _) => AlutaDoodleWallpaper(
                            isDark: isDark, tint: scheme.primary, strength: v),
                      );
                    },
                  )),
                ),
                // The room follows the day: a faint warm / golden / night
                // wash over whichever wallpaper is set.
                Positioned.fill(
                  child: IgnorePointer(
                    child: AnimatedContainer(
                      duration: const Duration(seconds: 2),
                      color: AlutaMood.wallpaperWash(isDark: isDark),
                    ),
                  ),
                ),
                Column(
                  children: [
                    Expanded(
            child: SkeletonGate(
 loading: _isLoading,
 skeleton: const SkeletonChat(),
 child: Stack(
                  children: [
                    // Bubbles fade out over the last ~10px above the
                    // composer instead of being cut off by a hard edge —
                    // on computers. On phones (see _BottomFade) the edge
                    // stays plain: the fade re-composited the WHOLE chat
                    // list into a separate layer on every frame of a scroll.
                    _BottomFade(
                      child: GestureDetector(
                      // Tapping the conversation drops the text-field focus so
                      // the cursor leaves and the keyboard slides away smoothly,
                      // and closes the emoji sheet.
                      onTap: _leaveTyping,
                      child: ValueListenableBuilder<int>(
                        valueListenable: bubbleThemeRevision,
                        builder: (_, _, _) => Listener(
                          onPointerDown: _onChatPointerDown,
                          onPointerUp: _onChatPointerUp,
                          child: ListView.builder(
                        controller: _scrollCtrl,
                        reverse: true,
                        // Lazy (only what's near the screen is built; each
                        // row on its own repaint layer — the builder's
                        // default), with about a screen of rows ready
                        // above and below so a fling doesn't build them
                        // mid-scroll.
                        // Bottom inset = the fade band (+ a breath), so at
                        // rest the newest bubble — footer and all — sits
                        // fully ABOVE the fade; only scrolled-away bubbles
                        // dissolve into it.
                        padding: const EdgeInsets.fromLTRB(4, 8, 4, 14),
                        itemCount: _messages.length + 1,
                        // Each row is keyed by its message: when a message
                        // arrives (or the list catches up at the bottom) the
                        // rows shift, and Flutter finds each bubble's own row
                        // instead of giving it to its neighbour — which put
                        // one message's key in two rows at once ("Duplicate
                        // GlobalKey") and stopped the chat drawing.
                        findChildIndexCallback: (key) {
                          if (key is! ValueKey<String>) return null;
                          final v = key.value;
                          if (!v.startsWith('row:')) return null;
                          final at = _rowOfId[v.substring(4)];
                          return at == null ? null : at + 1;
                        },
                        itemBuilder: (ctx, i) {
                          // Reversed list: index 0 is the bottom. A persistent
                          // slot for the typing/recording indicator, which
                          // grows in and shrinks out smoothly, sitting right
                          // after the last message.
                          if (i == 0) {
                            return AnimatedSize(
                              duration: Motion.standard,
                              curve: Curves.easeOutCubic,
                              alignment: Alignment.bottomLeft,
                              child: _showTyping
                                  ? _buildTypingIndicator()
                                  : const SizedBox.shrink(),
                            );
                          }
                          final msgIdx = i - 1;
                          final msg = _messages[msgIdx];
                          final isMe =
                              msg['sender_id'].toString() == _myId;
                          // An album's grid stands for its older photos too:
                          // judge the run from its oldest one, so the grid
                          // keeps the avatar and tail its first photo had.
                          var runIdx = msgIdx;
                          while (_sameAlbum(msgIdx, runIdx + 1)) {
                            runIdx++;
                          }
                          // showAvatar = last message in a group (bottom-most)
                          final showAvatar = !isMe && !_grouped(runIdx);
                          // The bottom-most bubble of each group (either side)
                          // gets the little tail/beak pointing to its sender.
                          final showTail = !_grouped(runIdx);
                          // isFirst = first message in group (top-most, newest)
                          final isFirst = msgIdx == 0 ||
                              !_grouped(msgIdx - 1);

                          // Date separator: show when next older message is different day
                          final nextIdx = msgIdx + 1;
                          bool showDate = false;
                          String dateLabel = '';
                          if (nextIdx < _messages.length) {
                            final curr = msg['timestamp'] ?? '';
                            final next =
                                _messages[nextIdx]['timestamp'] ?? '';
                            if (curr.isNotEmpty &&
                                next.isNotEmpty &&
                                !_sameDay(curr, next)) {
                              showDate = true;
                              dateLabel = _dateSeparator(curr);
                            }
                          } else if (msgIdx == _messages.length - 1) {
                            // Oldest message
                            showDate = true;
                            dateLabel =
                                _dateSeparator(msg['timestamp'] ?? '');
                          }

                          // In a reversed list, older messages sit ABOVE newer
                          // ones and each item lays its Column out top→bottom.
                          // The separator marks the boundary between this
                          // (newer) message and the older one below it in the
                          // data, so it must render ABOVE this bubble — i.e.
                          // FIRST in the Column — otherwise "Today" appears
                          // beneath the first message of the day and that
                          // message looks grouped under "Yesterday".
                          // 🔒 Where end-to-end encryption starts (or
                          // starts again) in this chat.
                          // Once per chat, and again only after a real
                          // break (plain text between sealed ones).
                          final sealNote = _sealNoteFor(msg);
                          return KeyedSubtree(
                            key: ValueKey<String>('row:${msg['id']}'),
                            child: Column(
                            children: [
                              if (showDate)
                                _buildDateSeparator(dateLabel,
                                    song: _songOnDay(
                                        (msg['timestamp'] ?? '').toString())),
                              if (sealNote != null)
                                _buildSealNote(again: sealNote),
                              if (_unreadAnchorId != null &&
                                  msg['id'].toString() == _unreadAnchorId &&
                                  _resentOf(msg) == null)
                                _buildUnreadDivider(scheme, isDark),
                              Builder(builder: (_) {
                                // An album photo shown in its album's grid
                                // (on the newest one's bubble).
                                if (_albumHidden(msgIdx) ||
                                    _resentOf(msg) != null) {
                                  // (a resend shows in its original's place)
                                  return const SizedBox.shrink();
                                }
                                final bubble = _animateInWrap(
                                    msg,
                                    _buildBubble(msg, isMe, isDark, showAvatar,
                                        isFirst, showTail));
                                final run = _callRun(msgIdx);
                                if (run == null) return bubble;
                                final open = _openCallRuns.contains(
                                    _messages[run.$1]['id'].toString());
                                // The run's older calls unfold above the
                                // summary, which sits where the newest one is.
                                final shown = AnimatedSize(
                                  duration: Motion.standard,
                                  curve: Curves.easeOutCubic,
                                  alignment: Alignment.bottomCenter,
                                  child: open
                                      ? bubble
                                      : const SizedBox(width: double.infinity),
                                );
                                if (msgIdx != run.$1) return shown;
                                return Column(children: [
                                  shown,
                                  _callRunSummary(
                                      run.$1, run.$2, open, isDark),
                                ]);
                              }),
                              if (isMe &&
                                  !_isGroup &&
                                  _seenHere(msgIdx) &&
                                  (msg['is_deleted'] == true ||
                                      _reactionsOf(msg).isEmpty))
                                _buildSeenAvatar(scheme),
                              // Sent with our song · sent while you slept.
                              // (Once per album: on its grid.)
                              if (!_albumHidden(msgIdx)) ?_bondNotes(msg, isMe),
                              // 🔒 The safety code changed after this one.
                              for (final c in _codeChangesAfter(msgIdx))
                                _buildCodeChangeNote(c),
                            ],
                          ),
                          );
                        },
                      ),
                      ),
                      ),
                    ),
                    ),
                    // Empty chat: a warm, branded first-message nudge.
                    if (_messages.isEmpty)
                      Positioned.fill(
                        child: Center(
                          child: _emptyChatHello(scheme, isDark),
                        ),
                      ),
                    // "↩ Back to reply" / "👀 … is showing you a message"
                    if (_pill != null)
                      Positioned(
                        bottom: _hasNewMsg && !_farFromBottom ? 52 : 8,
                        left: 16,
                        right: 16,
                        child: Center(
                          child: Material(
                            color: scheme.surface,
                            elevation: Depth.low,
                            shadowColor: scheme.primary.withAlpha(90),
                            shape: StadiumBorder(
                                side: BorderSide(
                                    color: scheme.primary.withAlpha(110))),
                            child: InkWell(
                              customBorder: const StadiumBorder(),
                              onTap: _pill!.onTap,
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                    12, 7, 6, 7),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(_pill!.icon,
                                        size: 16, color: accentInk(scheme)),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: Text(_pill!.label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w700,
                                              color: scheme.onSurface)),
                                    ),
                                    const SizedBox(width: 2),
                                    InkWell(
                                      customBorder: const CircleBorder(),
                                      onTap: _hidePill,
                                      child: Padding(
                                        padding: const EdgeInsets.all(3),
                                        child: Icon(Icons.close_rounded,
                                            size: 15,
                                            color: scheme.onSurfaceVariant),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    // New messages chip — only near the bottom; further up
                    // the pill already shows who's waiting.
                    if (_hasNewMsg && !_farFromBottom)
                      Positioned(
                        bottom: 8,
                        left: 0,
                        right: 0,
                        child: Center(
                          child: GestureDetector(
                            onTap: _scrollToBottom,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 7),
                              decoration: BoxDecoration(
                                color: scheme.primary,
                                borderRadius: BorderRadius.circular(Radii.xl),
                                boxShadow: [
                                  BoxShadow(
                                    color: scheme.primary.withAlpha(80),
                                    blurRadius: Depth.sm,
                                  ),
                                ],
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.arrow_downward_rounded,
                                      size: 14, color: readableOn(scheme.primary)),
                                  SizedBox(width: 4),
                                  Text('New messages',
                                      style: TextStyle(
                                          color: readableOn(scheme.primary),
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600)),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    // "@" stepper: unread mentions of me, stacked above ⇊.
                    // (Far up, the "back to latest" pill below carries the
                    // "@" itself — one quiet control, not two.)
                    // Always there (hidden when far up), so it fades and
                    // grows in and out as the pill hands over — it used
                    // to pop in at full size the moment you came back.
                    if (_isGroup)
                      Positioned(
                        right: 10,
                        bottom: 10,
                        child: _buildMentionChip(scheme),
                      ),
                    // "Back to latest" pill, bottom-right, whenever you're a
                    // good way up the thread (a glowing dot = new messages).
                    Positioned(
                      right: 12,
                      bottom: 12,
                      child: IgnorePointer(
                        ignoring: !_farFromBottom,
                        child: AnimatedScale(
                          scale: _farFromBottom ? 1 : 0.6,
                          duration: Motion.quick,
                          curve: Curves.easeOutBack,
                          child: AnimatedOpacity(
                            opacity: _farFromBottom ? 1 : 0,
                            duration: Motion.quick,
                            // The Aluta glass pill (same as the message
                            // hover pill): small and quiet, so it never
                            // competes with the round mic button below it.
                            child: _latestPill(scheme),
                          ),
                        ),
                      ),
                    ),
                    // In-chat search pill, floating over the top of the
                    // thread (slides + fades in).
                    Positioned(
                      top: 8,
                      left: 10,
                      right: 10,
                      child: IgnorePointer(
                        ignoring: !_searchOpen,
                        child: AnimatedSlide(
                          offset: _searchOpen
                              ? Offset.zero
                              : const Offset(0, -0.6),
                          duration: Motion.standard,
                          curve: Curves.easeOutCubic,
                          child: AnimatedOpacity(
                            opacity: _searchOpen ? 1 : 0,
                            duration: Motion.quick,
                            child: _searchOpen
                                ? _buildSearchBar(scheme, isDark)
                                : const SizedBox(height: 48),
                          ),
                        ),
                      ),
                    ),
                    if (_mediaBrowser != null)
                      Positioned.fill(
                        child: RepaintBoundary(
                          child: AnimatedBuilder(
                            animation: _browserIn,
                            builder: (_, child) {
                              final v = _browserIn.value;
                              return IgnorePointer(
                                ignoring: _browserClosing,
                                child: FractionalTranslation(
                                  translation: Offset(-0.22 * (1 - v), 0),
                                  child: Opacity(
                                      opacity: v.clamp(0.0, 1.0),
                                      child: child),
                                ),
                              );
                            },
                            child: _mediaBrowser,
                          ),
                        ),
                      ),
                    // Holding the heart (me / them / both): it beats here.
                    if (_iHolding || _partnerHolding)
                      Positioned.fill(
                        child: _HoldHearts(
                          mine: _iHolding,
                          theirs: _partnerHolding,
                          name: _livePeerLabel
                              .trim()
                              .split(RegExp(r'\s+'))
                              .first,
                        ),
                      ),
                    if (_viewerImages != null) _buildInlineViewer(),
                  ],
                )),
                    ),
                    // Input — floating straight on the wallpaper (no tint
                    // band): the watermark / photo shows right through behind
                    // it. Bubbles only soften as they scroll into the edge
                    // (the list's own fade), so nothing sits there at rest.
                    // I blocked them → no composer, just "Unblock".
                    ListenableBuilder(
                      listenable: BlockList.instance,
                      builder: (context, _) => (!_isGroup &&
                              BlockList.instance.isBlocked(widget.friendId))
                          ? _buildBlockedBar(scheme, isDark)
                          : _postingLocked
                              ? _buildAdminsOnlyBar(scheme, isDark)
                              : _buildInput(isDark),
                    ),
                  ],
                ),
              ],
            )),
          ),
        ),
      ],
    );

    if (!widget.showAppBar) {
      return _wrapViewerBack(_songDropTarget(_pasteWrapper(body)));
    }

    final String headerTitle = _isGroup ? widget.groupTitle : widget.friendName;
    final String headerAvatar = _isGroup ? widget.groupAvatar : _friendAvatar;
    return _withPhotoEditor(Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            CircleAvatar(
              radius: 16,
              backgroundColor:
                  Theme.of(context).colorScheme.primaryContainer,
              backgroundImage: headerAvatar.isNotEmpty
                  ? authNetworkImageProvider(fullMediaUrl(headerAvatar), mediaAuthHeaders(fullMediaUrl(headerAvatar)), cacheSize: 120)
                  : null,
              child: headerAvatar.isNotEmpty
                  ? null
                  : (_isGroup
                      ? const Icon(Icons.groups_rounded, size: 18)
                      : Text(
                          headerTitle.isNotEmpty
                              ? headerTitle[0].toUpperCase()
                              : '?',
                          style: const TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 13),
                        )),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(headerTitle,
                    style: const TextStyle(
                        fontSize: 15, fontWeight: FontWeight.bold)),
                Text(
                  _isGroup
                      ? [
                          ?PersonalDays.groupLine(_cid),
                          '${widget.memberCount} members',
                        ].join(' · ')
                      : [
                          // Same lines as Home's chat header: both of us
                          // here now, and the day we planned to meet.
                          if (_bondedHere && _togetherNow) '💞 Here together',
                          ?BondLive.countdownLine(_plannedDate?.day),
                          // "📞 Free to talk · online"
                          if (QuickStatus.instance
                              .lineFor(widget.friendId)
                              .isNotEmpty)
                            QuickStatus.instance.lineFor(widget.friendId),
                          // Unknown or kept private → nothing, never
                          // "offline" (that would give it away).
                          if (_isFriendOnline)
                            'Online'
                          else if (_lastSeen.isNotEmpty)
                            'Last seen ${formatLastSeen(_lastSeen)}',
                        ].join(' · '),
                  style: TextStyle(
                    fontSize: 11,
                    color: (!_isGroup && _isFriendOnline)
                        ? Colors.green
                        : Theme.of(context)
                            .colorScheme
                            .onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: [
          if (!_isGroup)
            IconButton(
              tooltip: 'Call ${widget.friendName}',
              icon: const Icon(Icons.call_rounded),
              onPressed: _showCallChoice,
            ),
          IconButton(
            tooltip: _isGroup ? 'Listen together in the group' : 'Listen together',
            icon: const Icon(Icons.headphones_rounded),
            onPressed: _startListenTogether,
          ),
          IconButton(
            tooltip: 'Search in chat',
            icon: const Icon(Icons.search_rounded),
            onPressed: _openSearch,
          ),
          GeniePopupMenuButton<String>(
            tooltip: 'More',
            icon: const Icon(Icons.more_vert_rounded),
            onSelected: (v) {
              if (v == 'wallpaper') {
                _openChatWallpaperSheet();
              } else if (v == 'media') {
                _openMediaBrowser();
              } else if (v == 'seal') {
                _openSealCheck();
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem<String>(
                value: 'media',
                child: Row(
                  children: [
                    Icon(Icons.perm_media_outlined, size: 20),
                    SizedBox(width: 12),
                    Text('Songs, media & docs'),
                  ],
                ),
              ),
              const PopupMenuItem<String>(
                value: 'wallpaper',
                child: Row(
                  children: [
                    Icon(Icons.wallpaper_rounded, size: 20),
                    SizedBox(width: 12),
                    Text('Wallpaper'),
                  ],
                ),
              ),
              // 🔒 Check this chat's encryption together (1:1).
              if (!_isGroup)
                const PopupMenuItem<String>(
                  value: 'seal',
                  child: Row(
                    children: [
                      Icon(Icons.lock_outline_rounded, size: 20),
                      SizedBox(width: 12),
                      Text('Encryption'),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
      body: _wrapViewerBack(_songDropTarget(_pasteWrapper(body))),
    ));
  }
}

/// Clips a full-screen layer to everything EXCEPT a rounded-rect hole — used by
/// the message spotlight so the blur/dim covers the screen but leaves the
/// pressed bubble crisp.
class _HoleClipper extends CustomClipper<Path> {
  _HoleClipper(this.hole, this.radius);
  final Rect hole;
  final double radius;

  @override
  Path getClip(Size size) {
    return Path.combine(
      PathOperation.difference,
      Path()..addRect(Offset.zero & size),
      Path()
        ..addRRect(RRect.fromRectAndRadius(hole, Radius.circular(radius))),
    );
  }

  @override
  bool shouldReclip(covariant _HoleClipper old) =>
      old.hole != hole || old.radius != radius;
}

/// One entry in the message menu — reused by both the quick-action row and the
/// expanded dropdown so a button behaves identically in either place.
class _MenuAction {
  const _MenuAction(this.id, this.icon, this.label, this.onTap,
      {this.color, this.short});
  final String id;
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? color;
  final String? short; // compact label for the quick row
}

/// The message action menu: a compact quick-action row (Show · Keepsake ·
/// Copy · Pin · More on phones) in the house style, which expands to the full dropdown of
/// every action when "More" (⋮) is tapped. Keeps the pink frosted card look.
class _MsgActionMenu extends StatefulWidget {
  const _MsgActionMenu({
    required this.quick,
    required this.full,
    required this.scheme,
    required this.isDark,
    required this.shadow,
    this.header,
  });
  final List<_MenuAction> quick;
  final List<_MenuAction> full;
  final ColorScheme scheme;
  final bool isDark;
  final List<BoxShadow> shadow;
  final Widget? header; // the reaction strip, shown on top of the same card

  @override
  State<_MsgActionMenu> createState() => _MsgActionMenuState();
}

class _MsgActionMenuState extends State<_MsgActionMenu> {
  bool _expanded = false;

  BoxDecoration _deco(double radius) =>
      _menuDeco(widget.scheme, widget.isDark, widget.shadow, radius);

  Widget _quickItem(
      ColorScheme scheme, IconData icon, String label, VoidCallback onTap,
      Color? color) {
    final c = color ?? scheme.primary;
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(Radii.lg),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: c.withValues(alpha: widget.isDark ? 0.22 : 0.14),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: c, size: 18),
              ),
              const SizedBox(height: 4),
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurfaceVariant)),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = widget.scheme;
    final header = widget.header;
    if (header == null) {
      // Legacy two-piece layout (no reactions inside).
      if (_expanded) {
        return _FullMenuCard(
          actions: widget.full,
          scheme: widget.scheme,
          isDark: widget.isDark,
          shadow: widget.shadow,
        );
      }
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        decoration: _deco(26),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            for (final a in widget.quick)
              _quickItem(scheme, a.icon, a.short ?? a.label, a.onTap, a.color),
            _quickItem(scheme, Icons.more_vert_rounded, 'More',
                () => setState(() => _expanded = true), null),
          ],
        ),
      );
    }

    // One card: reactions on top, a hairline, then the actions. "More" grows
    // the same card into the full list (reactions stay put above it).
    final hair = Divider(
      height: 1,
      thickness: 1,
      color: scheme.outlineVariant.withValues(alpha: widget.isDark ? 0.28 : 0.45),
    );
    return Container(
      decoration: _deco(22),
      clipBehavior: Clip.antiAlias,
      child: AnimatedSize(
        duration: Motion.standard,
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            header,
            hair,
            if (!_expanded)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
                child: Row(
                  children: [
                    for (final a in widget.quick)
                      _compactItem(scheme, a.icon, a.short ?? a.label, a.onTap,
                          a.color),
                    _compactItem(scheme, Icons.more_horiz_rounded, 'More',
                        () => setState(() => _expanded = true), null),
                  ],
                ),
              )
            else
              Flexible(
                child: _FullMenuCard(
                  actions: widget.full,
                  scheme: widget.scheme,
                  isDark: widget.isDark,
                  shadow: const [],
                  bare: true,
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Slim icon-over-label action for the unified card (no big circles).
  Widget _compactItem(ColorScheme scheme, IconData icon, String label,
      VoidCallback onTap, Color? color) {
    final c = color ?? scheme.onSurface;
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(Radii.md),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20, color: color ?? scheme.primary),
              const SizedBox(height: 3),
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: c.withValues(alpha: 0.8))),
            ],
          ),
        ),
      ),
    );
  }
}

/// The quick-reaction strip at the top of the message card: emojis pop in
/// one after another, and the one I already picked sits in a soft tinted pill.
/// Press-and-slide reactions: the long-press that opens the message menu
/// keeps tracking the finger; sliding over the menu's emoji strip lifts the
/// emoji under it (with a tick), and letting go there reacts.
class _ReactSlide {
  static bool _active = false;
  static final ValueNotifier<String?> hovered = ValueNotifier<String?>(null);
  // True while the finger that opened the menu is still down (shows the
  // "slide to an emoji" hint in the strip).
  static final ValueNotifier<bool> sliding = ValueNotifier<bool>(false);
  // The emoji targets currently on screen (registered by [_SlideTarget]).
  static final Map<String, BuildContext> targets = {};
  static void Function(String emoji)? pick;
  static VoidCallback? closeMenu;
  // When a slide last picked an emoji — the emoji's own tap (which fires on
  // the same finger lift) is ignored right after, so it doesn't toggle the
  // reaction back off or pop the route twice.
  static DateTime _lastPick = DateTime(0);
  static bool get justPicked =>
      DateTime.now().difference(_lastPick).inMilliseconds < 450;

  static void begin() {
    _active = true;
    hovered.value = null;
    sliding.value = true;
    _listenRaw();
  }

  // Opening the menu pushes a route, and Navigator.push CANCELS every
  // pointer that's down (flutter/flutter#4770) — the holding finger stops
  // reaching any widget or gesture. So the hold-and-slide reads the raw
  // touch stream from the engine instead (peek, then hand it on untouched).
  static ui.PointerDataPacketCallback? _engine;
  static void _listenRaw() {
    if (_engine != null) return;
    final pd = WidgetsBinding.instance.platformDispatcher;
    final orig = pd.onPointerDataPacket;
    if (orig == null) return;
    _engine = orig;
    pd.onPointerDataPacket = (packet) {
      orig(packet);
      if (_active) _peek(packet);
    };
  }

  static void _peek(ui.PointerDataPacket packet) {
    final pd = WidgetsBinding.instance.platformDispatcher;
    for (final d in packet.data) {
      final dpr = (pd.view(id: d.viewId) ?? pd.implicitView)
              ?.devicePixelRatio ??
          1.0;
      final pos = Offset(d.physicalX / dpr, d.physicalY / dpr);
      switch (d.change) {
        case ui.PointerChange.move:
          move(pos);
        case ui.PointerChange.up:
          move(pos);
          end();
        case ui.PointerChange.cancel: // a real (engine) cancel
          hovered.value = null;
          end();
        default:
          break;
      }
    }
  }

  static void move(Offset global) {
    if (!_active) return;
    String? hit;
    targets.forEach((e, ctx) {
      if (!ctx.mounted) return;
      final box = ctx.findRenderObject();
      if (box is RenderBox && box.attached && box.hasSize) {
        final r = (box.localToGlobal(Offset.zero) & box.size).inflate(8);
        if (r.contains(global)) hit = e;
      }
    });
    if (hit != hovered.value) {
      hovered.value = hit;
      if (hit != null) Haptics.selectionClick();
    }
  }

  static void end() {
    if (!_active) return;
    _active = false;
    sliding.value = false;
    final e = hovered.value;
    hovered.value = null;
    if (e != null) {
      _lastPick = DateTime.now();
      pick?.call(e);
    }
  }
}

/// Registers one emoji of the strip as a press-and-slide target.
class _SlideTarget extends StatefulWidget {
  const _SlideTarget({required this.emoji, required this.child});
  final String emoji;
  final Widget child;
  @override
  State<_SlideTarget> createState() => _SlideTargetState();
}

class _SlideTargetState extends State<_SlideTarget> {
  @override
  void initState() {
    super.initState();
    _ReactSlide.targets[widget.emoji] = context;
  }

  @override
  void dispose() {
    if (_ReactSlide.targets[widget.emoji] == context) {
      _ReactSlide.targets.remove(widget.emoji);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _ReactionStrip extends StatelessWidget {
  const _ReactionStrip({
    required this.reactions,
    required this.onPick,
    required this.isDark,
    this.mine,
  });
  final List<String> reactions;
  final ValueChanged<String> onPick;
  final bool isDark;
  final String? mine;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
      // A finger that lifted after the menu opened can press the strip
      // again and SLIDE across it: the emoji under it lifts, let go = react.
      Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (e) {
          if (e.kind == PointerDeviceKind.mouse) return;
          _ReactSlide.begin();
          _ReactSlide.move(e.position);
        },
        onPointerMove: (e) => _ReactSlide.move(e.position),
        onPointerUp: (_) => _ReactSlide.end(),
        onPointerCancel: (_) => _ReactSlide.end(),
        child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          for (var i = 0; i < reactions.length; i++)
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: Duration(milliseconds: 260 + i * 45),
              curve: Curves.easeOutBack,
              builder: (_, v, child) => Transform.scale(
                scale: (0.4 + 0.6 * ((v - i * 0.08) / (1 - i * 0.08)))
                    .clamp(0.0, 1.2),
                child: child,
              ),
              // Lifts + grows while a press-and-slide finger is over it.
              child: ValueListenableBuilder<String?>(
                valueListenable: _ReactSlide.hovered,
                builder: (_, hov, child) => AnimatedSlide(
                  duration: Motion.instant,
                  offset: Offset(0, hov == reactions[i] ? -0.35 : 0),
                  child: AnimatedScale(
                    duration: Motion.instant,
                    scale: hov == reactions[i] ? 1.45 : 1.0,
                    child: child,
                  ),
                ),
                child: _SlideTarget(
                  emoji: reactions[i],
                  child: Container(
                  decoration: reactions[i] == mine
                      ? BoxDecoration(
                          color: scheme.primary
                              .withValues(alpha: isDark ? 0.24 : 0.14),
                          shape: BoxShape.circle,
                        )
                      : null,
                  child: _ReactionButton(
                    emoji: reactions[i],
                    onTap: () {
                      if (_ReactSlide.justPicked) return;
                      onPick(reactions[i]);
                    },
                  ),
                ),
                ),
              ),
            ),
        ],
      ),
      ),
      // While the finger that opened the menu is still down: say what to
      // do, then name the emoji under it.
      ValueListenableBuilder<bool>(
        valueListenable: _ReactSlide.sliding,
        builder: (_, sliding, _) => AnimatedSize(
          duration: Motion.quick,
          child: !sliding
              ? const SizedBox(width: double.infinity)
              : ValueListenableBuilder<String?>(
                  valueListenable: _ReactSlide.hovered,
                  builder: (_, hov, _) => Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      hov == null
                          ? 'Slide onto an emoji · let go to react'
                          : 'Let go to react $hov',
                      style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: hov == null
                              ? scheme.onSurfaceVariant
                              : scheme.primary),
                    ),
                  ),
                ),
        ),
      ),
      ]),
    );
  }
}

/// Shared frosted-card decoration for the message menu (house style).
BoxDecoration _menuDeco(
    ColorScheme scheme, bool isDark, List<BoxShadow> shadow, double radius) {
  return BoxDecoration(
    gradient: LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        Color.alphaBlend(
            scheme.primary.withValues(alpha: isDark ? 0.08 : 0.05),
            scheme.surface),
        scheme.surface,
      ],
    ),
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(
        color: scheme.outlineVariant.withValues(alpha: isDark ? 0.45 : 0.30),
        width: 1),
    boxShadow: shadow,
  );
}

/// The full scrollable action list (house style) with an always-visible scroll
/// indicator so it's clear there is more below — used by the expanded mobile
/// menu and the desktop dropdown.
class _FullMenuCard extends StatefulWidget {
  const _FullMenuCard({
    required this.actions,
    required this.scheme,
    required this.isDark,
    required this.shadow,
    this.maxHeight,
    this.bare = false,
  });
  final List<_MenuAction> actions;
  final ColorScheme scheme;
  final bool isDark;
  final List<BoxShadow> shadow;
  final double? maxHeight;
  final bool bare; // no own card (it sits inside the unified message card)

  @override
  State<_FullMenuCard> createState() => _FullMenuCardState();
}

class _FullMenuCardState extends State<_FullMenuCard> {
  final ScrollController _sc = ScrollController();

  @override
  void dispose() {
    _sc.dispose();
    super.dispose();
  }

  // Laid out in three bands so the whole menu usually fits without a
  // scroll: the everyday four as a quick strip on top, the rest as compact
  // rows, and the deletes last, apart, in red.
  static const _quickIds = ['reply', 'copy', 'forward', 'pin'];
  static const _dangerIds = {'delme', 'delall'};

  Widget _divider() => Divider(
        height: 9,
        thickness: 1,
        indent: 14,
        endIndent: 14,
        color: widget.scheme.outlineVariant
            .withValues(alpha: widget.isDark ? 0.30 : 0.5),
      );

  Widget _quickTile(_MenuAction a) {
    final s = widget.scheme;
    final tint = s.primary;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(Radii.md),
        onTap: a.onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: tint.withValues(alpha: widget.isDark ? 0.16 : 0.10),
                borderRadius: BorderRadius.circular(Radii.md),
                border: Border.all(
                    color: tint.withValues(alpha: widget.isDark ? 0.28 : 0.20)),
              ),
              child: Icon(a.icon, color: tint, size: 18),
            ),
            const SizedBox(height: 5),
            Text(a.short ?? a.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: s.onSurface)),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final all = widget.actions;
    final quick = [
      for (final id in _quickIds) ...all.where((a) => a.id == id),
    ];
    final danger = all.where((a) => _dangerIds.contains(a.id)).toList();
    // The middle band, without what moved out — and no stray / doubled
    // dividers left behind.
    final mid = <_MenuAction>[];
    for (final a in all) {
      if (_quickIds.contains(a.id) || _dangerIds.contains(a.id)) continue;
      if (a.id == '__div__' && (mid.isEmpty || mid.last.id == '__div__')) {
        continue;
      }
      mid.add(a);
    }
    while (mid.isNotEmpty && mid.last.id == '__div__') {
      mid.removeLast();
    }
    final card = Container(
      decoration: widget.bare
          ? null
          : _menuDeco(widget.scheme, widget.isDark, widget.shadow, 18),
      clipBehavior: widget.bare ? Clip.none : Clip.antiAlias,
      child: Scrollbar(
        controller: _sc,
        thumbVisibility: true,
        radius: const Radius.circular(Radii.sm),
        child: SingleChildScrollView(
          controller: _sc,
          child: Padding(
            padding: const EdgeInsets.only(right: 4, top: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (quick.length >= 2) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Row(children: [for (final a in quick) _quickTile(a)]),
                  ),
                  if (mid.isNotEmpty || danger.isNotEmpty) _divider(),
                ] else
                  for (final a in quick)
                    _ActionTile(
                        icon: a.icon,
                        label: a.label,
                        color: a.color,
                        onTap: a.onTap,
                        dense: true),
                for (final a in mid)
                  if (a.id == '__div__')
                    _divider()
                  else
                    _ActionTile(
                        icon: a.icon,
                        label: a.label,
                        color: a.color,
                        onTap: a.onTap,
                        dense: true),
                if (danger.isNotEmpty) ...[
                  if (mid.isNotEmpty) _divider(),
                  for (final a in danger)
                    _ActionTile(
                        icon: a.icon,
                        label: a.label,
                        // Both deletes read as deletes.
                        color: a.color ?? widget.scheme.error,
                        onTap: a.onTap,
                        dense: true),
                ],
                const SizedBox(height: 6),
              ],
            ),
          ),
        ),
      ),
    );
    if (widget.maxHeight == null) return card;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: widget.maxHeight!),
      child: card,
    );
  }
}

/// On wide/desktop layouts, shows a small chevron on a message bubble while the
/// pointer hovers it — tapping it opens the action dropdown anchored there.
/// Long-press / right-click still work via the bubble's own gestures.
/// A video page inside the fullscreen media gallery: cache-first init, tap the
/// center button to play, tap the video to pause. Lives only while its page is
/// built, so swiping away disposes the controller.
// The attach menu's background as ONE seamless bubble: a rounded card with a
// downward tail merged into its bottom edge (like a chat bubble's beak), so the
// tail never reads as a separate, broken triangle. Drawn by a Material so it
// carries the card colour, elevation shadow, and clips its content.
class _MenuBubbleBorder extends ShapeBorder {
  const _MenuBubbleBorder({
    required this.radius,
    required this.tailWidth,
    required this.tailHeight,
    required this.tailFromRight,
  });
  final double radius;
  final double tailWidth;
  final double tailHeight;
  final double tailFromRight; // tail centre, measured in from the right edge.

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.only(bottom: tailHeight);

  Path _shape(Rect rect) {
    final body = Rect.fromLTWH(
        rect.left, rect.top, rect.width, rect.height - tailHeight);
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(body, Radius.circular(radius)));
    // Keep the tail on the straight part of the bottom edge so it merges
    // cleanly with the card instead of fighting a rounded corner.
    final minX = body.left + radius + tailWidth / 2;
    final maxX = body.right - radius - tailWidth / 2;
    var cx = body.right - tailFromRight;
    if (maxX >= minX) {
      cx = cx.clamp(minX, maxX);
    } else {
      cx = (body.left + body.right) / 2;
    }
    // Overlap the body edge slightly so there is no hairline seam.
    path.moveTo(cx - tailWidth / 2, body.bottom - 1);
    path.lineTo(cx + tailWidth / 2, body.bottom - 1);
    path.lineTo(cx, body.bottom + tailHeight);
    path.close();
    return path;
  }

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) => _shape(rect);
  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) => _shape(rect);
  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}
  @override
  ShapeBorder scale(double t) => _MenuBubbleBorder(
        radius: radius * t,
        tailWidth: tailWidth * t,
        tailHeight: tailHeight * t,
        tailFromRight: tailFromRight * t,
      );
}

// Bumped when the immersive theater player opens, so any inline gallery video
// playing behind it pauses — only one video is ever heard at a time.
final ValueNotifier<int> _galleryVideoPauseAll = ValueNotifier<int>(0);

class _GalleryVideo extends StatefulWidget {
  const _GalleryVideo({super.key, required this.url});
  final String url;
  @override
  State<_GalleryVideo> createState() => _GalleryVideoState();
}

class _GalleryVideoState extends State<_GalleryVideo> {
  VideoPlayerController? _c;
  bool _error = false;
  bool _duckedMusic = false; // we paused the song to play this clip's sound.

  @override
  void initState() {
    super.initState();
    _galleryVideoPauseAll.addListener(_onPauseSignal);
    _init();
  }

  // The theater player is opening in front of us — step aside so we're not
  // heard underneath it, and hand the song back.
  void _onPauseSignal() {
    _c?.pause();
    _resumeMusicIfDucked();
    if (mounted) setState(() {});
  }

  Future<void> _init() async {
    try {
      VideoPlayerController c;
      if (!kIsWeb) {
        File? f = await MediaStore.instance.cached(widget.url);
        f ??= await MediaStore.instance
            .getFile(widget.url, mediaAuthHeaders(widget.url));
        // 🔒 A sealed clip only ever plays opened, from the device.
        if (f == null && SealMedia.isSealed(widget.url)) {
          throw StateError('sealed clip unavailable');
        }
        c = f != null
            ? VideoPlayerController.file(f,
                videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true))
            : VideoPlayerController.networkUrl(Uri.parse(widget.url),
                httpHeaders: mediaAuthHeaders(widget.url),
                videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true));
      } else {
        final src = await MediaStore.instance.webSource(
            widget.url, mediaAuthHeaders(widget.url),
            mime: 'video/mp4');
        if (src == null) throw StateError('sealed clip unavailable');
        c = VideoPlayerController.networkUrl(Uri.parse(src),
            httpHeaders:
                src == widget.url ? mediaAuthHeaders(widget.url) : const {},
            videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true));
      }
      await c.initialize();
      if (!mounted) {
        c.dispose();
        return;
      }
      c.addListener(() {
        if (mounted) setState(() {});
      });
      c.setLooping(true);
      setState(() => _c = c);
    } catch (_) {
      if (mounted) setState(() => _error = true);
    }
  }

  @override
  void dispose() {
    _galleryVideoPauseAll.removeListener(_onPauseSignal);
    _resumeMusicIfDucked();
    _c?.dispose();
    super.dispose();
  }

  // Watching a clip with sound pauses the user's song and gives it back from
  // the same spot when the clip is paused or this page goes away.
  void _pauseMusicForVideo() {
    try {
      if (!_duckedMusic && (playbackBus.isPlaying?.call() ?? false)) {
        playbackBus.onPause?.call();
        _duckedMusic = true;
      }
    } catch (_) {}
  }

  void _resumeMusicIfDucked() {
    if (!_duckedMusic) return;
    _duckedMusic = false;
    try {
      playbackBus.onPlay?.call();
    } catch (_) {}
  }

  void _toggle() {
    final c = _c;
    if (c == null) return;
    if (c.value.isPlaying) {
      c.pause();
      _resumeMusicIfDucked();
    } else {
      _pauseMusicForVideo();
      c.play();
    }
  }

  String _fmtDur(Duration d) {
    final s = d.inSeconds;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  // A slim play/scrub bar at the bottom of the clip — ticking time + a
  // draggable seek slider — the same transport the fullscreen player has.
  Widget _galleryControls(VideoPlayerController c) {
    final dur = c.value.duration;
    final pos = c.value.position;
    final totalMs =
        dur.inMilliseconds <= 0 ? 1.0 : dur.inMilliseconds.toDouble();
    final curMs = pos.inMilliseconds.toDouble().clamp(0.0, totalMs);
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 22, 8, 6),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Color(0xCC000000), Color(0x00000000)],
        ),
      ),
      child: Row(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _toggle,
            child: Icon(
                c.value.isPlaying
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
                color: Colors.white,
                size: 24),
          ),
          const SizedBox(width: 6),
          Text(_fmtDur(pos),
              style: const TextStyle(color: Colors.white, fontSize: 11)),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 2.5,
                activeTrackColor: Colors.white,
                inactiveTrackColor: Colors.white30,
                thumbColor: Colors.white,
                overlayColor: Colors.white24,
                thumbShape:
                    const RoundSliderThumbShape(enabledThumbRadius: 6),
                overlayShape:
                    const RoundSliderOverlayShape(overlayRadius: 12),
              ),
              child: Slider(
                min: 0,
                max: totalMs,
                value: curMs,
                onChanged: (v) {
                  c.seekTo(Duration(milliseconds: v.round()));
                  setState(() {});
                },
              ),
            ),
          ),
          Text(_fmtDur(dur),
              style: const TextStyle(color: Colors.white, fontSize: 11)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    if (_error) {
      return const Center(
        child: Icon(Icons.broken_image_rounded,
            color: Colors.white54, size: 48),
      );
    }
    if (c == null || !c.value.isInitialized) {
      return const Center(
        child: SizedBox(
          width: 30,
          height: 30,
          child: CircularProgressIndicator(
              strokeWidth: 2, color: Colors.white),
        ),
      );
    }
    return Center(
      child: AspectRatio(
        aspectRatio:
            c.value.aspectRatio == 0 ? 16 / 9 : c.value.aspectRatio,
        child: Stack(
          alignment: Alignment.center,
          children: [
            VideoPlayer(c),
            // Full-area tap pauses while playing (lets the center button and
            // the gallery's chrome-toggle work when paused).
            if (c.value.isPlaying)
              Positioned.fill(
                child: GestureDetector(
                    onTap: _toggle, behavior: HitTestBehavior.opaque),
              ),
            AnimatedOpacity(
              opacity: c.value.isPlaying ? 0.0 : 1.0,
              duration: Motion.quick,
              child: GestureDetector(
                onTap: _toggle,
                child: Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.black.withValues(alpha: 0.45)),
                  child: const Icon(Icons.play_arrow_rounded,
                      color: Colors.white, size: 40),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _galleryControls(c),
            ),
          ],
        ),
      ),
    );
  }
}

class _HoverChevron extends StatefulWidget {
  const _HoverChevron({
    required this.enabled,
    required this.isMe,
    required this.onOpen,
    required this.child,
    this.reactions = const [],
    this.mine,
    this.onReact,
    this.onReply,
  });
  final bool enabled;
  final bool isMe;
  final void Function(Offset globalAnchor) onOpen;
  final Widget child;
  // Desktop hover: one slim glass pill (😊 · ↩ · ⌄) on the bubble's corner;
  // clicking 😊 unfolds the reaction strip — one click reacts.
  final List<String> reactions;
  final String? mine;
  final ValueChanged<String>? onReact;
  // ↩ in the pill (null = no reply for this message).
  final VoidCallback? onReply;

  @override
  State<_HoverChevron> createState() => _HoverChevronState();
}

class _HoverChevronState extends State<_HoverChevron> {
  bool _hover = false;
  // Desktop quick reactions float in an overlay ABOVE the bubble (a child
  // positioned outside the bubble can't be hovered or clicked), anchored to
  // it: a 😊 chip that unfolds into the emoji row.
  final _link = LayerLink();
  final _portal = OverlayPortalController();
  bool _rowOpen = false; // the full emoji row (vs. the 😊 chip)
  bool _overFloat = false; // pointer is on the floating chip / row
  bool _closing = false; // fading out before the overlay is removed
  Timer? _hideTimer;
  Timer? _outTimer;

  bool get _canReact =>
      widget.onReact != null && widget.reactions.isNotEmpty;

  bool _below = false; // no room above the bubble → chip sits under it
  ScrollPosition? _scroll;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Scrolling the chat folds the floating chip away — it lives in an
    // overlay and would otherwise ride up over the chat / app header.
    final pos = Scrollable.maybeOf(context)?.position;
    if (pos != _scroll) {
      _scroll?.removeListener(_onScroll);
      _scroll = pos;
      _scroll?.addListener(_onScroll);
    }
  }

  void _onScroll() {
    _outTimer?.cancel();
    if (_portal.isShowing) _portal.hide();
    if ((_rowOpen || _closing) && mounted) {
      setState(() {
        _rowOpen = false;
        _closing = false;
      });
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _outTimer?.cancel();
    _scroll?.removeListener(_onScroll);
    super.dispose();
  }

  /// Picks where the chip may float so it stays INSIDE the chat's visible
  /// message area: above the bubble when there's room, else just under it.
  /// false = neither fits (bubble mostly scrolled off) → no chip.
  bool _placeChip() {
    final me = context.findRenderObject();
    if (me is! RenderBox || !me.attached || !me.hasSize) return false;
    final sc = Scrollable.maybeOf(context)?.context.findRenderObject();
    if (sc is! RenderBox || !sc.attached || !sc.hasSize) {
      _below = false;
      return true;
    }
    const room = 26.0; // the pill's height beyond the bubble's edge + gap
    final top = me.localToGlobal(Offset.zero).dy;
    final bottom = top + me.size.height;
    final vTop = sc.localToGlobal(Offset.zero).dy;
    final vBottom = vTop + sc.size.height;
    if (top - room >= vTop && top < vBottom) {
      _below = false;
      return true;
    }
    if (bottom + room <= vBottom && bottom > vTop) {
      _below = true;
      return true;
    }
    return false;
  }

  void _enterBubble() {
    _hideTimer?.cancel();
    // Back on the bubble while it was fading out → it simply fades back in.
    if (_closing) {
      _outTimer?.cancel();
      setState(() => _closing = false);
    }
    if (!_hover) setState(() => _hover = true);
    if (!_portal.isShowing && _placeChip()) _portal.show();
  }

  /// Fold the chip / row away smoothly (fade + shrink), THEN drop the
  /// overlay — never a snap off.
  void _fadeOut() {
    if (!_portal.isShowing) return;
    setState(() => _closing = true);
    _outTimer?.cancel();
    _outTimer = Timer(const Duration(milliseconds: 170), () {
      if (!mounted || !_closing) return;
      if (_portal.isShowing) _portal.hide();
      setState(() {
        _closing = false;
        _rowOpen = false;
      });
    });
  }

  // Leaving the bubble toward the floating chip must not close it: wait a
  // beat, and only close if the pointer didn't land on the chip / row.
  void _leaveSoon() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(milliseconds: 220), () {
      if (!mounted || _overFloat) return;
      setState(() => _hover = false);
      _fadeOut();
    });
  }

  /// Aluta's glass: see-through, a whisper of an accent edge, a soft shadow
  /// — no solid white, so it never reads as a block over the chat.
  Widget _glass(ColorScheme scheme, Widget child,
          {EdgeInsets padding = EdgeInsets.zero, double? height}) =>
      _alutaGlass(scheme, child, padding: padding, height: height);

  Widget _floating(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ink = scheme.onSurfaceVariant;
    // The slim pill: 😊 · reply · ⌄ — one object, nothing stacked.
    final pill = _glass(
      scheme,
      height: 22,
      padding: const EdgeInsets.symmetric(horizontal: 2),
      Row(mainAxisSize: MainAxisSize.min, children: [
        if (_canReact)
          _PillButton(
            index: 0,
            tooltip: 'React',
            onTap: (_) => setState(() => _rowOpen = true),
            child: const Text('😊',
                style: TextStyle(fontSize: 13, height: 1)),
          ),
        if (widget.onReply != null)
          _PillButton(
            index: 1,
            tooltip: 'Reply',
            onTap: (_) {
              widget.onReply!();
              _overFloat = false;
              setState(() => _hover = false);
              _fadeOut();
            },
            child: Icon(Icons.reply_rounded, size: 14, color: ink),
          ),
        _PillButton(
          index: 2,
          tooltip: 'More',
          onTap: (pos) => widget.onOpen(pos),
          child: Icon(Icons.keyboard_arrow_down_rounded, size: 16, color: ink),
        ),
      ]),
    );
    final row = _glass(
      scheme,
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
      Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < widget.reactions.length; i++)
          // Each emoji pops in a beat after the one before — the strip
          // unfolds out of the 😊.
          TweenAnimationBuilder<double>(
            key: ValueKey('pop-${widget.reactions[i]}'),
            tween: Tween(begin: 0, end: 1),
            duration: Duration(milliseconds: 180 + 35 * i),
            curve: Curves.easeOutBack,
            builder: (_, t, child) => Opacity(
              opacity: t.clamp(0.0, 1.0),
              child: Transform.scale(scale: 0.3 + 0.7 * t, child: child),
            ),
            child: _HoverEmoji(
              emoji: widget.reactions[i],
              mine: widget.reactions[i] == widget.mine,
              scheme: scheme,
              onTap: () {
                final e = widget.reactions[i];
                widget.onReact?.call(e);
                // A little "sent" beat, then the strip folds away.
                _overFloat = false;
                setState(() => _hover = false);
                _fadeOut();
              },
            ),
          ),
        // ＋ → the full menu (every emoji + the message actions).
        _PillButton(
          index: widget.reactions.length,
          tooltip: 'More emoji',
          size: const Size(30, 30),
          onTap: (pos) => widget.onOpen(pos),
          child: Icon(Icons.add_rounded, size: 18, color: ink),
        ),
      ]),
    );
    // Pill ⇄ strip: it WIDENS sideways out of the 😊 (AnimatedSize anchored
    // to the bubble's side) while the two cross-fade; the whole float grows
    // out of the bubble's corner on show and tucks back into it on hide.
    final anchor = _below
        ? (widget.isMe ? Alignment.topRight : Alignment.topLeft)
        : (widget.isMe ? Alignment.bottomRight : Alignment.bottomLeft);
    final morph = AnimatedSize(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      alignment: anchor,
      child: AnimatedSwitcher(
        duration: Motion.quick,
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeIn,
        layoutBuilder: (cur, prev) => Stack(
            alignment: anchor, children: [...prev, ?cur]),
        child: KeyedSubtree(
            key: ValueKey(_rowOpen ? 'row' : 'pill'),
            child: _rowOpen ? row : pill),
      ),
    );
    final towardBubble = _below ? -6.0 : 6.0;
    final shown = TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutBack,
      builder: (_, t, child) => Opacity(
        opacity: t.clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(0, towardBubble * (1 - t)),
          child: Transform.scale(
              scale: 0.45 + 0.55 * t, alignment: anchor, child: child),
        ),
      ),
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 130),
        opacity: _closing ? 0 : 1,
        child: AnimatedScale(
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeIn,
          scale: _closing ? 0.5 : 1,
          alignment: anchor,
          child: morph,
        ),
      ),
    );
    return CompositedTransformFollower(
      link: _link,
      showWhenUnlinked: false,
      // On the bubble's top corner, half over its edge (never over the
      // text): right corner for my bubbles, left for theirs. Under the
      // bubble instead when it sits at the top edge of the chat.
      targetAnchor: _below
          ? (widget.isMe ? Alignment.bottomRight : Alignment.bottomLeft)
          : (widget.isMe ? Alignment.topRight : Alignment.topLeft),
      followerAnchor: _below
          ? (widget.isMe ? Alignment.topRight : Alignment.topLeft)
          : (widget.isMe ? Alignment.bottomRight : Alignment.bottomLeft),
      offset: Offset(widget.isMe ? -6 : 40, _below ? -11 : 11),
      child: Align(
        alignment: _below
            ? (widget.isMe ? Alignment.topRight : Alignment.topLeft)
            : (widget.isMe ? Alignment.bottomRight : Alignment.bottomLeft),
        widthFactor: 1,
        heightFactor: 1,
        child: MouseRegion(
          onEnter: (_) {
            _overFloat = true;
            _hideTimer?.cancel();
            if (_closing) {
              _outTimer?.cancel();
              setState(() => _closing = false);
            }
          },
          onExit: (_) {
            _overFloat = false;
            _leaveSoon();
          },
          child: Material(type: MaterialType.transparency, child: shown),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return OverlayPortal(
      controller: _portal,
      overlayChildBuilder: _floating,
      child: CompositedTransformTarget(
        link: _link,
        child: MouseRegion(
          onEnter: (_) => _enterBubble(),
          onHover: (_) {
            if (!_hover) _enterBubble();
          },
          onExit: (_) => _leaveSoon(),
          // The bubble lifts a hair while the pill is out — the two move
          // as one. The lift lands on WHOLE device pixels every frame (and
          // never overshoots): a fractional offset re-rasterises the text
          // between pixels each frame, which read as the words shivering.
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: _hover ? 1 : 0),
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            builder: (ctx, t, child) {
              final dpr = MediaQuery.devicePixelRatioOf(ctx);
              final dy = (-1.5 * t * dpr).roundToDouble() / dpr;
              return Transform.translate(offset: Offset(0, dy), child: child);
            },
            child: _HoverScope(hovering: _hover, child: widget.child),
          ),
        ),
      ),
    );
  }
}

/// A button in the hover pill / reaction strip: no fill until the pointer
/// is on it (then a soft tint), staggered in after the pill appears.
class _PillButton extends StatefulWidget {
  const _PillButton({
    required this.child,
    required this.onTap,
    required this.tooltip,
    this.index = 0,
    this.size = const Size(21, 20),
  });
  final Widget child;
  final void Function(Offset globalPos) onTap;
  final String tooltip;
  final int index;
  final Size size;
  @override
  State<_PillButton> createState() => _PillButtonState();
}

class _PillButtonState extends State<_PillButton> {
  bool _on = false;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 200 + 40 * widget.index),
      curve: Curves.easeOutBack,
      builder: (_, t, child) => Opacity(
        opacity: t.clamp(0.0, 1.0),
        child: Transform.translate(
            offset: Offset(0, 4 * (1 - t)), child: child),
      ),
      child: Tooltip(
        message: widget.tooltip,
        waitDuration: const Duration(milliseconds: 600),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _on = true),
          onExit: (_) => setState(() => _on = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => widget.onTap(d.globalPosition),
            child: AnimatedContainer(
              duration: Motion.instant,
              width: widget.size.width,
              height: widget.size.height,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _on
                    ? scheme.primary.withValues(alpha: 0.10)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
              ),
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}

/// One emoji in the desktop hover row: grows a little under the pointer.
class _HoverEmoji extends StatefulWidget {
  const _HoverEmoji({
    required this.emoji,
    required this.mine,
    required this.scheme,
    required this.onTap,
  });
  final String emoji;
  final bool mine;
  final ColorScheme scheme;
  final VoidCallback onTap;
  @override
  State<_HoverEmoji> createState() => _HoverEmojiState();
}

class _HoverEmojiState extends State<_HoverEmoji> {
  bool _on = false;
  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _on = true),
      onExit: (_) => setState(() => _on = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedScale(
          duration: Motion.instant,
          scale: _on ? 1.35 : 1,
          child: Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: widget.mine
                ? BoxDecoration(
                    color: widget.scheme.primary.withValues(alpha: 0.18),
                    shape: BoxShape.circle)
                : null,
            child: Text(widget.emoji,
                style: const TextStyle(fontSize: 19, height: 1)),
          ),
        ),
      ),
    );
  }
}

/// Publishes a bubble's hover state (from [_HoverChevron]) to descendants, so
/// the in-row Keepsake side button can reveal on hover without the bubble
/// jumping. Absent on touch builds — hover simply stays false there.
class _HoverScope extends InheritedWidget {
  const _HoverScope({required this.hovering, required super.child});
  final bool hovering;

  static bool of(BuildContext context) {
    final s = context.dependOnInheritedWidgetOfExactType<_HoverScope>();
    return s?.hovering ?? false;
  }

  @override
  bool updateShouldNotify(_HoverScope old) => old.hovering != hovering;
}

/// A full-screen in-app video player for chat videos — plays inline (tap to
/// play/pause), with a close button and a PINNED Keepsake star while watching.
class _ChatVideoPlayer extends StatefulWidget {
  const _ChatVideoPlayer({required this.url, this.onKeep});
  final String url;
  final VoidCallback? onKeep;

  @override
  State<_ChatVideoPlayer> createState() => _ChatVideoPlayerState();
}

class _ChatVideoPlayerState extends State<_ChatVideoPlayer>
    with SingleTickerProviderStateMixin {
  VideoPlayerController? _c;
  bool _error = false;
  double _dragDy = 0; // live drag-to-dismiss offset
  AnimationController? _settleCtrl;

  @override
  void initState() {
    super.initState();
    _settleCtrl = AnimationController(
        vsync: this, duration: Motion.quick);
    _init();
  }

  // Release of a downward drag: pop to close past the threshold, else spring
  // the view back into place.
  void _settleDrag(bool close) {
    if (close) {
      Navigator.pop(context);
      return;
    }
    final ctrl = _settleCtrl;
    final start = _dragDy;
    if (ctrl == null || start == 0) {
      setState(() => _dragDy = 0);
      return;
    }
    ctrl.reset();
    final anim = Tween<double>(begin: start, end: 0.0)
        .animate(CurvedAnimation(parent: ctrl, curve: Curves.easeOut));
    void tick() {
      if (mounted) setState(() => _dragDy = anim.value);
    }
    anim.addListener(tick);
    ctrl.forward().whenComplete(() {
      anim.removeListener(tick);
      if (mounted) setState(() => _dragDy = 0);
    });
  }

  Future<void> _init() async {
    try {
      VideoPlayerController c;
      if (!kIsWeb) {
        // Cache-first, exactly like the bubble: play from the device so the
        // fullscreen view doesn't depend on streaming (which fails on some
        // platforms with "can't play on this device"). Reuse the cached copy
        // the bubble already downloaded, or fetch it once if missing.
        File? f = await MediaStore.instance.cached(widget.url);
        f ??= await MediaStore.instance
            .getFile(widget.url, mediaAuthHeaders(widget.url));
        // 🔒 A sealed clip only ever plays opened, from the device.
        if (f == null && SealMedia.isSealed(widget.url)) {
          throw StateError('sealed clip unavailable');
        }
        c = f != null
            ? VideoPlayerController.file(f,
                videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true))
            : VideoPlayerController.networkUrl(
                Uri.parse(widget.url),
                httpHeaders: mediaAuthHeaders(widget.url),
                videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
              );
      } else {
        final src = await MediaStore.instance.webSource(
            widget.url, mediaAuthHeaders(widget.url),
            mime: 'video/mp4');
        if (src == null) throw StateError('sealed clip unavailable');
        c = VideoPlayerController.networkUrl(
          Uri.parse(src),
          httpHeaders:
              src == widget.url ? mediaAuthHeaders(widget.url) : const {},
          videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
        );
      }
      await c.initialize();
      if (!mounted) {
        c.dispose();
        return;
      }
      setState(() => _c = c);
      c.addListener(_onTick);
      c.setLooping(true);
      c.play();
      _pauseMusicForVideo();
    } catch (_) {
      if (mounted) setState(() => _error = true);
    }
  }

  // The immersive player owns the sound while it's open: pause the user's song
  // on entry and give it back (from the same spot) when the player closes.
  bool _duckedMusic = false;
  void _pauseMusicForVideo() {
    try {
      if (!_duckedMusic && (playbackBus.isPlaying?.call() ?? false)) {
        playbackBus.onPause?.call();
        _duckedMusic = true;
      }
    } catch (_) {}
  }

  void _resumeMusicIfDucked() {
    if (!_duckedMusic) return;
    _duckedMusic = false;
    try {
      playbackBus.onPlay?.call();
    } catch (_) {}
  }

  void _onTick() {
    if (mounted) setState(() {});
  }

  String _fmtDur(Duration d) {
    final s = d.inSeconds;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  // Fullscreen playback controls: play/pause, ticking time, draggable seek bar.
  Widget _fsControls(VideoPlayerController c) {
    final dur = c.value.duration;
    final pos = c.value.position;
    final totalMs =
        dur.inMilliseconds <= 0 ? 1.0 : dur.inMilliseconds.toDouble();
    final curMs = pos.inMilliseconds.toDouble().clamp(0.0, totalMs);
    final accent = Theme.of(context).colorScheme.primary;
    return Container(
      padding: EdgeInsets.fromLTRB(
          12, 34, 12, 20 + MediaQuery.of(context).padding.bottom),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Color(0xE6000000), Color(0x00000000)],
        ),
      ),
      child: Row(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (c.value.isPlaying) {
                c.pause();
              } else {
                final pp = c.value.position;
                final dd = c.value.duration;
                if (dd > Duration.zero &&
                    pp >= dd - const Duration(milliseconds: 250)) {
                  c.seekTo(Duration.zero);
                }
                c.play();
              }
              setState(() {});
            },
            child: Icon(
                c.value.isPlaying
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
                color: Colors.white,
                size: 30),
          ),
          const SizedBox(width: 8),
          Text(_fmtDur(pos),
              style: const TextStyle(color: Colors.white, fontSize: 12)),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                activeTrackColor: accent,
                inactiveTrackColor: Colors.white24,
                thumbColor: Colors.white,
                overlayColor: accent.withValues(alpha: 0.2),
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                overlayShape:
                    const RoundSliderOverlayShape(overlayRadius: 14),
              ),
              child: Slider(
                min: 0,
                max: totalMs,
                value: curMs,
                onChanged: (v) {
                  c.seekTo(Duration(milliseconds: v.round()));
                  setState(() {});
                },
              ),
            ),
          ),
          Text(_fmtDur(dur),
              style: const TextStyle(color: Colors.white, fontSize: 12)),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _settleCtrl?.dispose();
    _resumeMusicIfDucked();
    _c?.removeListener(_onTick);
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    final accent = Theme.of(context).colorScheme.primary;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final stageColor = isDark ? Colors.black : Colors.white;
    final onStage = isDark ? Colors.white70 : Colors.black54;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (c == null || !c.value.isInitialized) return;
        if (c.value.isPlaying) {
          c.pause();
        } else {
          c.play();
        }
        setState(() {});
      },
      // Swipe down — or click-hold and drag down on desktop — to dismiss.
      onVerticalDragUpdate: (d) {
        setState(() => _dragDy = (_dragDy + d.delta.dy).clamp(-60.0, 600.0));
      },
      onVerticalDragEnd: (d) {
        final v = d.primaryVelocity ?? 0;
        _settleDrag(_dragDy > 120 || v > 700);
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          Transform.translate(
            offset: Offset(0, _dragDy),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Container(color: stageColor),
          if (_error)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text("This video can't play on this device.",
                    textAlign: TextAlign.center,
                    style: TextStyle(color: onStage)),
              ),
            )
          else if (c == null || !c.value.isInitialized)
            Center(
                child: CircularProgressIndicator(
                    color: isDark ? Colors.white : accent))
          else
            Center(
              child: AspectRatio(
                aspectRatio:
                    c.value.aspectRatio == 0 ? 16 / 9 : c.value.aspectRatio,
                child: VideoPlayer(c),
              ),
            ),
          if (c != null &&
              c.value.isInitialized &&
              !c.value.isPlaying &&
              !_error)
            Center(
              child: Icon(Icons.play_arrow_rounded,
                  color: onStage, size: 64),
            ),
          if (c != null && c.value.isInitialized && !_error)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _fsControls(c),
            ),
          Positioned(
            top: 40,
            right: 16,
            child: Material(
              color: Colors.black.withValues(alpha: 0.42),
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: IconButton(
                tooltip: 'Close',
                icon: const Icon(Icons.close_rounded, color: Colors.white),
                onPressed: () => Navigator.pop(context),
              ),
            ),
          ),
          if (widget.onKeep != null && !(c?.value.isPlaying ?? false))
            Positioned(
              right: 14,
              bottom: 96,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: widget.onKeep,
                  borderRadius: BorderRadius.circular(Radii.xxl),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 9),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(Radii.xxl),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.auto_awesome_rounded,
                            size: 16, color: Colors.white),
                        SizedBox(width: 6),
                        Text('Keep',
                            style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                                fontSize: 13)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
          ),
        ],
      ),
    );
  }
}

/// A small circular "keep to Our Space" button that floats on a bubble's inner
/// side — revealed on hover on desktop, persistent (a touch subtler) on mobile,
/// WhatsApp-forward style. Only inserted when the user has a bond; it reserves
/// its slot so the bubble never shifts when it fades in.
class _KeepSideButton extends StatelessWidget {
  const _KeepSideButton(
      {required this.isPhone, required this.starsOn, required this.onKeep});
  final bool isPhone;
  final ValueNotifier<bool> starsOn;
  final VoidCallback onKeep;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final btn = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onKeep,
      child: Tooltip(
        message: 'Keep in Our Space',
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            // A near-transparent circle with a whisper-thin themed ring and a
            // faint brand sparkle — subtle enough to never fight the bubble
            // text, but easy to catch for a one-tap Keepsake.
            color: scheme.primary.withValues(alpha: isPhone ? 0.12 : 0.14),
            shape: BoxShape.circle,
            border: Border.all(
                color: scheme.primary.withValues(alpha: 0.42), width: 1),
          ),
          child: Icon(Icons.auto_awesome_rounded,
              size: 15,
              color: scheme.primary.withValues(alpha: 0.95)),
        ),
      ),
    );
    return ValueListenableBuilder<bool>(
      valueListenable: starsOn,
      builder: (context, on, _) {
        // Visible when the ambient stars are "on" (a recent tap) or on desktop
        // hover — a gentle, transitional dissolve, never a snap.
        final visible = on || _HoverScope.of(context);
        return AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: Motion.slow,
          curve: Curves.easeInOut,
          child: AnimatedScale(
            scale: visible ? 1 : 0.78,
            duration: Motion.slow,
            curve: Curves.easeOutBack,
            child: IgnorePointer(ignoring: !visible, child: btn),
          ),
        );
      },
    );
  }
}

/// Aluta's frosted glass pill (the message hover pill, "back to latest"…):
/// blurred, faintly tinted, soft shadow.
Widget _alutaGlass(ColorScheme scheme, Widget child,
    {EdgeInsets padding = EdgeInsets.zero, double? height}) {
  final dark = scheme.brightness == Brightness.dark;
  return DecoratedBox(
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(999),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: dark ? 0.32 : 0.10),
          blurRadius: 14,
          offset: const Offset(0, 4),
        ),
      ],
    ),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: Glass(
        sigma: 10,
        child: Container(
          height: height,
          padding: padding,
          decoration: BoxDecoration(
            color: scheme.surface.withValues(alpha: dark ? 0.45 : 0.55),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
                color: dark
                    ? Colors.white.withValues(alpha: 0.08)
                    : scheme.primary.withValues(alpha: 0.14)),
          ),
          child: child,
        ),
      ),
    ),
  );
}

/// The chat list's soft bottom edge (10 px fade above the composer), on
/// computers only (see ListEdgeFade).
class _BottomFade extends StatelessWidget {
  const _BottomFade({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => ListEdgeFade(
        shaderCallback: (r) {
          final f = r.height <= 0 ? 0.0 : (10 / r.height).clamp(0.0, 0.4);
          return LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: const [Colors.white, Colors.white, Colors.transparent],
            stops: [0.0, 1.0 - f, 1.0],
          ).createShader(r);
        },
        child: child,
      );
}
