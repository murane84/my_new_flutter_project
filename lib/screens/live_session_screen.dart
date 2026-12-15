import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import '../services/haptics.dart';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:just_audio/just_audio.dart';
import 'package:file_picker/file_picker.dart';

import '../services/live_session_service.dart';
import 'api_service.dart';
import '../services/live_audio_cache.dart' show liveTrackFingerprint;
import 'home_page.dart' show playbackBus, playlistNotifier;
import '../state/playback_state.dart';
import '../utils/file_bytes.dart';
import '../utils/smooth_wheel.dart';
import '../utils/toast_helper.dart';
import '../services/net_check.dart';
import '../utils/app_config.dart';
import '../utils/net_image.dart' show authNetworkImageProvider;
import '../widgets/calm_gif.dart';
import 'token_helper.dart' show mediaAuthHeaders;
import 'gif_picker.dart' show GifPicker, GifResult;
import 'music/player_disc_style.dart'
    show PlayerDisc, PlayerStyleController, showPlayerStyleSheet;
import 'music_controls.dart' show PlayKey;
import 'relationship_space_page.dart'
    show pickDiaryReaction, resolveAvatarUrl;
import '../utils/marquee_text.dart';
import '../widgets/animated_reaction.dart';
import '../widgets/liquid_choice.dart';
import '../widgets/tap_chip.dart';
import '../widgets/now_glow.dart';
import '../widgets/person_avatar.dart';
import '../widgets/shared_harmony.dart';
import '../widgets/aluta_composer_field.dart';
import '../services/track_title.dart' show displayTitleForPath;
import '../utils/readable.dart';
import '../services/contact_names.dart';
import '../widgets/concert_stage.dart';
import '../widgets/playing_bars.dart';
import '../services/online_watch.dart';
import '../widgets/edge_scroll_row.dart';
import '../utils/motion.dart';
import '../utils/radii.dart';
import '../utils/adaptive_sheet.dart';
import '../utils/depth.dart';
import '../widgets/song_art.dart';
import 'live/live_pause_fx.dart';

/// Popup "Listen Together" session UI for both the host (DJ) and a listener.
/// Presented with `showDialog(...)` so it floats over the chat instead of
/// taking over the whole screen.
///
/// Host: created with [LiveSessionScreen.host] — starts streaming the picked
/// song's bytes and controls play/pause/seek.
/// Listener: created with [LiveSessionScreen.listener] — joins and mirrors the
/// host's playback from the in-memory stream.
class LiveSessionScreen extends StatefulWidget {
  const LiveSessionScreen._({
    required this.role,
    required this.token,
    required this.myUserId,
    required this.peerName,
    this.receiverId,
    this.audioBytes,
    this.title,
    this.durationMs,
    this.sessionId,
    this.track,
    this.resume = false,
    this.startPositionMs = 0,
    this.isRoom = false,
    this.myName,
    this.conversationId,
  });

  /// Host-only: a GROUP Listen Together room opened inside this group.
  final int? conversationId;

  final LiveRole role;
  final String token;
  final int myUserId;
  final String peerName;
  // The signed-in user's own display name — used to attribute a track a
  // listener contributes to a room ("added by <myName>"). Optional.
  final String? myName;
  // Host-only: true when hosting an OPEN "Listening Room" (drop-in for the whole
  // circle) rather than a 1:1 invite. Drives startRoom() vs startHost() and the
  // "waiting for your circle" copy.
  final bool isRoom;
  // When true, rebind to the already-running [activeLiveSession] instead of
  // creating/starting a new one (reopening a minimised session).
  final bool resume;
  // Host-only: position (ms) to begin the shared song at, so sharing the
  // currently-playing track blends in without restarting.
  final int startPositionMs;

  // Host-only
  final int? receiverId;
  final Uint8List? audioBytes;
  final String? title;
  final int? durationMs;

  // Listener-only
  final String? sessionId;
  final Map<String, dynamic>? track;

  factory LiveSessionScreen.host({
    required String token,
    required int myUserId,
    required int receiverId,
    required Uint8List audioBytes,
    required String title,
    required String peerName,
    int? durationMs,
    int startPositionMs = 0,
  }) =>
      LiveSessionScreen._(
        role: LiveRole.host,
        token: token,
        myUserId: myUserId,
        peerName: peerName,
        receiverId: receiverId,
        audioBytes: audioBytes,
        title: title,
        durationMs: durationMs,
        startPositionMs: startPositionMs,
      );

  /// Host an OPEN "Listening Room" — a drop-in space the whole circle can join,
  /// seeded with [audioBytes]/[title]. No receiver; the backend announces it.
  factory LiveSessionScreen.roomHost({
    required String token,
    required int myUserId,
    required Uint8List audioBytes,
    required String title,
    int? durationMs,
    int startPositionMs = 0,
    int? conversationId,
    String? groupName,
  }) =>
      LiveSessionScreen._(
        role: LiveRole.host,
        token: token,
        myUserId: myUserId,
        peerName: groupName ?? 'your circle',
        audioBytes: audioBytes,
        title: title,
        durationMs: durationMs,
        startPositionMs: startPositionMs,
        isRoom: true,
        conversationId: conversationId,
      );

  factory LiveSessionScreen.listener({
    required String token,
    required int myUserId,
    required String sessionId,
    required Map<String, dynamic> track,
    required String peerName,
    String? myName,
  }) =>
      LiveSessionScreen._(
        role: LiveRole.listener,
        token: token,
        myUserId: myUserId,
        peerName: peerName,
        sessionId: sessionId,
        track: track,
        myName: myName,
      );

  /// Reopen the currently-minimised session. Reads [activeLiveSession] for its
  /// controller and display info.
  factory LiveSessionScreen.resume() {
    final s = activeLiveSession!;
    return LiveSessionScreen._(
      role: s.role,
      token: s.token,
      myUserId: s.myUserId,
      peerName: s.peerName,
      title: s.title,
      resume: true,
    );
  }

  @override
  State<LiveSessionScreen> createState() => _LiveSessionScreenState();
}

/// Cleans up a session that ended remotely while it was minimised (no screen
/// mounted to handle `onEnded`). Clearing the notifier hides the live banner.
void _handleMinimizedEnd(String reason) {
  final s = activeLiveSession;
  // A transport glitch while minimised should NOT kill the session — try to
  // reconnect quietly in the background (host keeps playing locally; a listener
  // rebuffers). Only a real end ('host_left' / 'host_ended' / 'ended') falls
  // through to teardown.
  if (s != null && reason == 'disconnected') {
    // IMPORTANT: a SINGLE failed attempt must not end the session. Backgrounding
    // the app — e.g. opening the gallery/share picker to send a screenshot in a
    // DM — briefly drops the socket, and the first reconnect fires while the
    // app is still paused (no network), so it fails immediately. Retry with a
    // short backoff instead; a later attempt lands once the app is foreground
    // again, well within the server's host-grace window. Only give up after
    // sustained failure.
    _attemptMinimizedReconnect(s, 0);
    return;
  }
  _finalizeMinimizedEnd();
}

void _attemptMinimizedReconnect(ActiveLiveSession s, int attempt) {
  // The session may have been ended or replaced between retries.
  if (activeLiveSession != s) return;
  final c = s.controller;
  final Future<void> fut = s.role == LiveRole.host
      ? c.reconnectAsHost(myUserId: s.myUserId, token: s.token)
      : c.reconnectAsListener(
          sessionId: c.sessionId ?? '',
          myUserId: s.myUserId,
          token: s.token,
        );
  fut.catchError((_) {
    if (activeLiveSession != s) return;
    if (attempt >= 5) {
      // ~45s of retries elapsed (3+6+9+12+15s) — past a transient background
      // blip and within the 180s host grace. Treat as a real end now.
      _finalizeMinimizedEnd();
      return;
    }
    Future.delayed(Duration(seconds: 3 * (attempt + 1)), () {
      _attemptMinimizedReconnect(s, attempt + 1);
    });
  });
}

void _finalizeMinimizedEnd() {
  final s = activeLiveSession;
  activeLiveSession = null;
  providerContainer.read(liveSessionProvider.notifier).stop();
  s?.controller.dispose();
}

class _LiveSessionScreenState extends State<LiveSessionScreen>
    with SingleTickerProviderStateMixin {
  late LiveSessionController _c;
  // Up-next list scroll (host + guest views) — for "find the playing song".
  final ScrollController _queueCtrl = SmoothWheelController();
  // Follow-along: the queue opens on the shared playing song and glides to
  // each new one — unless I scrolled it myself in the last few seconds (a
  // guest browsing to add a song is never yanked away). ⌖ always jumps.
  DateTime _queueTouched = DateTime.fromMillisecondsSinceEpoch(0);
  int _followedIdx = -1;
  final NowGlowController _queueGlow = NowGlowController();
  // Song-picker hints: a track's content fingerprint cached by file path (so we
  // only ever read+hash a given file once per session), and whether the partner
  // can already play it instantly. Populated by a bounded background pass when
  // the picker opens; purely advisory (a ⚡ chip), never blocks adding a song.
  final Map<String, String> _fpByPath = {};
  final Set<String> _instantPaths = {};
  String _status = 'Connecting…';
  // Host waiting for a 1:1 partner: are they even online? (polled gently
  // until they join) — offline → say so + "notify me", not wait forever.
  Timer? _awayTimer;
  bool _peerAway = false;
  bool _peerJoined = false;

  void _watchPeerPresence() {
    final id = widget.receiverId;
    if (!_isHost || widget.isRoom || id == null) return;
    Future<void> check() async {
      if (!mounted || _peerJoined) {
        _awayTimer?.cancel();
        return;
      }
      final st = await ApiService().fetchFriendStatus(id);
      if (!mounted || _peerJoined || st.isEmpty) return;
      final away = st['is_online'] != true;
      if (away == _peerAway) return;
      setState(() {
        _peerAway = away;
        _status = away
            ? '${widget.peerName} is offline · we\'ll ping you when back'
            : 'Waiting for ${widget.peerName} to join…';
      });
    }

    check();
    _awayTimer?.cancel();
    _awayTimer = Timer.periodic(const Duration(seconds: 15), (_) => check());
  }
  String _title = '';
  bool _ready = false;
  // The host's music plays on its own device, so the DJ keeps the transport
  // even while the room's connection is re-established.
  bool get _canControl => _ready || _isHost;
  // True while we're closing the popup to minimise (keep the session alive).
  bool _minimizing = false;
  // Listener lost the transport and can choose to reconnect.
  bool _lostConnection = false;
  // True once the user intentionally leaves/ends (so a socket close doesn't
  // pop the reconnect prompt).
  bool _leaving = false;
  // Host side: the listener announced a deliberate 'leaving', so a following
  // 'peer_left' should NOT be relabelled as "lost connection".
  bool _peerGoneGraceful = false;
  // ── Live reactions ("concert lighter") ─────────────────────────────────────
  // Ephemeral floating emoji both partners see in real time (relayed over the
  // session WS, nothing stored). _reactionCount tallies the session total for
  // the save-this-session summary.
  final List<_FloatReaction> _floats = [];
  int _floatSeq = 0;
  int _reactionCount = 0;
  // Who's dropped in (from the server roster) and a live feed of reactions with
  // the sender attached — the "People" + "Chat" regions of the hub.
  final List<_Participant> _participants = [];

  /// Just the two of us (not a room) — the player may show us as a Duet.
  bool get _oneToOne => !widget.isRoom && _participants.length <= 2;
  // GROUP room: members who haven't dropped in yet (from the roster).
  final List<_Participant> _waiting = [];
  final List<_ReactionLog> _reactionFeed = [];
  // The feed and the rising emoji repaint on their own (see their builders):
  // a burst of hearts no longer repaints the whole session for each one.
  final ValueNotifier<int> _feedRev = ValueNotifier<int>(0);
  final ValueNotifier<int> _floatsRev = ValueNotifier<int>(0);
  // The group-chat composer for the reactions column, and whether the "In the
  // room" avatar strip is collapsed to give the feed more vertical room.
  final TextEditingController _commentCtrl = TextEditingController();
  final FocusNode _commentFocus = FocusNode();
  bool _peopleCollapsed = false;
  // Resolved once so feed avatars can load profile photos.
  String _apiBase = '';
  // Save-this-session (host 1:1 only): when the set ends, offer to keep it as a
  // dated memory on the Our Space wall. Guarded so it's offered at most once.
  final DateTime _sessionStart = DateTime.now();
  bool _saveOffered = false;
  // The host's bonds, pre-fetched so a Live Room set can be saved to one of
  // them (a room has no single partner). Empty for a listener / no bonds.
  List<Map<String, dynamic>> _hostSpaces = const [];
  final math.Random _rand = math.Random();
  // Kept to emoji that render bright on BOTH light and dark — the old 🎶 is a
  // dark-navy glyph that vanished on the dark tray, so a guitar 🎸 takes its
  // music slot.
  static const List<String> _quickReactions = ['❤️', '🔥', '😍', '🎸', '👏', '🥹'];
  // The music panel also observes session repeat/shuffle. While this popup is
  // open it takes over those callbacks (so its own buttons rebuild on a synced
  // change) but CHAINS the panel's, and restores them on minimise so the
  // persistent panel keeps working underneath.
  bool _flagCbsBound = false;

  bool get _isHost => widget.role == LiveRole.host;

  // Take over (chained) the controller's repeat/shuffle notifications so this
  // popup rebuilds when the SHARED mode changes — whether we set it or it was
  // synced from the peer. Scheduled post-frame so it runs after the music
  // panel has bound its own (microtask), letting the popup win while it's up.
  // Repaint when repeat / shuffle / contributions change — set here or synced
  // from the peer. A listener on the controller's shared signal, so the music
  // panel (which has its own) can never take it over and freeze our buttons.
  void _bindFlagCallbacks() {
    if (_flagCbsBound) return;
    _flagCbsBound = true;
    _c.flagsRev.addListener(_onFlagsChanged);
  }

  void _onFlagsChanged() {
    if (mounted) setState(() {});
  }

  void _restoreFlagCallbacks() {
    if (!_flagCbsBound) return;
    _flagCbsBound = false;
    _c.flagsRev.removeListener(_onFlagsChanged);
  }

  // Drives the now-playing-style disc rotation (one slow turn), running while
  // audio plays and paused otherwise — like the main Now Playing screen.
  AnimationController? _discSpinMade;
  AnimationController get _discSpin =>
      _discSpinMade ??= (AnimationController(
    vsync: this,
    duration: const Duration(seconds: 10),
  ));

  // The concert backdrop follows the music (and cheers on reactions).
  final ValueNotifier<bool> _stagePlaying = ValueNotifier<bool>(false);
  final ValueNotifier<int> _stageCheer = ValueNotifier<int>(0);

  void _syncDiscSpin(bool playing) {
    // Called from build → hand the change over after this frame.
    if (_stagePlaying.value != playing) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _stagePlaying.value = playing;
      });
    }
    if (playing) {
      if (!_discSpin.isAnimating) _discSpin.repeat();
    } else {
      if (_discSpin.isAnimating) _discSpin.stop();
    }
  }

  @override
  void initState() {
    super.initState();
    _title = widget.title ?? (widget.track?['title'] as String?) ?? 'Live song';
    // Resolve the media base so feed avatars can show profile photos.
    AppConfig.baseUrl.then((b) {
      if (mounted) setState(() => _apiBase = b);
    });
    // Pre-fetch the host's bonds so a Live Room set can be saved to one of them.
    if (_isHost) _prefetchHostSpaces();

    if (widget.resume && activeLiveSession != null) {
      // Reopening a minimised session — rebind to the live controller and
      // re-point its handlers at this fresh screen. No restart.
      _c = activeLiveSession!.controller;
      _c.onEvent = _onEvent;
      _c.onEnded = _onEnded;
      _c.onError = (e) => _snack('Connection error: $e');
      _c.onQueueChanged = _syncFromQueue;
      // Roster updates while minimised went nowhere — ask for it afresh.
      _c.requestRoster();
      // The host said yes to my song while this was minimised → save it now.
      final share = _c.pendingSongShare;
      if (share != null) {
        _c.pendingSongShare = null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _onSongShare(share);
        });
      }
      _ready = true;
      _status = _isHost
          ? 'Sharing with ${widget.peerName}'
          : 'Listening with ${widget.peerName}';
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _bindFlagCallbacks();
        // Reopened mid-session: land on the song playing now.
        _syncFromQueue();
      });
      return;
    }

    // Fresh session. Stop this device's own music player so only the live
    // stream is heard (host was paused at share time; this covers the
    // listener the moment they join).
    playbackBus.onPause?.call();

    _c = LiveSessionController(
      onEvent: _onEvent,
      onEnded: _onEnded,
      onError: (e) => _snack('Connection error: $e'),
    );
    _c.onQueueChanged = _syncFromQueue;
    _c.isRoomSession = widget.isRoom; // calls: a room plays on, a 1:1 waits
    // Register the active session BEFORE announcing it. The music panel listens
    // for the announcement and immediately reads activeLiveSession.controller to
    // subscribe to the live player's play/pause stream — if we announced first,
    // that read would be null and the now-playing bar would never learn the
    // live playing state (its play/pause icon would stay stuck).
    activeLiveSession = ActiveLiveSession(
      controller: _c,
      role: widget.role,
      peerName: widget.peerName,
      title: _title,
      token: widget.token,
      myUserId: widget.myUserId,
      isRoom: widget.isRoom,
      peerId: widget.receiverId,
    );
    // Broadcast that a live co-listening session is active so ambient UI
    // (the persistent banner / bars) can reflect it. Deferred to a microtask:
    // this runs inside initState (the widget tree is building), and Riverpod
    // forbids changing a provider mid-build ("Tried to modify a provider while
    // the widget tree was building"). activeLiveSession above is already set,
    // so anything reacting to the announcement still finds the controller.
    final peer = widget.peerName;
    final asHost = _isHost;
    Future.microtask(() => providerContainer
        .read(liveSessionProvider.notifier)
        .start(peer: peer, asHost: asHost));
    _start();
    WidgetsBinding.instance.addPostFrameCallback((_) => _bindFlagCallbacks());
  }

  // Close the popup but keep the session running in the background. Re-point
  // the controller's handlers to a global cleanup so a remote end while
  // minimised still tears down and hides the banner.
  void _minimize() {
    _minimizing = true;
    _restoreFlagCallbacks();
    _c.onEvent = null;
    _c.onError = (_) {};
    _c.onEnded = _handleMinimizedEnd;
    if (Navigator.of(context).canPop()) Navigator.of(context).pop();
  }

  Future<void> _start() async {
    try {
      if (_isHost) {
        setState(() =>
            _status = widget.isRoom ? 'Opening your room…' : 'Starting session…');
        if (widget.isRoom) {
          await _c.startRoom(
            myUserId: widget.myUserId,
            token: widget.token,
            audioBytes: widget.audioBytes!,
            title: _title,
            durationMs: widget.durationMs,
            startPositionMs: widget.startPositionMs,
            conversationId: widget.conversationId,
          );
        } else {
          await _c.startHost(
            receiverId: widget.receiverId!,
            myUserId: widget.myUserId,
            token: widget.token,
            audioBytes: widget.audioBytes!,
            title: _title,
            durationMs: widget.durationMs,
            startPositionMs: widget.startPositionMs,
          );
        }
        if (!mounted) return;
        setState(() {
          _ready = true;
          _status = widget.isRoom
              ? 'Your room is live — your circle can drop in'
              : 'Waiting for ${widget.peerName} to join…';
        });
        _watchPeerPresence();
        _c.requestRoster();
      } else {
        setState(() => _status = 'Joining ${widget.peerName}’s session…');
        await _c.joinAsListener(
          sessionId: widget.sessionId!,
          myUserId: widget.myUserId,
          token: widget.token,
        );
        if (!mounted) return;
        setState(() {
          _ready = true;
          _status = 'Buffering the song…';
        });
        _c.requestRoster();
      }
    } catch (e) {
      _snack('Could not start session: $e');
      _dismiss();
    }
  }

  // Closes the popup. Uses pop() (not maybePop) because the PopScope below sets
  // canPop:false, which deliberately blocks maybePop.
  void _dismiss() {
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  // Rebuild on any queue/index change and keep the popup title correct for
  // whichever role we are: the host reads its own queue, the listener reads the
  // title the controller mirrored from the host.
  void _syncFromQueue() {
    if (!mounted) return;
    final idx = _isHost ? _c.currentIndex : _c.remoteIndex;
    if (idx >= 0 && idx != _followedIdx) {
      final first = _followedIdx < 0;
      _followedIdx = idx;
      if (DateTime.now().difference(_queueTouched) >
          const Duration(seconds: 5)) {
        // First landing is instant (opening on it); later ones glide.
        WidgetsBinding.instance.addPostFrameCallback(
            (_) => _locateQueueNow(animate: !first));
      }
    }
    setState(() {
      if (_isHost) {
        if (_c.currentIndex >= 0 && _c.currentIndex < _c.queue.length) {
          _title = _c.queue[_c.currentIndex].title;
        }
      } else if (_c.currentTitle.isNotEmpty) {
        _title = _c.currentTitle;
      }
    });
  }

  void _onEvent(Map<String, dynamic> e) {
    if (!mounted) return;
    switch (e['type']) {
      case 'peer_joined':
        _peerJoined = true;
        _peerAway = false;
        _awayTimer?.cancel();
        setState(() {
          _lostConnection = false;
          _peerGoneGraceful = false;
          _status = '${widget.peerName} joined — listening together';
        });
        break;
      case 'leaving':
        // Listener left on purpose (host side).
        setState(() {
          _peerGoneGraceful = true;
          _status = '${widget.peerName} left the session';
        });
        break;
      case 'peer_left':
        // Listener's socket dropped (host side). Only relabel as a connection
        // loss if they didn't just announce a deliberate leave.
        if (!_peerGoneGraceful) {
          setState(() => _status = '${widget.peerName} lost connection');
        }
        break;
      case 'host_reconnecting':
        // Listener side: the host had a network glitch. Show a waiting state
        // (playback was paused by the controller) until they come back.
        setState(() => _status =
            '${widget.peerName}’s connection is catching up…');
        break;
      case 'meta':
      case 'track_change':
        // Host switched songs (or initial meta) — follow the new title.
        final t = (e['track']?['title']) as String?;
        setState(() {
          if (t != null && t.isNotEmpty) {
            _title = t;
            // Keep the global session title in sync so the music-panel console
            // (which mirrors the live track) updates on the listener too.
            activeLiveSession?.title = t;
          }
          _lostConnection = false; // stream is flowing again after a reconnect
        });
        break;
      case 'reaction':
        final fromId = (e['from_id'] as num?)?.toInt();
        final gifUrl = (e['gif'] ?? '').toString();
        if (gifUrl.isNotEmpty) {
          _logGif(gifUrl, fromId);
        } else {
          final em = (e['emoji'] ?? '❤').toString();
          _spawnReaction(em, fromId: fromId);
        }
        break;
      case 'comment':
        final txt = (e['text'] ?? '').toString();
        final cFrom = (e['from_id'] as num?)?.toInt();
        if (txt.trim().isNotEmpty) _logComment(txt, cFrom);
        break;
      case 'song_request':
        if (_isHost) _onSongRequest(e);
        break;
      case 'song_share':
        if (!_isHost) _onSongShare(e);
        break;
      case 'session_roster':
        final data = (e['data'] as Map?) ?? const {};
        final people = (data['people'] as List?) ?? const [];
        _setRoster(people, (data['waiting'] as List?) ?? const []);
        break;
      case 'play':
      case 'pause':
        if (e['type'] == 'pause' && e['call'] == true) {
          // Paused for a call: not anyone's button — the call line stands.
          setState(() {
            _pausedBy = null;
            _showReasons = false;
          });
          break;
        }
        if (e['type'] == 'play' && e['after_call'] == true) {
          setState(() {
            _onCallIds.clear();
            _status = '▶ Back together';
            _pausedBy = null;
          });
          break;
        }
        _onPlayPauseBy(e['type'] == 'play', (e['by'] as num?)?.toInt());
        break;
      case 'countdown':
        _afterCall = e['after_call'] == true;
        _startCountdown((e['secs'] as num?)?.toInt() ?? 3);
        break;
      case 'on_call':
        _onCallNote((e['by'] as num?)?.toInt(), e['on'] == true);
        break;
      case 'pause_reason':
        _onPauseReason((e['by'] as num?)?.toInt(), '${e['reason']}');
        break;
      case 'ready_nudge':
        _onReadyNudge((e['by'] as num?)?.toInt(), (e['to'] as num?)?.toInt());
        break;
    }
  }

  /// A listener's play / pause: pausing asks the host (for everyone); play
  /// while the music is already going just brings ME back in.
  void _listenerPlayPause(bool playing) {
    if (playing) {
      _c.requestControl('pause');
    } else if (!_c.resumeLocal()) {
      _c.requestControl('play');
    }
  }

  // ── Calls ────────────────────────────────────────────────────────────────
  final Set<int> _onCallIds = {}; // who's on a call right now (📞 badge)
  bool _afterCall = false; // this countdown is a "welcome back"

  bool _isHostId(int? id) {
    if (id == null) return false;
    if (_isHost) return id == widget.myUserId;
    final i = _participants.indexWhere((x) => x.id == id);
    return i != -1 ? _participants[i].isHost : !widget.isRoom;
  }

  void _onCallNote(int? by, bool on) {
    if (!mounted || by == null) return;
    final me = by == widget.myUserId;
    final who = _nameOfId(by);
    final host = _isHostId(by);
    setState(() {
      on ? _onCallIds.add(by) : _onCallIds.remove(by);
      if (on) {
        // The host's music waits for everyone; in a 1:1 a listener's call
        // pauses for both; in a room only they step out.
        if (host) {
          _status = me
              ? '📞 You’re on a call — the music will wait'
              : '📞 $who is on a call — the music will wait';
        } else if (!widget.isRoom) {
          _status = me
              ? '📞 You’re on a call — paused for you both'
              : '📞 $who is on a call — paused for you both';
        }
        _showReasons = false;
      }
    });
    _flashNudge(
        by,
        on ? Icons.call_rounded : Icons.headphones_rounded,
        on
            ? (me
                ? 'You’re on a call'
                : widget.isRoom && !host
                    ? '$who stepped out for a call'
                    : '$who is on a call')
            : (me ? 'You’re back' : '$who is back'));
  }

  // ── Pauses, the human way ────────────────────────────────────────────────
  int? _pausedBy; // who paused (null: playing / unknown)
  String? _pauseReason; // 'brb' | 'call' | 'love'
  bool _showReasons = false; // I just paused → the three chips
  Timer? _reasonsTimer;
  bool _offerLater = false; // paused 10+ min → "pick it up later"
  Timer? _laterTimer;
  int? _countdown; // 3 · 2 · 1 before the music drops
  Timer? _countTimer;
  DateTime? _nudgedAt;

  String _nameOfId(int? id) {
    if (id == null) return 'Someone';
    if (id == widget.myUserId) return 'You';
    final i = _participants.indexWhere((x) => x.id == id);
    return i != -1 ? _participants[i].name : widget.peerName;
  }

  String _pauseLine() {
    final who = _nameOfId(_pausedBy);
    final r = pauseReasons[_pauseReason];
    return '⏸ $who paused${r == null ? ' the song' : ' · $r'}';
  }

  void _startCountdown(int secs) {
    if (!mounted) return;
    _countTimer?.cancel();
    Haptics.selectionClick();
    setState(() {
      _countdown = secs;
      _showReasons = false;
      _offerLater = false;
    });
    _countTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      final n = (_countdown ?? 1) - 1;
      setState(() => _countdown = n <= 0 ? null : n);
      if (n <= 0) {
        t.cancel();
        Haptics.lightImpact();
      } else {
        Haptics.selectionClick();
      }
    });
  }

  void _sendPauseReason(String key) {
    Haptics.selectionClick();
    _c.sendNote('pause_reason', {'reason': key});
    _onPauseReason(widget.myUserId, key);
  }

  void _onPauseReason(int? by, String key) {
    if (!mounted || !pauseReasons.containsKey(key)) return;
    if (_pausedBy != null && by != _pausedBy) return; // not this pause
    setState(() {
      _pauseReason = key;
      _showReasons = false;
      _status = _pauseLine();
    });
    _flashNudge(by, Icons.pause_rounded,
        '${_nameOfId(by)} paused · ${pauseReasons[key]}');
  }

  void _sendReadyNudge() {
    final to = _pausedBy;
    if (to == null) return;
    final now = DateTime.now();
    if (_nudgedAt != null &&
        now.difference(_nudgedAt!) < const Duration(seconds: 30)) {
      _snack('They know — give them a moment 💞');
      return;
    }
    _nudgedAt = now;
    Haptics.lightImpact();
    _c.sendNote('ready_nudge', {'to': to});
    _onReadyNudge(widget.myUserId, to);
  }

  void _onReadyNudge(int? by, int? to) {
    if (!mounted) return;
    final mine = by == widget.myUserId;
    if (to == widget.myUserId && !mine) {
      Haptics.mediumImpact();
      _snack('💞 ${_nameOfId(by)} is ready when you are');
      return; // the toast says it
    }
    _flashNudge(
        by,
        Icons.favorite_rounded,
        mine
            ? 'You’re ready when ${_nameOfId(to)} is'
            : '${_nameOfId(by)} is ready when ${_nameOfId(to)} is');
  }

  /// Paused a long while → save the spot as a note in our chat.
  Future<void> _saveOurSpot() async {
    final peer = _isHost ? widget.receiverId : _c.hostUserId;
    if (peer == null) return;
    final ms = _c.livePosition.inMilliseconds;
    final at = '${ms ~/ 60000}:${((ms ~/ 1000) % 60).toString().padLeft(2, '0')}';
    final sent = await ApiService().sendMessage(peer,
        '⏸ We paused “$_title” at $at — let’s pick it up later together 🎧');
    if (!mounted) return;
    setState(() => _offerLater = false);
    _snack(sent != null
        ? 'Saved in your chat — pick it up whenever you’re both ready 💞'
        : 'Couldn’t save it — try again',
        type: sent != null ? ToastType.success : ToastType.error);
  }

  // Who paused / resumed — so a pause reads as a person, never as the
  // network freezing ("⏸ Juma paused the song").
  Timer? _byTimer;

  // Who paused / resumed: a short line under the player (with their face)
  // instead of auto text in the room's chat — the thread stays for people.
  ({String text, String? avatar, String name, IconData icon})? _nudge;
  Timer? _nudgeTimer;

  void _flashNudge(int? by, IconData icon, String text) {
    if (!mounted || by == null) return;
    _nudgeTimer?.cancel();
    setState(() => _nudge = (
          text: text,
          avatar: _avatarFor(by),
          name: _nameOfId(by),
          icon: icon,
        ));
    _nudgeTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _nudge = null);
    });
  }

  Widget _nudgeLine(ColorScheme scheme, Color accent) {
    final n = _nudge;
    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        child: n == null
            ? const SizedBox(width: double.infinity, key: ValueKey('none'))
            : Padding(
                key: ValueKey(n),
                padding: const EdgeInsets.only(top: 8),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(4, 4, 12, 4),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: accent.withValues(alpha: 0.25)),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    PersonAvatar(name: n.name, avatar: n.avatar, radius: 10),
                    const SizedBox(width: 6),
                    Icon(n.icon, size: 15, color: accent),
                    const SizedBox(width: 3),
                    Flexible(
                      child: Text(n.text,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurface)),
                    ),
                  ]),
                ),
              ),
      ),
    );
  }
  void _onPlayPauseBy(bool playing, int? by) {
    if (!mounted) return;
    final me = by != null && by == widget.myUserId;
    String? who;
    if (by != null && !me) {
      final i = _participants.indexWhere((x) => x.id == by);
      who = i != -1 ? _participants[i].name : widget.peerName;
    }
    _reasonsTimer?.cancel();
    _laterTimer?.cancel();
    _pausedBy = playing ? null : by;
    _pauseReason = null;
    _showReasons = !playing && me;
    _offerLater = false;
    if (_showReasons) {
      _reasonsTimer = Timer(const Duration(seconds: 12), () {
        if (mounted) setState(() => _showReasons = false);
      });
    }
    if (!playing && by != null && !(widget.isRoom)) {
      _laterTimer = Timer(const Duration(minutes: 10), () {
        if (mounted && _pausedBy != null) setState(() => _offerLater = true);
      });
    }
    // The status keeps the state (who paused stays named while it's
    // paused); the moment itself is a short line under the player — not
    // auto text in the room's chat.
    final line = by == null || playing
        ? (playing ? 'Playing' : 'Paused')
        : _pauseLine();
    setState(() => _status = line);
    if (by != null) {
      _flashNudge(
          by,
          playing ? Icons.play_arrow_rounded : Icons.pause_rounded,
          me
              ? (playing ? 'You resumed' : 'You paused')
              : '$who ${playing ? 'resumed' : 'paused'}');
    }
    // A resume settles back to "Playing"; a pause stays named until the
    // music moves again (that's when it matters most).
    _byTimer?.cancel();
    if (playing) {
      _byTimer = Timer(const Duration(seconds: 4), () {
        if (mounted && _status == line) setState(() => _status = 'Playing');
      });
    }
  }

  void _onEnded(String reason) {
    if (!mounted || _leaving) return;
    // A transport drop (not an explicit host end) → keep the session alive and
    // reconnect instead of closing it. The host's local playback keeps going,
    // so we auto-reconnect it silently; a listener stopped hearing audio, so we
    // surface a "Connection lost" state with a Reconnect button.
    if (reason == 'disconnected') {
      // A transport drop (not an explicit end). Both roles auto-attempt a
      // reconnect first — the host's local playback never stopped and the
      // server keeps the session alive through the grace window, so a brief
      // blip self-heals without the user doing anything. _reconnect() falls
      // back to a manual Reconnect button only if the attempt fails.
      setState(() {
        _ready = false;
        _status = 'Reconnecting…';
        if (!_isHost) _lostConnection = false;
      });
      _reconnect();
      return;
    }
    if (reason == 'room_full') {
      _snack('This room is full — the host’s plan sets how many can join');
      _dismiss();
      return;
    }
    if (reason == 'session_gone') {
      // The session no longer exists (the host ended it, or it was reaped after
      // a long outage). Reconnecting to the same id would loop forever, so end
      // cleanly here — the host can start a fresh room.
      _snack(_isHost
          ? 'Your session ended'
          : '${widget.peerName}\'s session has ended');
      _dismiss();
      return;
    }
    final msg = reason == 'host_left' || reason == 'host_ended'
        ? '${widget.peerName} ended the session'
        : 'Session ended';
    _snack(msg);
    _dismiss();
  }

  bool _reconnecting = false;

  /// Re-establish the room after a drop. Keeps trying on its own for about
  /// 1½ minutes (a phone switching Wi-Fi ↔ data, a lift, a tunnel) — each
  /// attempt bounded so a dead network can never leave the screen stuck on
  /// "Reconnecting…" — and only then offers the manual button. The server
  /// keeps the room open meanwhile, and on a listener's return the host
  /// re-streams (or the listener plays its cached copy) from where they are.
  Future<void> _reconnect() async {
    if (_reconnecting) return;
    _reconnecting = true;
    const waits = [
      Duration.zero,
      Duration(seconds: 2),
      Duration(seconds: 5),
      Duration(seconds: 8),
      Duration(seconds: 12),
      Duration(seconds: 15),
      Duration(seconds: 20),
      Duration(seconds: 25),
    ];
    try {
      for (var i = 0; i < waits.length; i++) {
        if (!mounted || _leaving) return;
        if (waits[i] > Duration.zero) await Future.delayed(waits[i]);
        if (!mounted || _leaving) return;
        if (await _reconnectOnce(last: i == waits.length - 1)) return;
      }
    } finally {
      _reconnecting = false;
    }
  }

  Future<bool> _reconnectOnce({required bool last}) async {
    setState(() {
      _lostConnection = false;
      _ready = false;
      _status = 'Reconnecting…';
    });
    try {
      if (_isHost) {
        // Host keeps its local player/queue; just re-establish the pipe. The
        // server re-drives the re-stream to the listener via `peer_joined`.
        await _c
            .reconnectAsHost(
              myUserId: widget.myUserId,
              token: widget.token,
            )
            .timeout(const Duration(seconds: 25));
      } else {
        await _c.reconnectAsListener(
          // Prefer the controller's live session id so reconnect still works
          // after the popup was minimised and reopened (widget.sessionId is
          // null on a resumed screen).
          sessionId: _c.sessionId ?? widget.sessionId ?? '',
          myUserId: widget.myUserId,
          token: widget.token,
        ).timeout(const Duration(seconds: 25));
      }
      if (mounted) {
        setState(() {
          _ready = true;
          _status = _isHost
              ? 'Reconnected — resuming with ${widget.peerName}…'
              : 'Rejoining ${widget.peerName}…';
        });
      }
      return true;
    } catch (_) {
      if (mounted) {
        setState(() {
          // Between automatic tries keep saying "Reconnecting…"; only the last
          // failure hands over to the manual button.
          if (last) {
            _lostConnection = true;
            _status = 'Couldn’t reconnect — try again';
          }
        });
        // Out of automatic tries: was it this device's internet? Say so,
        // with the same advice as before starting a session.
        if (last) {
          NetCheck.listenTogether(host: _isHost, force: true).then((v) {
            if (!mounted || v.ok) return;
            showToast(context, 'Your internet is too weak to keep listening',
                type: ToastType.error,
                detail: 'Move to a stronger Wi-Fi or mobile signal, then tap '
                    'Reconnect.',
                duration: const Duration(seconds: 6));
          });
        }
      }
      return false;
    }
  }

  // Float a reaction locally. [mine] also sends it to the partner over the WS.
  void _spawnReaction(String emoji, {bool mine = false, int? fromId}) {
    if (!mounted) return;
    if (mine) _c.sendReaction(emoji);
    final id = _floatSeq++;
    final dx = 0.12 + _rand.nextDouble() * 0.76;
    _reactionCount++;
    // At most 24 rising at once: a storm of hearts still shows as a storm,
    // without hundreds of animations at the same time (the feed and the
    // count still take every one).
    if (_floats.length < 24) {
      _floats.add(_FloatReaction(id, emoji, dx));
      _floatsRev.value++;
    }
    _stageCheer.value++; // the crowd throws its hands up
    _logReaction(emoji, mine ? widget.myUserId : fromId, mine: mine);
  }

  void _setRoster(List people, [List waiting = const []]) {
    _Participant toP(Map p) => _Participant(
          id: (p['id'] as num?)?.toInt() ?? 0,
          // As I saved them in my phone book, else their registered name.
          name: ContactNames.instance.displayName(
              of: p, registered: (p['username'] ?? 'Someone').toString()),
          avatar: (p['avatar_url'] as String?),
          isHost: p['is_host'] == true,
        );
    final list = <_Participant>[
      for (final p in people)
        if (p is Map) toP(p),
    ];
    final notYet = <_Participant>[
      for (final p in waiting)
        if (p is Map) toP(p),
    ];
    if (!mounted) return;
    setState(() {
      _waiting
        ..clear()
        ..addAll(notYet);
      // Carry each person's last reaction across a roster refresh.
      final prev = {for (final x in _participants) x.id: x.lastReaction};
      for (final x in list) {
        x.lastReaction = prev[x.id];
      }
      _participants
        ..clear()
        ..addAll(list);
    });
    // The other person's photo, for Duet on the music player too.
    for (final x in list) {
      if (x.id != widget.myUserId) {
        activeLiveSession?.peerAvatar = x.avatar;
        break;
      }
    }
  }

  // Resolve a participant's avatar url by id (null if unknown / no photo).
  String? _avatarFor(int? id) {
    if (id == null) return null;
    final i = _participants.indexWhere((x) => x.id == id);
    return i == -1 ? null : _participants[i].avatar;
  }

  void _logReaction(String emoji, int? fromId, {bool mine = false}) {
    if (!mounted) return;
    final id = mine ? widget.myUserId : fromId;
    String name;
    final i = _participants.indexWhere((x) => x.id == id);
    name = mine ? 'You' : (i == -1 ? 'Someone' : _participants[i].name);
    // Their chip shows their latest reaction: repaint the people only when
    // it actually changes (the same heart again needs nothing).
    if (i != -1 && _participants[i].lastReaction != emoji) {
      setState(() => _participants[i].lastReaction = emoji);
    }
    _reactionFeed.insert(
        0,
        _ReactionLog(name, emoji, DateTime.now(),
            mine: mine, avatar: _avatarFor(id)));
    if (_reactionFeed.length > 80) _reactionFeed.removeLast();
    _feedRev.value++;
  }

  // A GIF/sticker reaction in the feed (shown bigger, no bubble).
  void _logGif(String url, int? fromId, {bool mine = false}) {
    if (!mounted) return;
    final id = mine ? widget.myUserId : fromId;
    final i = _participants.indexWhere((x) => x.id == id);
    final name = mine ? 'You' : (i == -1 ? 'Someone' : _participants[i].name);
    _reactionFeed.insert(
        0,
        _ReactionLog(name, '', DateTime.now(),
            gif: url, mine: mine, avatar: _avatarFor(id)));
    if (_reactionFeed.length > 80) _reactionFeed.removeLast();
    _feedRev.value++;
  }

  void _sendGifReaction(String url) {
    if (url.isEmpty) return;
    _c.sendGifReaction(url);
    _logGif(url, widget.myUserId, mine: true);
  }

  // A typed chat line in the reactions column. [fromId] == my id (or mine)
  // resolves to "You"; otherwise it's looked up in the roster.
  void _logComment(String text, int? fromId, {bool mine = false}) {
    if (!mounted) return;
    String name;
    if (mine || fromId == widget.myUserId) {
      name = 'You';
      mine = true;
    } else {
      final i =
          fromId == null ? -1 : _participants.indexWhere((x) => x.id == fromId);
      name = i == -1 ? 'Someone' : _participants[i].name;
    }
    _reactionFeed.insert(
        0,
        _ReactionLog(name, '', DateTime.now(),
            text: text, mine: mine, avatar: _avatarFor(mine ? widget.myUserId : fromId)));
    if (_reactionFeed.length > 80) _reactionFeed.removeLast();
    _feedRev.value++;
  }

  // Emoji button → pick one and insert it into the composer at the cursor.
  Future<void> _insertEmoji() async {
    final em = await pickDiaryReaction(
        context, Theme.of(context).colorScheme.primary);
    if (em == null || em.isEmpty || !mounted) return;
    final sel = _commentCtrl.selection;
    final text = _commentCtrl.text;
    final start = sel.start < 0 ? text.length : sel.start;
    final end = sel.end < 0 ? text.length : sel.end;
    _commentCtrl.text = text.replaceRange(start, end, em);
    _commentCtrl.selection =
        TextSelection.collapsed(offset: start + em.length);
    _commentFocus.requestFocus();
  }

  // GIF button → open the GIPHY picker and send the chosen GIF as a reaction.
  Future<void> _pickGif() async {
    await showAdaptiveSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (ctx) => SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.6,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: GifPicker(
            onSelected: (GifResult g) {
              Navigator.of(ctx).pop();
              _sendGifReaction(g.fullUrl);
            },
          ),
        ),
      ),
    );
  }

  // Send whatever is in the composer as a chat line, and echo it locally.
  /// DJ → room: a warm thank-you for a song a guest dropped in (posted in
  /// Chat & reactions, with a floating heart).
  void _thankContributor(LiveTrack t) {
    final who = t.contributor;
    if (who == null) return;
    final line = '💛 Thanks $who for “${t.title}”';
    _c.sendComment(line);
    _logComment(line, widget.myUserId, mine: true);
    _spawnReaction('💛', mine: true);
  }

  void _sendComment() {
    final t = _commentCtrl.text.trim();
    if (t.isEmpty) return;
    _c.sendComment(t);
    _commentCtrl.clear();
    _logComment(t, widget.myUserId, mine: true);
    // Keep the keyboard up for a back-and-forth, like a group chat.
    _commentFocus.requestFocus();
  }

  void _removeFloat(int id) {
    if (!mounted) return;
    _floats.removeWhere((f) => f.id == id);
    _floatsRev.value++;
  }

  // Build the warm one-line summary shown in the save prompt and on the card.
  String _listenSummary(List<String> titles) {
    final n = titles.length;
    final songs = n == 1 ? '1 song' : '$n songs';
    final r = _reactionCount;
    return r > 0
        ? 'Listened together · $songs · $r reaction${r == 1 ? '' : 's'}'
        : 'Listened together · $songs';
  }

  // Host 1:1: offer to keep this session as a dated moment on the wall. The
  // saved memory mirrors to both partners (pair bond), so the listener sees it
  // too. Songs are listed by title + the live-reaction tally; no audio/refs are
  // stored (the set streamed local files).
  Future<void> _maybeOfferSave() async {
    _saveOffered = true;
    // 1:1 → that partner (resolved server-side). Room → null, resolved to a
    // picked bond after the user confirms.
    final partnerId = widget.receiverId;
    final titles = <String>[];
    for (final t in _c.queue) {
      final tt = t.title.trim();
      if (tt.isNotEmpty && !titles.contains(tt)) titles.add(tt);
    }
    if (titles.isEmpty) return;
    final summary = _listenSummary(titles);
    final save = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final sc = Theme.of(ctx).colorScheme;
        return AlertDialog(
          title: const Text('Save this listen?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(summary,
                  style: TextStyle(
                      fontWeight: FontWeight.w600, color: sc.onSurface)),
              const SizedBox(height: 8),
              Text(
                  'Keep it as a memory on your Our Space wall — you can react and write about it later.',
                  style: TextStyle(fontSize: 12.5, color: sc.onSurfaceVariant)),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Not now')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Save to Our Space')),
          ],
        );
      },
    );
    if (save != true || !mounted) return;
    final mins = DateTime.now().difference(_sessionStart).inMinutes;
    final ref = jsonEncode({
      'songs': titles,
      'reactions': _reactionCount,
      'minutes': mins,
    });
    Map<String, dynamic>? res;
    if (partnerId != null) {
      // 1:1 set → that partner's bond space (resolved server-side).
      res = await ApiService()
          .saveListenMoment(partnerId, caption: summary, ref: ref);
    } else {
      // Live Room set → a bond the host picks (rooms have no single partner).
      final spaceId = await _pickSaveSpace();
      if (spaceId == null || !mounted) return;
      res = await ApiService()
          .addMoment(spaceId, kind: 'listen', caption: summary, ref: ref);
    }
    if (!mounted) return;
    _snack(res != null
        ? 'Saved to Our Space 💞'
        : 'Could not save this listen');
  }

  // Pick which bond to keep a Live Room set in: straight to the only one, a
  // chooser when there are several, or null when the host has no bonds.
  Future<int?> _pickSaveSpace() async {
    final spaces = _hostSpaces;
    if (spaces.isEmpty) {
      _snack('Bond in Our Space first to keep a set together.');
      return null;
    }
    if (spaces.length == 1) {
      return (spaces.first['id'] as num?)?.toInt();
    }
    return showAdaptiveSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (bctx) {
        final sc = Theme.of(bctx).colorScheme;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 2, 20, 8),
                child: Text('Save to\u2026',
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: sc.onSurface)),
              ),
              for (final sp in spaces)
                ListTile(
                  leading: CircleAvatar(
                    radius: 20,
                    backgroundColor: sc.primaryContainer,
                    child: Icon(Icons.favorite_rounded,
                        size: 18, color: sc.primary),
                  ),
                  title: Text(_spaceTitle(sp)),
                  onTap: () =>
                      Navigator.pop(bctx, (sp['id'] as num?)?.toInt()),
                ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  String _spaceTitle(Map<String, dynamic> sp) {
    final name = (sp['name'] ?? '').toString().trim();
    return name.isEmpty ? 'Our Space' : name;
  }

  Future<void> _prefetchHostSpaces() async {
    try {
      final sp = await ApiService().listSpaces();
      if (mounted) setState(() => _hostSpaces = sp);
    } catch (_) {/* no bonds / offline — room save just won't be offered */}
  }

  // The full-width floating layer (rising emoji) laid over the session sheet.
  Widget _floatingLayer() {
    return Positioned.fill(
      child: IgnorePointer(
        child: ClipRect(
          // Only the rising emoji repaint as they come and go.
          child: ValueListenableBuilder<int>(
            valueListenable: _floatsRev,
            builder: (context, rev, child) => Stack(
            children: [
              for (final f in _floats)
                Positioned.fill(
                  child: _RisingEmoji(
                    key: ValueKey(f.id),
                    emoji: f.emoji,
                    dx: f.dx,
                    onDone: () => _removeFloat(f.id),
                  ),
                ),
            ],
          ),
          ),
        ),
      ),
    );
  }

  // A compact quick-reaction bar — tap to float a lighter that your partner
  // sees live too.
  Widget _reactionBar(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(Radii.xxl),
          border: Border.all(color: scheme.outlineVariant.withAlpha(55)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (final em in _quickReactions)
              _ReactionButton(
                emoji: em,
                onTap: () => _spawnReaction(em, mine: true),
                scheme: scheme,
              ),
            // A slim divider, then "More" → the full emoji keyboard.
            Container(
              width: 1,
              height: 20,
              color: scheme.outlineVariant.withAlpha(70),
            ),
            GestureDetector(
              onTap: _pickMoreReaction,
              child: Container(
                width: 32,
                height: 32,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.add_reaction_outlined,
                    size: 17, color: accentInk(scheme)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickMoreReaction() async {
    final em = await pickDiaryReaction(context, Theme.of(context).colorScheme.primary);
    if (em != null && em.isNotEmpty) _spawnReaction(em, mine: true);
  }

  // ── Ask the host for the song playing now ───────────────────────────────
  // Where the song playing now stands (per song, for the whole session —
  // kept on the controller): null · asked · later · yes · kept · thanked.
  String? get _askState {
    final h = _c.currentHash;
    return (h == null || h.isEmpty) ? null : _c.songAsks[h];
  }

  void _askForSong() {
    final title = _title;
    final h = _c.currentHash;
    if (!_c.requestSongFile()) {
      _snack('The song isn’t ready yet — try in a moment');
      return;
    }
    setState(() {});
    _snack('Asked the host for “$title” 🎵');
    // No answer in a while → let them ask again.
    Future<void>.delayed(const Duration(seconds: 60), () {
      if (h != null && _c.songAsks[h] == 'asked') {
        _c.songAsks.remove(h);
        if (mounted) setState(() {});
      }
    });
  }

  /// The one action under the controls, by where this song stands.
  void _onSongAction() {
    final h = _c.currentHash;
    switch (_askState) {
      case 'yes':
        final e = h == null ? null : _c.songYes[h];
        if (e != null) _onSongShare(e);
      case 'kept':
        // Aluta: a song given is a little gift — say thanks in the room.
        final line = '💞 Thank you ${widget.peerName} for “$_title”';
        _c.sendComment(line);
        _logComment(line, widget.myUserId, mine: true);
        _spawnReaction('💞', mine: true);
        if (h != null) _c.songAsks[h] = 'thanked';
        setState(() {});
      case 'asked':
      case 'thanked':
        break;
      default:
        _askForSong();
    }
  }

  /// HOST: a listener asked for the song — the host decides.
  Future<void> _onSongRequest(Map<String, dynamic> e) async {
    final from = (e['from_id'] as num?)?.toInt();
    final hash = (e['hash'] ?? '').toString();
    final title = (e['title'] ?? 'this song').toString();
    if (from == null || hash.isEmpty || !mounted) return;
    final i = _participants.indexWhere((x) => x.id == from);
    final who = i == -1 ? 'A listener' : _participants[i].name;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.music_note_rounded),
        title: Text('$who loved this song'),
        content: Text('Send them “$title” to keep?\n'
            'It goes only to them, over this session.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Not now')),
          FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.send_rounded, size: 18),
              label: const Text('Send it')),
        ],
      ),
    );
    _c.answerSongRequest(from, hash, title, ok == true);
    if (ok == true) _snack('Sending “$title” to $who 🎵');
  }

  /// LISTENER: the host answered.
  Future<void> _onSongShare(Map<String, dynamic> e) async {
    final title = (e['title'] ?? 'the song').toString();
    final hash = (e['hash'] ?? '').toString();
    if (mounted) setState(() {}); // the controller already noted the answer
    if (e['ok'] != true) {
      _snack('The host said not now for “$title”');
      return;
    }
    // One save at a time (the answer arriving + a tap on "Save it").
    if (_songSaving.contains(hash)) return;
    setState(() => _songSaving.add(hash));
    try {
      await _keepSong(hash, title);
    } finally {
      _songSaving.remove(hash);
      if (mounted) setState(() {});
    }
  }

  // Songs being fetched / saved right now (by hash) → "Saving…".
  final Set<String> _songSaving = {};

  Future<void> _keepSong(String hash, String title) async {
    _snack('Getting “$title”…');
    final bytes = await _c.takeSharedSong(hash);
    if (!mounted) return;
    if (bytes == null || bytes.isEmpty) {
      // Still a yes — "Save it" tries again.
      _snack('Couldn’t get the song — try again', type: ToastType.error);
      return;
    }
    final mime = _c.songMime[hash] ?? _c.currentMime;
    final ext = mime.contains('mp4') || mime.contains('m4a')
        ? 'm4a'
        : mime.contains('aac')
            ? 'aac'
            : mime.contains('ogg')
                ? 'ogg'
                : mime.contains('flac')
                    ? 'flac'
                    : mime.contains('wav')
                        ? 'wav'
                        : 'mp3';
    final safe = title.replaceAll(RegExp(r'[\\/:*?"<>|]+'), '_').trim();
    try {
      final saved = await FilePicker.saveFile(
        dialogTitle: 'Save the song',
        fileName: '${safe.isEmpty ? 'song' : safe}.$ext',
        bytes: bytes,
      );
      if (!mounted) return;
      if (saved != null || kIsWeb) {
        _c.songAsks[hash] = 'kept';
        _c.songYes.remove(hash);
        setState(() {});
        _snack('Saved “$title” 🎶', type: ToastType.success);
      }
      // Cancelled the save → it stays a yes: "Save it" asks again.
    } catch (_) {
      _snack('Couldn’t save the song', type: ToastType.error);
    }
  }

  void _snack(String m, {ToastType type = ToastType.info}) {
    if (!mounted) return;
    // Use the overlay toast (inserted on top of the overlay) rather than a
    // ScaffoldMessenger SnackBar — the SnackBar anchors to the root Scaffold
    // and renders BEHIND this session dialog (an unstyled black bar peeking
    // out from under the card). The overlay pill shows above the card.
    showToast(context, m, type: type);
  }

  Future<void> _leaveOrEnd() async {
    // Host: offer to keep the set as a memory before closing — a 1:1 set saves
    // to that partner's space; a Live Room set saves to a bond the host picks
    // (only offered when they actually have one).
    if (_isHost &&
        !_saveOffered &&
        _c.queue.isNotEmpty &&
        (widget.receiverId != null || _hostSpaces.isNotEmpty)) {
      await _maybeOfferSave();
      if (!mounted) return;
    }
    // Close immediately so a slow network call can never trap the user in the
    // popup. Teardown of the controller happens in this State's dispose();
    // for the host we also best-effort tell the server the session is over.
    _leaving = true;
    if (_isHost) {
      _dismiss();
      unawaited(_c.endSession(widget.token));
    } else {
      // Tell the host we're leaving on purpose BEFORE the socket closes, so
      // they see "left the session" rather than "lost connection".
      _c.notifyLeaving();
      _dismiss();
    }
  }

  @override
  void dispose() {
    _feedRev.dispose();
    _floatsRev.dispose();
    _progSub?.cancel();
    _liveProgress.dispose();
    _queueCtrl.dispose();
    _queueGlow.dispose();
    _awayTimer?.cancel();
    _discSpinMade?.dispose(); // never made → nothing to stop
    _byTimer?.cancel();
    _nudgeTimer?.cancel();
    _reasonsTimer?.cancel();
    _laterTimer?.cancel();
    _countTimer?.cancel();
    _stagePlaying.dispose();
    _stageCheer.dispose();
    _commentCtrl.dispose();
    _commentFocus.dispose();
    // If we're just minimising, leave the session (controller, notifier,
    // activeLiveSession) fully intact — only detach this screen.
    if (!_minimizing) {
      // Deferred for the same reason as start(): dispose runs while the tree
      // is being rebuilt, when providers must not be modified.
      Future.microtask(
          () => providerContainer.read(liveSessionProvider.notifier).stop());
      activeLiveSession = null;
      _c.dispose();
    }
    super.dispose();
  }

  // Shared Harmony: the host's / caller's Together plan dresses this
  // screen in Harmony for me too (this screen only).
  @override
  Widget build(BuildContext context) => SharedHarmony(
        ownerId: _isHost ? null : _c.hostUserId,
        ownerName: widget.peerName,
        child: _buildScreen(context),
      );

  Widget _buildScreen(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // Full-page Listen Together hub (was a bottom sheet). Back/▾ minimises
    // (keeps the session streaming); the ✕ ends/leaves.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (activeLiveSession != null) {
          _minimize();
        } else {
          _leaveOrEnd();
        }
      },
      child: Scaffold(
        backgroundColor: scheme.surface,
        appBar: AppBar(
          backgroundColor: scheme.surfaceContainerHighest,
          elevation: 0,
          leading: IconButton(
            tooltip: 'Minimize — keep listening while you chat',
            icon: const Icon(Icons.keyboard_arrow_down_rounded),
            onPressed: activeLiveSession != null ? _minimize : _leaveOrEnd,
          ),
          titleSpacing: 0,
          title: Row(
            children: [
              Icon(Icons.headphones_rounded, color: accentInk(scheme), size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_isHost ? 'Listen Together · DJ' : 'Listen Together',
                        style: theme.textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.bold)),
                    Text(
                      _isHost
                          ? 'Sharing with ${widget.peerName}'
                          : 'Hosted by ${widget.peerName}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: theme.hintColor),
                    ),
                  ],
                ),
              ),
            ],
          ),
          actions: [
            IconButton(
              tooltip: _isHost ? 'End session' : 'Leave',
              icon: const Icon(Icons.close_rounded),
              onPressed: _leaveOrEnd,
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: Stack(
            children: [
              LayoutBuilder(
                builder: (ctx, c) {
                  // Wide (desktop/window): three columns — people + reactions
                  // on the left, the player in the middle, the queue on the
                  // right — with the transport controls as a bottom bar.
                  // Narrow (phone): the player on top, then [Queue · People]
                  // tabs. Reactions float over everything in both.
                  return c.maxWidth >= 760
                      ? _wideLayout(theme, scheme)
                      : _narrowLayout(theme, scheme);
                },
              ),
              _floatingLayer(),
            ],
          ),
        ),
      ),
    );
  }

  // ── Wide (desktop) three-column layout ──────────────────────────────────────
  Widget _wideLayout(ThemeData theme, ColorScheme scheme) {
    final div = VerticalDivider(
        width: 1, color: scheme.outlineVariant.withAlpha(90));
    return Stack(
      children: [
        // The concert backdrop behind the centre stage: crowd at the bottom
        // (the controls card stands in front of it), beams + lights above.
        Positioned(
          left: 301,
          right: 341,
          top: 0,
          bottom: 0,
          child: ConcertStage(
            playing: _stagePlaying,
            cheer: _stageCheer,
            accent: scheme.primary,
            isDark: theme.brightness == Brightness.dark,
            groundInset: 70,
          ),
        ),
        // When the centre is wide enough for the controls console, the console
        // sits under the CENTRE only, so the chat column (left) and the queue
        // (right) run all the way down — more room for the conversation. On a
        // narrower window it keeps spanning the bottom as before.
        LayoutBuilder(builder: (context, box) {
          final centreW = box.maxWidth - 300 - 340 - 2;
          if (centreW >= 500) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: 300, child: _peoplePanel(scheme)),
                div,
                Expanded(
                  child: Column(
                    children: [
                      Expanded(child: _centerPlayer(theme, scheme)),
                      _bottomControlsBar(scheme),
                    ],
                  ),
                ),
                div,
                SizedBox(width: 340, child: _queueSection(scheme)),
              ],
            );
          }
          return Column(
            children: [
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(width: 300, child: _peoplePanel(scheme)),
                    div,
                    Expanded(child: _centerPlayer(theme, scheme)),
                    div,
                    SizedBox(width: 340, child: _queueSection(scheme)),
                  ],
                ),
              ),
              _bottomControlsBar(scheme),
            ],
          );
        }),
      ],
    );
  }

  // ── Narrow (phone) layout: player on top, [Queue · People] tabs below ───────
  Widget _narrowLayout(ThemeData theme, ColorScheme scheme) {
    // When the keyboard is up (typing in the chat/reactions composer), the tall
    // player hero would push the composer off-screen behind the keyboard.
    // Collapse it to a slim now-playing strip so the feed + composer get the
    // room they need.
    final kbOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    return DefaultTabController(
      length: 2,
      child: Column(
        children: [
          if (kbOpen) _miniNowPlaying(scheme) else _mobilePlayerTop(theme, scheme),
          // Queue · People — the lit pill moves like a drop of water (taps
          // and swipes alike). Songs the host said yes to that I haven't
          // saved yet sit on top of Queue ("Ready to keep") — a count here
          // so they're found on a phone too.
          Builder(builder: (context) {
            final tabs = DefaultTabController.of(context);
            return ListenableBuilder(
              listenable: tabs,
              builder: (context, _) => Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                child: LiquidChoice(
                  items: [
                    LiquidChoiceItem('Queue',
                        badge: !_isHost && _c.songYes.isNotEmpty
                            ? '${_c.songYes.length}'
                            : null),
                    const LiquidChoiceItem('People'),
                  ],
                  selected: tabs.index,
                  onSelected: tabs.animateTo,
                  color: scheme.primary,
                  look: LiquidChoiceLook.tint,
                  expand: true,
                  gap: 8,
                  height: 36,
                  fontSize: 13,
                ),
              ),
            );
          }),
          Expanded(
            child: TabBarView(
              children: [
                _queueSection(scheme),
                _peoplePanel(scheme),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // A slim one-line now-playing strip for the phone layout while the keyboard
  // is open — keeps the song visible without stealing the chat's vertical room.
  Widget _miniNowPlaying(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
      decoration: BoxDecoration(
        border: Border(
            bottom: BorderSide(color: scheme.outlineVariant.withAlpha(60))),
      ),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.16),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.graphic_eq_rounded,
                size: 16, color: accentInk(scheme)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: MarqueeText(
              text: _title.isEmpty ? 'Listen Together' : _title,
              height: 18,
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface),
            ),
          ),
          const SizedBox(width: 8),
          StreamBuilder<PlayerState>(
            stream: _c.player.playerStateStream,
            builder: (context, snap) {
              final playing = _isHost
                  ? (snap.data?.playing ?? false)
                  : _c.hostPlaying;
              return IconButton(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.all(4),
                constraints: const BoxConstraints(),
                iconSize: 26,
                color: scheme.primary,
                onPressed: !_canControl
                    ? null
                    : () {
                        if (_isHost) {
                          playing
                              ? _c.player.pause()
                              : _c.resumeWithCountdown(widget.myUserId);
                        } else {
                          _listenerPlayPause(playing);
                        }
                      },
                icon: Icon(playing
                    ? Icons.pause_circle_filled_rounded
                    : Icons.play_circle_fill_rounded),
              );
            },
          ),
        ],
      ),
    );
  }

  // The player in the middle (wide) — disc + waveform only; controls live in
  // the bottom bar there.
  Widget _centerPlayer(ThemeData theme, ColorScheme scheme) {
    // A soft ambient glow behind the disc gives the centre stage a little
    // "concert" depth and balances the visual weight of the two side columns.
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: const Alignment(0, -0.42),
          radius: 0.9,
          colors: [
            scheme.primary.withValues(alpha: 0.09),
            scheme.primary.withValues(alpha: 0.0),
          ],
        ),
      ),
      child: Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 26),
              _discHero(theme, scheme, side: 158),
              const SizedBox(height: 18),
              if (_lostConnection)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                  child: _buildReconnect(scheme),
                )
              else
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                  child: _buildSeekBar(),
                ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
  }

  // The player on top (phone) — disc + waveform + controls + quick reactions.
  Widget _mobilePlayerTop(ThemeData theme, ColorScheme scheme) {
    return Stack(
      children: [
        // One shorter row of fans behind the reactions bar, lights above.
        Positioned.fill(
          child: ConcertStage(
            playing: _stagePlaying,
            cheer: _stageCheer,
            accent: scheme.primary,
            isDark: theme.brightness == Brightness.dark,
            groundInset: 6,
            compact: true,
          ),
        ),
        Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        _discHero(theme, scheme, side: 104),
        const SizedBox(height: 8),
        if (_lostConnection)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: _buildReconnect(scheme),
          )
        else ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: _buildSeekBar(),
          ),
          const SizedBox(height: 2),
          if (_isHost) _buildHostControls() else _buildListenerControls(),
          const SizedBox(height: 6),
          _reactionBar(scheme),
          const SizedBox(height: 6),
        ],
      ],
        ),
      ],
    );
  }

  // Bottom controls bar (wide): quick reactions + transport, spanning.
  Widget _bottomControlsBar(ColorScheme scheme) {
    final isDark = scheme.brightness == Brightness.dark;
    // A soft, floating console card — rounded, gently lit, lifted off the
    // surface with a diffuse shadow, and centred so it reads as one piece.
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 2, 18, 16),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color.alphaBlend(scheme.primary.withValues(alpha: 0.06),
                      scheme.surfaceContainerHigh),
                  scheme.surfaceContainerHighest,
                ],
              ),
              borderRadius: BorderRadius.circular(Radii.xxl),
              border: Border.all(
                  color: scheme.outlineVariant.withValues(alpha: 0.35)),
              boxShadow: [
                // A soft ambient lift.
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.40 : 0.12),
                  blurRadius: Depth.xl,
                  spreadRadius: -8,
                  offset: const Offset(0, 14),
                ),
                // A faint accent halo so the console feels alive, not flat.
                BoxShadow(
                  color: scheme.primary.withValues(alpha: isDark ? 0.10 : 0.06),
                  blurRadius: Depth.lg,
                  spreadRadius: -10,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 440),
                  child: _reactionBar(scheme),
                ),
                const SizedBox(height: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child:
                      _isHost ? _buildHostControls() : _buildListenerControls(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // The queue half: a fixed header + the independently-scrolling up-next list.
  Widget _queueSection(ColorScheme scheme) {
    final count = _isHost ? _c.queue.length : _c.remoteQueueTitles.length;
    final canAdd = _isHost || _c.remoteContribAllowed;
    return Stack(
      children: [
        // A record-shop wallpaper (big faint vinyl, EQ bars, a few notes) so
        // a short queue still reads as part of the room, not a white box.
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(painter: _QueueDoodlePainter(scheme.primary)),
          ),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildQueueHeader(scheme),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Flexible(
                    child: _isHost
                        ? _buildQueueList(scheme)
                        : _buildRemoteQueueList(scheme),
                  ),
                  // Short queue: invite the next song right under it.
                  if (count <= 3 && canAdd) _queueInvite(scheme, count),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// "Keep the music going" card under a short queue — one tap to add.
  Widget _queueInvite(ColorScheme scheme, int count) {
    final isDark = scheme.brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(Radii.lg),
          onTap: _isHost ? _addSongToQueue : _contributeSong,
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(Radii.lg),
              color: scheme.surface.withValues(alpha: isDark ? 0.55 : 0.75),
              border: Border.all(
                  color: scheme.primary.withValues(alpha: isDark ? 0.35 : 0.25),
                  width: 1.2),
            ),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(Radii.md),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        Color.lerp(scheme.primary, Colors.white, 0.15)!,
                        Color.lerp(scheme.primary, Colors.black, 0.15)!,
                      ],
                    ),
                  ),
                  child: const Icon(Icons.playlist_add_rounded,
                      size: 20, color: Colors.white),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                          count == 0
                              ? 'Start the queue'
                              : 'Keep the music going',
                          style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              color: scheme.onSurface)),
                      Text(
                          _isHost
                              ? 'Add the next song for the room'
                              : 'The DJ lets guests add — drop a song in',
                          maxLines: 2,
                          style: TextStyle(
                              fontSize: 11.5,
                              color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ),
                Icon(Icons.add_circle_rounded,
                    size: 22, color: accentInk(scheme)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // Left column (wide) / "People" tab (phone): a strip of who's dropped in with
  // their latest reaction, then the live reactions/chat feed.
  Widget _peoplePanel(ColorScheme scheme) {
    final people = _participants;
    return Stack(
      children: [
        // A faint music-doodle wallpaper in the theme accent, behind the feed.
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(painter: _ChatDoodlePainter(scheme.primary)),
          ),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
        // ── "In the room" header, with a hide/show toggle ──
        InkWell(
          onTap: () => setState(() => _peopleCollapsed = !_peopleCollapsed),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 6),
            child: Row(
              children: [
                Icon(Icons.group_rounded, size: 16, color: accentInk(scheme)),
                const SizedBox(width: 6),
                Text('In the room',
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: scheme.onSurface)),
                const SizedBox(width: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(Radii.md),
                  ),
                  child: Text('${people.length}',
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: accentInk(scheme))),
                ),
                const Spacer(),
                // When collapsed, a compact stack of who's here so you still
                // know the room at a glance.
                if (_peopleCollapsed && people.isNotEmpty)
                  _miniAvatarStack(scheme, people),
                const SizedBox(width: 4),
                Icon(
                  _peopleCollapsed
                      ? Icons.keyboard_arrow_down_rounded
                      : Icons.keyboard_arrow_up_rounded,
                  size: 20,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
        // ── The avatar strip (hidden when collapsed) ──
        AnimatedSize(
          duration: Motion.quick,
          curve: Curves.easeOut,
          child: _peopleCollapsed
              ? const SizedBox(width: double.infinity)
              : SizedBox(
                  height: 70,
                  child: people.isEmpty
                      ? Center(
                          child: Text('Just you so far',
                              style: TextStyle(
                                  fontSize: 12,
                                  color: scheme.onSurfaceVariant)))
                      : EdgeScrollRow(builder: (_, edgeCtrl) => ListView.separated(controller: edgeCtrl, 
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          itemCount: people.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 10),
                          itemBuilder: (_, i) => _personChip(scheme, people[i]),
                        )),
                ),
        ),
        // ── GROUP room: who hasn't joined yet (dimmed) ──
        if (_waiting.isNotEmpty && !_peopleCollapsed) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 10, 2),
            child: Row(children: [
              Icon(Icons.schedule_rounded,
                  size: 14, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Text('Not joined yet',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurfaceVariant)),
              const SizedBox(width: 6),
              Text('${_waiting.length}',
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurfaceVariant)),
            ]),
          ),
          SizedBox(
            height: 70,
            child: EdgeScrollRow(builder: (_, edgeCtrl) => ListView.separated(controller: edgeCtrl, 
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              itemCount: _waiting.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (_, i) => Opacity(
                opacity: 0.45,
                child: _personChip(scheme, _waiting[i]),
              ),
            )),
          ),
        ],
        Divider(height: 12, color: scheme.outlineVariant.withAlpha(80)),
        // ── Chat & reactions header ──
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 4),
          child: Row(
            children: [
              Icon(Icons.forum_rounded, size: 15, color: accentInk(scheme)),
              const SizedBox(width: 6),
              Text('Chat & reactions',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: scheme.onSurface)),
            ],
          ),
        ),
        // ── The live feed (newest at the bottom, like a group chat) ──
        Expanded(
          // Only this list repaints for a new line or reaction — not the
          // whole session (player, stage, people).
          child: ValueListenableBuilder<int>(
            valueListenable: _feedRev,
            builder: (context, rev, child) => _reactionFeed.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                        'Say something or tap a reaction \u{1F389}',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 12.5, color: scheme.onSurfaceVariant)),
                  ),
                )
              : ListView.builder(
                  reverse: true,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  itemCount: _reactionFeed.length,
                  itemBuilder: (_, i) {
                    final r = _reactionFeed[i];
                    // The item visually BELOW (newer) is index i-1 in this
                    // reversed list. If it's a same-sender friend comment, this
                    // one is an older continuation → hide its avatar so the run
                    // shows one avatar (on the newest bubble) and the rest
                    // indent under it.
                    final below = i > 0 ? _reactionFeed[i - 1] : null;
                    final grouped = r.isComment &&
                        !r.mine &&
                        below != null &&
                        below.isComment &&
                        !below.mine &&
                        below.name == r.name;
                    return _feedRow(scheme, r, groupedWithBelow: grouped);
                  },
                ),
          ),
        ),
            // ── The composer: type a line to everyone in the room ──
            _commentComposer(scheme),
          ],
        ),
      ],
    );
  }

  // A few overlapping initial-avatars shown in the collapsed header.
  Widget _miniAvatarStack(ColorScheme scheme, List<_Participant> people) {
    final shown = people.take(3).toList();
    return SizedBox(
      width: 20.0 + (shown.length - 1) * 13.0,
      height: 24,
      child: Stack(
        children: [
          for (var i = 0; i < shown.length; i++)
            Positioned(
              left: i * 13.0,
              child: Container(
                padding: const EdgeInsets.all(1.5),
                decoration: BoxDecoration(
                    color: scheme.surface, shape: BoxShape.circle),
                child: PersonAvatar(
                  name: shown[i].name,
                  avatar: shown[i].avatar,
                  radius: 9,
                  background: _nameColor(shown[i].name, scheme),
                  foreground: Colors.white,
                  fontSize: 9,
                ),
              ),
            ),
        ],
      ),
    );
  }

  // The group-chat composer at the foot of the reactions column.
  Widget _commentComposer(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
      decoration: BoxDecoration(
        border: Border(
            top: BorderSide(color: scheme.outlineVariant.withAlpha(70))),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          // Emoji → insert into the text; GIF → send as a reaction gesture.
          IconButton(
            tooltip: 'Emoji',
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.all(6),
            constraints: const BoxConstraints(),
            iconSize: 22,
            color: scheme.onSurfaceVariant,
            onPressed: _insertEmoji,
            icon: const Icon(Icons.emoji_emotions_outlined),
          ),
          IconButton(
            tooltip: 'GIF',
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.all(6),
            constraints: const BoxConstraints(),
            iconSize: 22,
            color: scheme.onSurfaceVariant,
            onPressed: _pickGif,
            icon: const Icon(Icons.gif_box_outlined),
          ),
          const SizedBox(width: 4),
          Expanded(
            // Same pill (and keystroke ticks) as the chat composer.
            child: AlutaComposerField(
              controller: _commentCtrl,
              focusNode: _commentFocus,
              hint: 'Message the room…',
              maxLines: 3,
              sendOnAction: true,
              onSubmit: _sendComment,
            ),
          ),
          const SizedBox(width: 6),
          Material(
            color: scheme.primary,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: _sendComment,
              child: Padding(
                padding: const EdgeInsets.all(9),
                child: Icon(Icons.send_rounded,
                    size: 18, color: scheme.onPrimary),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Color _nameColor(String name, ColorScheme scheme) {
    var h = 0;
    for (final cu in name.codeUnits) {
      h = (h * 31 + cu) & 0x7fffffff;
    }
    return HSLColor.fromAHSL(1.0, (h % 360).toDouble(), 0.5,
            scheme.brightness == Brightness.dark ? 0.62 : 0.5)
        .toColor();
  }

  Widget _personChip(ColorScheme scheme, _Participant p) {
    final initial = p.name.isNotEmpty ? p.name[0].toUpperCase() : '?';
    final raw = (p.avatar ?? '').trim();
    final url = (raw.isNotEmpty && _apiBase.isNotEmpty)
        ? resolveAvatarUrl(raw, _apiBase)
        : null;
    return SizedBox(
      width: 56,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              CircleAvatar(
                radius: 20,
                backgroundColor: _nameColor(p.name, scheme),
                backgroundImage: url != null
                    ? authNetworkImageProvider(url, mediaAuthHeaders(url),
                        cacheSize: 80)
                    : null,
                child: url != null
                    ? null
                    : Text(initial,
                        style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 15)),
              ),
              if (p.isHost)
                Positioned(
                  bottom: -3,
                  right: -3,
                  child: Container(
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(Icons.headphones_rounded,
                        size: 12, color: accentInk(scheme)),
                  ),
                ),
              // On a call right now.
              if (_onCallIds.contains(p.id))
                Positioned(
                  top: -4,
                  left: -4,
                  child: Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      shape: BoxShape.circle,
                    ),
                    child: const Text('📞', style: TextStyle(fontSize: 11)),
                  ),
                )
              // Paused, not gone: everyone here keeps a breathing dot.
              else if (_pausedBy != null)
                const Positioned(top: -1, left: -1, child: StillHereDot()),
              if (p.lastReaction != null)
                Positioned(
                  top: -8,
                  right: -8,
                  child: Text(p.lastReaction!,
                      style: const TextStyle(fontSize: 15)),
                ),
            ],
          ),
          const SizedBox(height: 3),
          Text(p.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 10.5, color: scheme.onSurface)),
        ],
      ),
    );
  }

  Widget _feedRow(ColorScheme scheme, _ReactionLog r,
      {bool groupedWithBelow = false}) {
    if (r.isComment) return _commentRow(scheme, r, groupedWithBelow);
    return _reactionRow(scheme, r); // emoji or GIF/sticker
  }

  // A sender's identity: their profile photo (if any) in a coloured ring, else
  // a coloured initial — like a group-chat avatar.
  Widget _avatarRing(ColorScheme scheme, String name, String? avatar,
      {double size = 28}) {
    final color = _nameColor(name, scheme);
    final raw = (avatar ?? '').trim();
    final url = (raw.isNotEmpty && _apiBase.isNotEmpty)
        ? resolveAvatarUrl(raw, _apiBase)
        : null;
    final Widget inner = (url != null)
        ? CircleAvatar(
            radius: size / 2,
            backgroundColor: color,
            backgroundImage: authNetworkImageProvider(
                url, mediaAuthHeaders(url),
                cacheSize: (size * 2).round()),
          )
        : CircleAvatar(
            radius: size / 2,
            backgroundColor: color,
            child: Text(name.isNotEmpty ? name[0].toUpperCase() : '?',
                style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: size * 0.42)),
          );
    return Container(
      padding: const EdgeInsets.all(1.5),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: color.withValues(alpha: 0.65), width: 1.5),
      ),
      child: inner,
    );
  }

  // A reaction "gesture": a big emoji or a GIF/sticker, with the sender's
  // avatar ring — no "reacted" text. Friends left, my own right.
  Widget _reactionRow(ColorScheme scheme, _ReactionLog r) {
    final mine = r.mine;
    final Widget content = r.isGif
        ? ClipRRect(
            borderRadius: BorderRadius.circular(Radii.md),
            child: CalmGif(child: Image.network(
              r.gif!,
              height: 74,
              cacheHeight: 222,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Container(
                width: 74,
                height: 74,
                color: scheme.surfaceContainerHighest,
                alignment: Alignment.center,
                child: Icon(Icons.gif_box_outlined,
                    color: scheme.onSurfaceVariant),
              ),
            )),
          )
        // A few beats, then still (forever-looping reactions kept the
        // session redrawing every frame while the music played).
        : AnimatedReaction(emoji: r.emoji, size: 40, loops: 3);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      child: Row(
        mainAxisAlignment:
            mine ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: mine
            ? [content]
            : [
                _avatarRing(scheme, r.name, r.avatar, size: 24),
                const SizedBox(width: 8),
                Flexible(child: content),
              ],
      ),
    );
  }

  // A typed comment as a group-chat bubble: a friend's line gets their avatar +
  // name on the left; my own is tinted and pushed to the right ("You" implied).
  Widget _commentRow(ColorScheme scheme, _ReactionLog r,
      bool groupedWithBelow) {
    if (r.mine) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(40, 3, 12, 3),
        child: Align(
          alignment: Alignment.centerRight,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 230),
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.18),
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(Radii.lg),
                topRight: Radius.circular(Radii.lg),
                bottomLeft: Radius.circular(Radii.lg),
                bottomRight: Radius.circular(4),
              ),
            ),
            child: Text(r.text ?? '',
                style: TextStyle(fontSize: 13.5, color: scheme.onSurface)),
          ),
        ),
      );
    }
    // No name label — the avatar is the friend's identity. A run of messages
    // from the same person shows one avatar (on the newest) and indents the
    // rest, like a group chat.
    return Padding(
      padding: EdgeInsets.fromLTRB(
          12, groupedWithBelow ? 1 : 3, 24, groupedWithBelow ? 1 : 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          groupedWithBelow
              ? const SizedBox(width: 31)
              : _avatarRing(scheme, r.name, r.avatar),
          const SizedBox(width: 8),
          Flexible(
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(4),
                    topRight: Radius.circular(Radii.lg),
                    bottomLeft: Radius.circular(Radii.lg),
                    bottomRight: Radius.circular(Radii.lg),
                  ),
                ),
                child: Text(r.text ?? '',
                    style: TextStyle(fontSize: 13.5, color: scheme.onSurface)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Under the status line while paused: my "why" chips, a "ready when you
  /// are" for everyone else, and after a long pause "pick it up later".
  Widget _pauseExtras(ColorScheme scheme) {
    Widget chip(String label, VoidCallback onTap) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: ActionChip(
            visualDensity: VisualDensity.compact,
            label: Text(label, style: const TextStyle(fontSize: 12.5)),
            onPressed: onTap,
          ),
        );
    final kids = <Widget>[
      if (_showReasons)
        Wrap(alignment: WrapAlignment.center, children: [
          for (final r in pauseReasons.entries)
            chip(r.value, () => _sendPauseReason(r.key)),
        ]),
      if (_pausedBy != null &&
          _pausedBy != widget.myUserId &&
          _countdown == null)
        chip('Ready when you are 💞', _sendReadyNudge),
      if (_offerLater && _pausedBy != null)
        chip('⏳ Pick it up later', _saveOurSpot),
    ];
    return AnimatedSize(
      duration: Motion.quick,
      child: kids.isEmpty
          ? const SizedBox(width: double.infinity)
          : Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                  alignment: WrapAlignment.center,
                  runSpacing: 4,
                  children: kids),
            ),
    );
  }

  // Now-Playing-style disc hero: the user's chosen player style, spinning while
  // audio plays, tap to restyle — plus the track title and who you're with.
  // The session's song progress (0..1, on the REAL timeline even when a
  // listener joined a trimmed tail) — the classic tonearm follows it.
  final ValueNotifier<double> _liveProgress = ValueNotifier<double>(0);
  StreamSubscription<Duration>? _progSub;

  void _watchProgress() {
    _progSub ??= _c.player.positionStream.listen((_) {
      final d = _c.liveDuration;
      final ms = d?.inMilliseconds ?? 0;
      _liveProgress.value = ms <= 0
          ? 0
          : (_c.livePosition.inMilliseconds / ms).clamp(0.0, 1.0).toDouble();
    });
  }

  Widget _discHero(ThemeData theme, ColorScheme scheme, {double side = 132}) {
    final isDark = scheme.brightness == Brightness.dark;
    final accent = scheme.primary;
    _watchProgress();
    return StreamBuilder<PlayerState>(
      stream: _c.player.playerStateStream,
      builder: (ctx, snap) {
        final playing = snap.data?.playing ?? false;
        _syncDiscSpin(playing);
        // Network, not a person: the music should be moving but isn't
        // (buffering / reconnecting) → a pulsing ring, and say whose.
        final ps = snap.data?.processingState;
        final catching = _countdown == null &&
            _pausedBy == null &&
            (_reconnecting ||
                _lostConnection ||
                ((ps == ProcessingState.buffering ||
                        ps == ProcessingState.loading) &&
                    _ready));
        return AnimatedBuilder(
          animation: PlayerStyleController.instance,
          builder: (ctx2, _) {
            final style = PlayerStyleController.instance
                .shownFor(together: _oneToOne);
            return Column(
              children: [
                GestureDetector(
                  onTap: () => showPlayerStyleSheet(context,
                      accent: accent,
                      together: _oneToOne,
                      spin: _discSpin,
                      playing: playing,
                      // Samples show the shared song's cover.
                      art: (d, [col]) => SizedBox(
                          width: d,
                          height: d,
                          child: SongArt.byName(_title,
                              size: d,
                              decode: 360,
                              fallback: Center(
                                child: Icon(Icons.music_note_rounded,
                                    size: d * 0.4,
                                    color: col ??
                                        Colors.white.withValues(alpha: 0.9)),
                              )))),
                  child: SizedBox(
                    width: side,
                    height: side,
                    child: Stack(
                      alignment: Alignment.center,
                      clipBehavior: Clip.none,
                      children: [
                        Positioned.fill(child: PlayerDisc(
                      style: style,
                      side: side,
                      accent: accent,
                      scheme: scheme,
                      isDark: isDark,
                      spin: _discSpin,
                      playing: playing,
                      progress: _liveProgress,
                      dimmed: PlayerStyleController.instance.orbDimmed,
                      // Duet's second record: who I'm listening with.
                      partner: !_oneToOne
                          ? null
                          : (d) => PersonAvatar(
                              name: widget.peerName,
                              avatar: activeLiveSession?.peerAvatar,
                              radius: d / 2),
                      caption: SongArt.splitLabel(_title).title,
                      // The song's cover (found by its name), else the note.
                      artBuilder: (d, [col]) => SizedBox(
                        width: d,
                        height: d,
                        child: SongArt.byName(_title,
                            size: d,
                            decode: 360,
                            fallback: Center(
                              child: Icon(Icons.music_note_rounded,
                                  size: d * 0.4,
                                  color: col ??
                                      Colors.white.withValues(alpha: 0.9)),
                            )),
                      ),
                    )),
                        if (catching)
                          CatchingUpRing(color: accent, size: side),
                        if (_countdown != null)
                          CountdownBadge(value: _countdown!, color: accent),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: MarqueeText(
                    text: _title,
                    height: 24,
                    style: (theme.textTheme.titleMedium ??
                            const TextStyle(fontSize: 16))
                        .copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _countdown != null
                      ? (_afterCall
                          ? 'Welcome back — starting in $_countdown…'
                          : 'Starting together in $_countdown…')
                      : catching && !_isHost && !_reconnecting
                          ? 'Your connection is catching up…'
                          : _isHost
                              ? 'You’re the DJ · $_status'
                              : _status,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.hintColor),
                ),
                _nudgeLine(scheme, accent),
                _pauseExtras(scheme),
                // Partner offline while I wait → one tap to be pinged.
                if (_peerAway && !_peerJoined && widget.receiverId != null)
                  ListenableBuilder(
                    listenable: OnlineWatchList.instance,
                    builder: (_, _) {
                      final id = widget.receiverId!;
                      final on = OnlineWatchList.instance.wantsListen(id);
                      return TextButton.icon(
                        onPressed: on
                            ? null
                            : () async {
                                final res = await OnlineWatchList.instance
                                    .watchForListen(id);
                                if (!mounted) return;
                                _snack(res == null
                                    ? "Couldn't set that up — try again"
                                    : res == 'online'
                                        ? '${widget.peerName} is online now'
                                        : "We'll ping you when ${widget.peerName} is back 🎧");
                              },
                        icon: Icon(
                            on
                                ? Icons.notifications_active_rounded
                                : Icons.notifications_none_rounded,
                            size: 16),
                        label: Text(on
                            ? "We'll ping you when they're back"
                            : 'Notify me when ${widget.peerName} is online'),
                      );
                    },
                  ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildSeekBar() {
    return StreamBuilder<Duration>(
      stream: _c.player.positionStream,
      builder: (context, posSnap) {
        // Real song timeline (accounts for a trimmed MP3 tail on the listener).
        final pos = _c.livePosition;
        final dur = _c.liveDuration ?? Duration.zero;
        final max = dur.inMilliseconds.toDouble();
        final value = max <= 0
            ? 0.0
            : pos.inMilliseconds.clamp(0, dur.inMilliseconds).toDouble();
        final scheme = Theme.of(context).colorScheme;
        final frac = max <= 0 ? 0.0 : (value / max).clamp(0.0, 1.0);
        void seekTo(double f) {
          final ms = (f * max).round();
          if (_isHost) {
            _c.player.seek(Duration(milliseconds: ms));
          } else {
            // Listener scrub → ask the host; host seeks and the new position is
            // broadcast back so everyone stays in sync.
            _c.requestControl('seek', positionMs: ms);
          }
        }

        return Column(
          children: [
            _LiveWaveformSeekBar(
              fraction: frac,
              accent: scheme.primary,
              inactive: scheme.onSurface.withValues(alpha: 0.18),
              enabled: max > 0,
              seed: _title.hashCode,
              onSeek: seekTo,
              labelFor: (f) => _fmt(Duration(milliseconds: (f * max).round())),
            ),
            const SizedBox(height: 2),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(_fmt(pos),
                    style: TextStyle(
                        fontSize: 11.5, color: scheme.onSurfaceVariant)),
                Text(_fmt(dur),
                    style: TextStyle(
                        fontSize: 11.5, color: scheme.onSurfaceVariant)),
              ],
            ),
          ],
        );
      },
    );
  }

  void _liveSeekBy(int seconds) {
    final dur = _c.player.duration ?? Duration.zero;
    var target = _c.player.position + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    if (dur > Duration.zero && target > dur) target = dur;
    _c.player.seek(target);
  }

  // Cycle the SHARED session repeat mode off → all → one → off. Works for host
  // and listener alike (the controller routes a listener's change through the
  // host, who re-broadcasts), so whoever taps it sets the mode for everyone.
  void _cycleSessionRepeat() {
    const order = ['off', 'all', 'one'];
    final next = order[(order.indexOf(_c.repeatMode) + 1) % order.length];
    _c.setRepeatMode(next);
  }

  // Compact shuffle / repeat buttons — now ride at the ends of the single
  // transport row (modernised, one line, so the queue keeps its height).
  Widget _shuffleBtn(ColorScheme scheme) {
    final on = _c.shuffle;
    return IconButton(
      iconSize: 20,
      visualDensity: VisualDensity.compact,
      color: on ? scheme.primary : scheme.onSurface.withAlpha(110),
      tooltip: on ? 'Shuffle on' : 'Shuffle off',
      onPressed: _canControl ? () => _c.setShuffle(!on) : null,
      icon: const Icon(Icons.shuffle_rounded),
    );
  }

  Widget _repeatBtn(ColorScheme scheme) {
    final mode = _c.repeatMode;
    final on = mode != 'off';
    return IconButton(
      iconSize: 20,
      visualDensity: VisualDensity.compact,
      color: on ? scheme.primary : scheme.onSurface.withAlpha(110),
      tooltip: mode == 'one'
          ? 'Repeat one'
          : mode == 'all'
              ? 'Repeat all'
              : 'Repeat off',
      onPressed: _canControl ? _cycleSessionRepeat : null,
      icon: Icon(
          mode == 'one' ? Icons.repeat_one_rounded : Icons.repeat_rounded),
    );
  }

  Widget _buildHostControls() {
    final scheme = Theme.of(context).colorScheme;
    final hasPrev = _c.queue.isNotEmpty;
    final hasNext = _c.canNext;
    return StreamBuilder<PlayerState>(
      stream: _c.player.playerStateStream,
      builder: (context, snap) {
        final playing = snap.data?.playing ?? false;
        Widget btn(IconData icon, VoidCallback? onTap, double size) =>
            IconButton(
              iconSize: size,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.all(6),
              constraints: const BoxConstraints(),
              color: onTap == null
                  ? scheme.onSurface.withAlpha(60)
                  : scheme.onSurface,
              onPressed: onTap,
              icon: Icon(icon),
            );
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            _shuffleBtn(scheme),
            btn(
                Icons.skip_previous_rounded,
                (_canControl && hasPrev) ? _c.previousTrack : null,
                28),
            btn(Icons.replay_10_rounded,
                _canControl ? () => _liveSeekBy(-10) : null, 24),
            DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                boxShadow: _canControl
                    ? [
                        BoxShadow(
                          color: scheme.primary.withValues(alpha: 0.45),
                          blurRadius: Depth.lg,
                          spreadRadius: -2,
                        ),
                      ]
                    : null,
              ),
              // The same animated key as the music player (play ↔ pause
              // turn, orbit ring while playing, spinner while loading).
              child: PlayKey(
                playing: playing,
                buffering: _c.player.processingState ==
                        ProcessingState.loading ||
                    _c.player.processingState == ProcessingState.buffering,
                accent: scheme.primary,
                diameter: 58,
                onTap: !_canControl
                    ? null
                    : () => playing
                        ? _c.player.pause()
                        : _c.resumeWithCountdown(widget.myUserId),
              ),
            ),
            btn(Icons.forward_10_rounded,
                _canControl ? () => _liveSeekBy(10) : null, 24),
            btn(Icons.skip_next_rounded,
                (_canControl && hasNext) ? _c.nextTrack : null, 28),
            _repeatBtn(scheme),
          ],
        );
      },
    );
  }

  // Listener transport. Buttons don't touch the local player directly — they
  // send a request to the host, who executes it and broadcasts the result, so
  // host and listener stay perfectly in sync (and the host keeps final say).
  void _listenerSeekBy(int seconds) {
    // Work in REAL song time (our buffer may be a trimmed tail) so the seek we
    // ask the host for lands where the user expects.
    final dur = _c.liveDuration ?? Duration.zero;
    var target = _c.livePosition + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    if (dur > Duration.zero && target > dur) target = dur;
    _c.requestControl('seek', positionMs: target.inMilliseconds);
  }

  Widget _buildListenerControls() {
    final scheme = Theme.of(context).colorScheme;
    // Previous always works (restart / go back); Next follows shuffle and
    // repeat-all, not just "is there a song after this one".
    final hasPrev = _c.remoteQueueTitles.isNotEmpty;
    final hasNext = _c.canNext;
    return StreamBuilder<PlayerState>(
      stream: _c.player.playerStateStream,
      builder: (context, snap) {
        // Reflect the HOST's authoritative play state, not our local player:
        // after a reconnect our audio may still be buffering (local player
        // paused) while the host keeps playing, and a blind toggle would then
        // flip the host into pause. The stream just keeps this rebuilding; the
        // play/pause control events also setState the screen.
        final playing = _c.hostPlaying;
        Widget btn(IconData icon, VoidCallback? onTap, double size) =>
            IconButton(
              iconSize: size,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.all(6),
              constraints: const BoxConstraints(),
              color: onTap == null
                  ? scheme.onSurface.withAlpha(60)
                  : scheme.onSurface,
              onPressed: onTap,
              icon: Icon(icon),
            );
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _shuffleBtn(scheme),
                btn(
                    Icons.skip_previous_rounded,
                    (_ready && hasPrev)
                        ? () => _c.requestControl('prev')
                        : null,
                    28),
                btn(Icons.replay_10_rounded,
                    _ready ? () => _listenerSeekBy(-10) : null, 24),
                DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    boxShadow: _ready
                        ? [
                            BoxShadow(
                              color: scheme.primary.withValues(alpha: 0.45),
                              blurRadius: Depth.lg,
                              spreadRadius: -2,
                            ),
                          ]
                        : null,
                  ),
                  child: PlayKey(
                    playing: playing,
                    buffering: !_ready,
                    accent: scheme.primary,
                    diameter: 58,
                    onTap: !_ready
                        ? null
                        : () => _listenerPlayPause(playing),
                  ),
                ),
                btn(Icons.forward_10_rounded,
                    _ready ? () => _listenerSeekBy(10) : null, 24),
                btn(
                    Icons.skip_next_rounded,
                    (_ready && hasNext)
                        ? () => _c.requestControl('next')
                        : null,
                    28),
                _repeatBtn(scheme),
              ],
            ),
            Text(
              'You control the music — the host hears it too 🎧',
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 10.5, color: scheme.onSurfaceVariant),
            ),
            // Loved it? Ask the host for this song to keep.
            // One action that follows this song through the session:
            // ask → waiting → save it → yours to keep (say thanks) → done.
            Builder(builder: (_) {
              final h = _c.currentHash;
              final st = (h != null && _songSaving.contains(h))
                  ? 'saving'
                  : _askState;
              final (IconData icon, String label, bool live) = switch (st) {
                'saving' => (Icons.downloading_rounded, 'Saving…', false),
                'asked' => (Icons.hourglass_top_rounded,
                    'Asked the host…', false),
                'yes' => (Icons.download_done_rounded,
                    'The host said yes · Save it', true),
                'kept' => (Icons.favorite_rounded,
                    'Yours to keep · Say thanks 💞', true),
                'thanked' => (Icons.favorite_rounded,
                    'Yours to keep 💞', false),
                'later' => (Icons.download_rounded,
                    'Not now, said the host · Ask again', true),
                _ => (Icons.download_rounded, 'Ask for this song', true),
              };
              return TextButton.icon(
              onPressed: (!_ready || !live) ? null : _onSongAction,
              icon: Icon(icon, size: 16),
              label: Text(label,
                  style: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w700)),
              style: TextButton.styleFrom(
                foregroundColor: accentInk(scheme),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            );
            }),
          ],
        );
      },
    );
  }

  // Listener's read-only view of the host's queue.
  /// Listener: Up next, with the songs the host said yes to that I haven't
  /// saved yet ("Ready to keep") on top. Each can be saved any time this
  /// session, whatever is playing now.
  Widget _buildRemoteQueueList(ColorScheme scheme) {
    final ready = _c.songYes.entries.toList();
    final queue = _buildRemoteQueueOnly(scheme);
    if (ready.isEmpty) return queue;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 2),
          child: Row(children: [
            Icon(Icons.favorite_rounded, size: 14, color: accentInk(scheme)),
            const SizedBox(width: 6),
            Text('READY TO KEEP · ${ready.length}',
                style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.1,
                    color: accentInk(scheme))),
          ]),
        ),
        for (final r in ready)
          Builder(builder: (_) {
            final hash = r.key;
            final title = (r.value['title'] ?? 'Song').toString();
            final saving = _songSaving.contains(hash);
            return ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12),
              leading: Icon(Icons.card_giftcard_rounded,
                  size: 18, color: accentInk(scheme)),
              title: Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: scheme.onSurface)),
              subtitle: Text('${widget.peerName} said yes · not saved yet',
                  style: TextStyle(
                      fontSize: 10.5, color: scheme.onSurfaceVariant)),
              trailing: TextButton.icon(
                onPressed: saving ? null : () => _onSongShare(r.value),
                icon: Icon(
                    saving
                        ? Icons.downloading_rounded
                        : Icons.download_rounded,
                    size: 16),
                label: Text(saving ? 'Saving…' : 'Save'),
                style: TextButton.styleFrom(
                    foregroundColor: accentInk(scheme),
                    visualDensity: VisualDensity.compact),
              ),
            );
          }),
        Divider(height: 10, color: scheme.outlineVariant.withAlpha(70)),
        Flexible(child: queue),
      ],
    );
  }

  Widget _buildRemoteQueueOnly(ColorScheme scheme) {
    final titles = _c.remoteQueueTitles;
    if (titles.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Text(
          'The host hasn’t queued any extra songs yet.',
          style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
        ),
      );
    }
    return _queueTouchWatch(ListView.builder(
      controller: _queueCtrl,
      shrinkWrap: true,
      padding: const EdgeInsets.only(bottom: 4),
      itemCount: titles.length,
      itemBuilder: (_, i) {
        final isCurrent = i == _c.remoteIndex;
        final by = (i < _c.remoteQueueBy.length) ? _c.remoteQueueBy[i] : null;
        final hasBy = by != null && by.isNotEmpty;
        return _glowIf(isCurrent, ListTile(
          dense: true,
          tileColor:
              isCurrent ? scheme.primary.withValues(alpha: 0.07) : null,
          shape: isCurrent
              ? RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(Radii.md))
              : null,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          leading: isCurrent
              ? SizedBox(
                  width: 18,
                  child: PlayingBars(color: scheme.primary, scale: 0.6))
              : Icon(Icons.music_note_rounded,
                  size: 18, color: scheme.onSurfaceVariant),
          title: MarqueeText(
            text: titles[i],
            height: 18,
            style: TextStyle(
              fontSize: 13,
              fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
              color: isCurrent ? scheme.primary : scheme.onSurface,
            ),
          ),
          subtitle: isCurrent
              ? Text('Now playing',
                  style: TextStyle(fontSize: 10.5, color: accentInk(scheme)))
              : Text(hasBy ? 'added by $by · tap to play' : 'Tap to play',
                  style: TextStyle(
                      fontSize: 10.5, color: scheme.onSurfaceVariant)),
          // Tap a track → ask the host to jump to it (host stays authoritative).
          onTap: isCurrent
              ? null
              : () => _c.requestControl('play_index', index: i),
        ));
      },
    ));
  }

  // Shown when the connection drops — offer to reconnect. For the host this
  // only appears if the automatic reconnect couldn't get through; for the
  // listener it's the normal "rejoin" prompt.
  Widget _buildReconnect(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        children: [
          Icon(Icons.wifi_off_rounded, size: 40, color: scheme.error),
          const SizedBox(height: 12),
          Text(
            'You lost connection to the session.',
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onSurface),
          ),
          const SizedBox(height: 4),
          Text(
            _isHost
                ? 'Your session is still open — reconnect to keep sharing with '
                    '${widget.peerName}.'
                : 'If ${widget.peerName} is still live, you can rejoin.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _reconnect,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Reconnect'),
          ),
        ],
      ),
    );
  }

  // ── Host queue (fixed header + independently-scrolling list) ─────────────────
  Widget _buildQueueHeader(ColorScheme scheme) {
    final count = _isHost ? _c.queue.length : _c.remoteQueueTitles.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 0),
      child: Row(
        children: [
          Icon(Icons.queue_music_rounded, size: 16, color: accentInk(scheme)),
          const SizedBox(width: 6),
          Text('Up next',
              style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 12.5,
                  color: scheme.onSurface)),
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(Radii.md),
            ),
            child: Text('$count',
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: accentInk(scheme))),
          ),
          const Spacer(),
          // Host of a room: toggle whether guests may add songs (Stage C).
          if (widget.isRoom && _isHost) _guestToggle(scheme),
          // Same tactile chips as the player's playlist / Up next.
          if (count > 1)
            AlutaTapChip(
              icon: Icons.my_location_rounded,
              tooltip: 'Find the playing song',
              size: 32,
              onTap: () => _locateQueueNow(glow: true),
            ),
          // Only the host can add to their own queue directly.
          if (_isHost)
            AlutaTapChip(
              icon: Icons.add_rounded,
              tooltip: 'Add a song',
              size: 32,
              onTap: _addSongToQueue,
            ),
          // Guest in a room where the host opened contributions → add a song.
          if (!_isHost && _c.remoteContribAllowed)
            AlutaTapChip(
              icon: Icons.add_rounded,
              tooltip: 'Add a song',
              size: 32,
              onTap: _contributeSong,
            ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }

  /// Scroll the Up next list so the playing song sits mid-view.
  void _locateQueueNow({bool animate = true, bool glow = false}) {
    if (!mounted) return;
    final count = _isHost ? _c.queue.length : _c.remoteQueueTitles.length;
    final idx = _isHost ? _c.currentIndex : _c.remoteIndex;
    if (count == 0 || idx < 0 || !_queueCtrl.hasClients) return;
    if (!animate) {
      // Quiet follow-along (a new song started): just keep it near the middle.
      final pos = _queueCtrl.position;
      final per = (pos.maxScrollExtent + pos.viewportDimension) / count;
      _queueCtrl.jumpTo((per * idx - pos.viewportDimension / 2 + per / 2)
          .clamp(0.0, pos.maxScrollExtent));
      return;
    }
    // ⌖ — the one routine every song list shares.
    locatePlayingRow(
      controller: _queueCtrl,
      rowKey: _queueNowKey,
      index: idx,
      count: count,
      glow: glow ? _queueGlow : null,
    );
  }

  /// The playing row answers ⌖ by breathing once (see NowGlow).
  Widget _glowIf(bool current, Widget tile) => current
      ? KeyedSubtree(
          key: _queueNowKey,
          child: NowGlow(controller: _queueGlow, radius: 10, child: tile))
      : tile;
  final GlobalKey _queueNowKey = GlobalKey();

  /// My own drag / wheel on the queue: follow-along pauses for a few seconds.
  Widget _queueTouchWatch(Widget list) =>
      NotificationListener<UserScrollNotification>(
        onNotification: (_) {
          _queueTouched = DateTime.now();
          return false;
        },
        child: list,
      );

  /// HOST (room): a compact switch for "let guests add songs to the queue".
  Widget _guestToggle(ColorScheme scheme) {
    final on = _c.allowContributions;
    return InkWell(
      onTap: () => setState(() => _c.setAllowContributions(!on)),
      borderRadius: BorderRadius.circular(Radii.xl),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(on ? Icons.group_add_rounded : Icons.group_outlined,
                size: 16,
                color: on ? scheme.primary : scheme.onSurfaceVariant),
            const SizedBox(width: 4),
            Text(on ? 'Guests can add' : 'Guests off',
                style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: on ? scheme.primary : scheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }

  Widget _buildQueueList(ColorScheme scheme) {
    final q = _c.queue;
    return _queueTouchWatch(ListView.builder(
      // Fills the space the parent Flexible gives it; scrolls independently as
      // the queue grows. shrinkWrap keeps it small when the queue is short.
      controller: _queueCtrl,
      shrinkWrap: true,
      padding: const EdgeInsets.only(bottom: 4),
      itemCount: q.length,
      itemBuilder: (_, i) {
        final t = q[i];
        final isCurrent = i == _c.currentIndex;
        final upcoming = i > _c.currentIndex;
        return _glowIf(isCurrent, ListTile(
          dense: true,
          tileColor:
              isCurrent ? scheme.primary.withValues(alpha: 0.07) : null,
          shape: isCurrent
              ? RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(Radii.md))
              : null,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          leading: isCurrent
              ? SizedBox(
                  width: 18,
                  child: PlayingBars(color: scheme.primary, scale: 0.6))
              : Icon(Icons.music_note_rounded,
                  size: 18, color: scheme.onSurfaceVariant),
          title: MarqueeText(
            text: t.title,
            height: 18,
            style: TextStyle(
              fontSize: 13,
              fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
              color: isCurrent ? scheme.primary : scheme.onSurface,
            ),
          ),
          subtitle: isCurrent
              ? Text('Now playing',
                  style: TextStyle(fontSize: 10.5, color: accentInk(scheme)))
              : (t.contributor != null
                  ? Text('added by ${t.contributor}',
                      style: TextStyle(
                          fontSize: 10.5, color: scheme.onSurfaceVariant))
                  : null),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // A guest added this one → the DJ can say thanks in the room.
              if (t.contributor != null)
                IconButton(
                  icon: Icon(Icons.favorite_border_rounded,
                      size: 18, color: accentInk(scheme)),
                  tooltip: 'Thank ${t.contributor}',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _thankContributor(t),
                ),
              if (upcoming)
                IconButton(
                  icon: const Icon(Icons.close_rounded, size: 18),
                  tooltip: 'Remove from queue',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _c.removeUpcoming(i),
                ),
            ],
          ),
          onTap: isCurrent ? null : () => _c.playIndex(i),
        ));
      },
    ));
  }

  /// Present the loaded music library and return the chosen path (or null).
  // WEB: add a song to the live queue from the lite player's loaded tracks
  // (titles + lazy byte loaders exposed on playbackBus) — web has no device
  // library or file paths, so the normal picker finds nothing.
  Future<void> _addWebSong({required bool toRoom}) async {
    final items = playbackBus.webQueue?.call() ?? const [];
    if (items.isEmpty) {
      _snack('Load songs in your music player first');
      return;
    }
    final picked = await _pickWebSong(
        toRoom ? 'Add a song to the room' : 'Add to queue', items);
    if (picked == null || !mounted) return;
    try {
      final bytes = await picked.load();
      if (bytes.isEmpty) {
        _snack('That track appears to be empty.');
        return;
      }
      if (toRoom) {
        if (bytes.length > 20 * 1024 * 1024) {
          _snack('That song is too large to add to the room.');
          return;
        }
        _snack('Sending to the room…');
        final ok =
            await _c.contributeTrack(bytes, picked.title, by: widget.myName);
        if (!mounted) return;
        _snack(ok ? 'Added to the room queue 🎶' : 'Could not add that song');
      } else {
        await _c.addTrack(LiveTrack(bytes: bytes, title: picked.title));
        _snack('Added to queue');
      }
    } catch (_) {
      _snack('Could not read that track.');
    }
  }

  Future<({String title, Future<Uint8List> Function() load})?> _pickWebSong(
      String heading,
      List<({String title, Future<Uint8List> Function() load})> items) {
    final scheme = Theme.of(context).colorScheme;
    return showModalBottomSheet<
        ({String title, Future<Uint8List> Function() load})>(
      context: context,
      showDragHandle: true,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(heading,
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 15)),
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: items.length,
                itemBuilder: (_, i) => ListTile(
                  leading: SizedBox(
                    width: 24,
                    child: i == (playbackBus.webCurrentIndex?.call() ?? -1) &&
                            (playbackBus.isPlaying?.call() ?? false)
                        ? PlayingBars(color: scheme.primary, scale: 0.65)
                        : Icon(Icons.music_note_rounded,
                            color: accentInk(scheme)),
                  ),
                  title: Text(items[i].title,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => Navigator.of(ctx).pop(items[i]),
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<String?> _pickLoadedSong(String heading) async {
    final loaded = playlistNotifier.value;
    if (loaded.isEmpty) {
      _snack('Load songs in your music player first');
      return null;
    }
    final scheme = Theme.of(context).colorScheme;
    return showAdaptiveSheet<String>(
      context: context,
      showDragHandle: true,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          // Kick off the (bounded) pass that flags partner-instant songs, then
          // rebuild the sheet as each result lands. Runs once per open.
          _computeInstantHints(loaded, () {
            if (ctx.mounted) setSheet(() {});
          });
          return SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(heading,
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 15)),
                  ),
                ),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: loaded.length,
                    itemBuilder: (_, i) {
                      final p = loaded[i];
                      final instant = _instantPaths.contains(p);
                      final now = p == playbackBus.currentPath?.call() &&
                          (playbackBus.isPlaying?.call() ?? false);
                      return ListTile(
                        leading: SizedBox(
                          width: 24,
                          child: now
                              ? PlayingBars(color: scheme.primary, scale: 0.65)
                              : Icon(Icons.music_note_rounded,
                                  color: accentInk(scheme)),
                        ),
                        title: Text(_titleFromPath(p),
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing: instant
                            ? Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: scheme.primary.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(Radii.md),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.bolt_rounded,
                                        size: 14, color: accentInk(scheme)),
                                    const SizedBox(width: 2),
                                    Text('Instant',
                                        style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w600,
                                            color: accentInk(scheme))),
                                  ],
                                ),
                              )
                            : null,
                        onTap: () => Navigator.pop(ctx, p),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 4),
              ],
            ),
          );
        },
      ),
    );
  }

  // Whether the instant-hint pass is already running for the current open (so
  // the StatefulBuilder rebuild doesn't launch a second one).
  bool _computingHints = false;

  /// Read+fingerprint each loaded song (bounded, sequential, cached by path) and
  /// mark the ones the partner can play with zero transfer. Best-effort: any
  /// read error just leaves that song un-flagged. [onProgress] is called as
  /// results accumulate so the open picker can repaint.
  Future<void> _computeInstantHints(
      List<String> loaded, VoidCallback onProgress) async {
    if (_computingHints) return;
    final peerHashes = _c.peerInstantHashes;
    if (peerHashes.isEmpty) return; // nothing known yet → no hints to show
    _computingHints = true;
    try {
      const cap = 80; // don't hash an unbounded library on one picker open
      for (final p in loaded.take(cap)) {
        var fp = _fpByPath[p];
        if (fp == null) {
          try {
            final bytes = Uint8List.fromList(await readFileBytes(p));
            if (bytes.isEmpty) continue;
            fp = liveTrackFingerprint(bytes);
            _fpByPath[p] = fp;
          } catch (_) {
            continue;
          }
        }
        // Newly discovered instant match → repaint the open sheet.
        if (peerHashes.contains(fp) && _instantPaths.add(p)) onProgress();
      }
    } finally {
      _computingHints = false;
    }
  }

  Future<void> _addSongToQueue() async {
    if (kIsWeb) {
      await _addWebSong(toRoom: false);
      return;
    }
    final chosen = await _pickLoadedSong('Add to queue');
    if (chosen == null || !mounted) return;
    try {
      final bytes = Uint8List.fromList(await readFileBytes(chosen));
      if (bytes.isEmpty) {
        _snack('That track appears to be empty.');
        return;
      }
      await _c.addTrack(LiveTrack(bytes: bytes, title: _titleFromPath(chosen)));
      _snack('Added to queue');
    } catch (_) {
      _snack('Could not read that track.');
    }
  }

  /// LISTENER (room, contributions on): pick a song and upload it to the host,
  /// who drops it into the shared queue attributed to me.
  Future<void> _contributeSong() async {
    if (kIsWeb) {
      await _addWebSong(toRoom: true);
      return;
    }
    final chosen = await _pickLoadedSong('Add a song to the room');
    if (chosen == null || !mounted) return;
    try {
      final bytes = Uint8List.fromList(await readFileBytes(chosen));
      if (bytes.isEmpty) {
        _snack('That track appears to be empty.');
        return;
      }
      if (bytes.length > 20 * 1024 * 1024) {
        _snack('That song is too large to add to the room.');
        return;
      }
      _snack('Sending to the room…');
      final ok = await _c.contributeTrack(
        bytes,
        _titleFromPath(chosen),
        by: widget.myName,
      );
      if (!mounted) return;
      _snack(ok ? 'Added to the room queue 🎶' : 'Could not add that song');
    } catch (_) {
      _snack('Could not read that track.');
    }
  }

  // Native (Windows/Android) only: show the SAME title the app's own playlist
  // shows — the user's manual rename when set (metadataStore), else the cleaned
  // file name — instead of the raw downloader-junk file name. Web keeps its own
  // queue titles via [_pickWebSong]/[_addWebSong].
  String _titleFromPath(String path) => displayTitleForPath(path);

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}

// ── Live reaction floats ("concert lighter") ─────────────────────────────────
class _FloatReaction {
  _FloatReaction(this.id, this.emoji, this.dx);
  final int id;
  final String emoji;
  final double dx; // 0..1 horizontal position across the sheet
}

// A single emoji that rises and fades, then removes itself via [onDone].
class _RisingEmoji extends StatefulWidget {
  const _RisingEmoji({
    super.key,
    required this.emoji,
    required this.dx,
    required this.onDone,
  });
  final String emoji;
  final double dx;
  final VoidCallback onDone;

  @override
  State<_RisingEmoji> createState() => _RisingEmojiState();
}

class _RisingEmojiState extends State<_RisingEmoji>
    with SingleTickerProviderStateMixin {
  AnimationController? _acMade;
  AnimationController get _ac =>
      _acMade ??= (AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1700),
  ));

  @override
  void initState() {
    super.initState();
    _ac.addStatusListener((st) {
      if (st == AnimationStatus.completed) widget.onDone();
    });
    _ac.forward();
  }

  @override
  void dispose() {
    _acMade?.dispose(); // never made → nothing to stop
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ac,
      builder: (context, _) {
        final t = _ac.value;
        final rise = 150.0 * Curves.easeOut.transform(t);
        final fade = t < 0.12 ? (t / 0.12) : (1.0 - (t - 0.12) / 0.88);
        final scale = 0.7 + 0.5 * Curves.easeOutBack.transform(t.clamp(0.0, 1.0));
        return Align(
          // dx 0..1 → alignment -1..1 (left→right), anchored to the bottom.
          alignment: Alignment(widget.dx * 2 - 1, 1.0),
          child: Transform.translate(
            offset: Offset(10.0 * math.sin(t * math.pi * 3), -(28 + rise)),
            child: Opacity(
              opacity: fade.clamp(0.0, 1.0),
              child: Transform.scale(
                scale: scale,
                child: Text(widget.emoji, style: const TextStyle(fontSize: 28)),
              ),
            ),
          ),
        );
      },
    );
  }
}

// A tappable quick-reaction chip (emoji) with a tiny press bounce.
class _ReactionButton extends StatefulWidget {
  const _ReactionButton({
    required this.emoji,
    required this.onTap,
    required this.scheme,
  });
  final String emoji;
  final VoidCallback onTap;
  final ColorScheme scheme;

  @override
  State<_ReactionButton> createState() => _ReactionButtonState();
}

class _ReactionButtonState extends State<_ReactionButton> {
  double _scale = 1.0;

  void _bounce() {
    widget.onTap();
    setState(() => _scale = 1.3);
    Future.delayed(const Duration(milliseconds: 120), () {
      if (mounted) setState(() => _scale = 1.0);
    });
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: _bounce,
      child: AnimatedScale(
        scale: _scale,
        duration: Motion.instant,
        curve: Curves.easeOut,
        child: Container(
          width: 32,
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: widget.scheme.surfaceContainerHighest.withValues(alpha: 0.6),
            shape: BoxShape.circle,
          ),
          child: Text(widget.emoji, style: const TextStyle(fontSize: 16)),
        ),
      ),
    );
  }
}

// ── Waveform seek bar (Now-Playing style) ────────────────────────────────────
// A scrubbable waveform matching the main player's look, wired to the session's
// position fraction. Deterministic bar heights per track for a stable pattern.
class _LiveWaveformSeekBar extends StatefulWidget {
  final double fraction; // 0..1 played
  final Color accent;
  final Color inactive;
  final bool enabled;
  final int seed;
  final ValueChanged<double> onSeek;
  final String Function(double fraction) labelFor;

  const _LiveWaveformSeekBar({
    required this.fraction,
    required this.accent,
    required this.inactive,
    required this.enabled,
    required this.seed,
    required this.onSeek,
    required this.labelFor,
  });

  @override
  State<_LiveWaveformSeekBar> createState() => _LiveWaveformSeekBarState();
}

class _LiveWaveformSeekBarState extends State<_LiveWaveformSeekBar> {
  static const int _bars = 48;
  double? _dragFrac;
  late List<double> _heights;

  @override
  void initState() {
    super.initState();
    _heights = _gen(widget.seed);
  }

  @override
  void didUpdateWidget(covariant _LiveWaveformSeekBar old) {
    super.didUpdateWidget(old);
    if (old.seed != widget.seed) _heights = _gen(widget.seed);
  }

  List<double> _gen(int seed) {
    var x = (seed & 0x7fffffff) | 1;
    final out = <double>[];
    for (var i = 0; i < _bars; i++) {
      x = (x * 1103515245 + 12345) & 0x7fffffff;
      out.add(0.26 + (x % 1000) / 1000.0 * 0.74);
    }
    return out;
  }

  void _setFromDx(double dx, double w) {
    if (w <= 0) return;
    setState(() => _dragFrac = (dx / w).clamp(0.0, 1.0));
  }

  void _commit() {
    final f = _dragFrac;
    if (f != null) widget.onSeek(f);
    setState(() => _dragFrac = null);
  }

  @override
  Widget build(BuildContext context) {
    final frac = (_dragFrac ?? widget.fraction).clamp(0.0, 1.0);
    return LayoutBuilder(
      builder: (ctx, c) {
        final w = c.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown:
              widget.enabled ? (d) => _setFromDx(d.localPosition.dx, w) : null,
          onTapUp: widget.enabled ? (_) => _commit() : null,
          onTapCancel:
              widget.enabled ? () => setState(() => _dragFrac = null) : null,
          onHorizontalDragStart:
              widget.enabled ? (d) => _setFromDx(d.localPosition.dx, w) : null,
          onHorizontalDragUpdate:
              widget.enabled ? (d) => _setFromDx(d.localPosition.dx, w) : null,
          onHorizontalDragEnd: widget.enabled ? (_) => _commit() : null,
          child: SizedBox(
            height: 38,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: _LiveWavePainter(
                      heights: _heights,
                      fraction: frac,
                      accent: widget.accent,
                      inactive: widget.inactive,
                    ),
                  ),
                ),
                if (_dragFrac != null)
                  Positioned(
                    left: (frac * w - 24).clamp(0.0, (w - 48).clamp(0.0, w)),
                    top: -24,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: widget.accent,
                        borderRadius: BorderRadius.circular(Radii.sm),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.25),
                            blurRadius: Depth.sm,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Text(
                        widget.labelFor(frac),
                        style: TextStyle(
                          color: readableOn(widget.accent),
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _LiveWavePainter extends CustomPainter {
  final List<double> heights;
  final double fraction;
  final Color accent;
  final Color inactive;

  _LiveWavePainter({
    required this.heights,
    required this.fraction,
    required this.accent,
    required this.inactive,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final len = heights.length;
    if (len == 0) return;
    // Wide screens get MORE, thinner bars (≈4 px each) instead of stretching
    // the same few into fat pills that no longer read as a waveform.
    const pitch = 6.5; // bar + gap
    final fit = (size.width / pitch).floor();
    final n = fit > len ? (fit > 240 ? 240 : fit) : len;
    final gap = n > len ? 2.5 : 2.0;
    final barW = (size.width - gap * (n - 1)) / n;
    if (barW <= 0) return;
    double hAt(int i) {
      if (n == len) return heights[i];
      // Resample the track's pattern smoothly, plus a fixed per-bar wobble so
      // it still looks like a real waveform rather than a gentle curve.
      final t = n == 1 ? 0.0 : i * (len - 1) / (n - 1);
      final j = t.floor();
      final k = j + 1 < len ? j + 1 : len - 1;
      final v = heights[j] + (heights[k] - heights[j]) * (t - j);
      final w = ((i * 7919 + 104729) % 1000) / 1000.0;
      final out = v * (0.7 + 0.6 * w);
      return out < 0.18 ? 0.18 : (out > 1.0 ? 1.0 : out);
    }
    final playedX = fraction * size.width;
    final mid = size.height / 2;
    final aPaint = Paint()
      ..style = PaintingStyle.fill
      ..color = accent;
    final iPaint = Paint()
      ..style = PaintingStyle.fill
      ..color = inactive;
    for (var i = 0; i < n; i++) {
      final x = i * (barW + gap);
      final h = (hAt(i) * size.height).clamp(3.0, size.height);
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, mid - h / 2, barW, h),
        Radius.circular(barW / 2),
      );
      canvas.drawRRect(rect, (x + barW) <= playedX ? aPaint : iPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _LiveWavePainter old) =>
      old.fraction != fraction ||
      old.accent != accent ||
      old.inactive != inactive ||
      old.heights != heights;
}

// ── People & reactions models ────────────────────────────────────────────────
class _Participant {
  _Participant({
    required this.id,
    required this.name,
    this.avatar,
    this.isHost = false,
  });
  final int id;
  final String name;
  final String? avatar;
  final bool isHost;
  String? lastReaction; // their most recent emoji, shown beside the avatar
}

class _ReactionLog {
  _ReactionLog(this.name, this.emoji, this.at,
      {this.text, this.gif, this.mine = false, this.avatar});
  final String name;
  final String emoji; // '' for a typed comment or a gif
  final String? text; // non-null → this entry is a typed chat line
  final String? gif; // non-null → this entry is a GIF/sticker reaction
  final bool mine; // sent by this device (align/colour differently)
  final String? avatar; // sender's avatar url (profile photo), if any
  final DateTime at;
  bool get isComment => text != null;
  bool get isGif => gif != null;
}

// A faint, playful "music wallpaper" behind the Chat & reactions feed: a soft
// accent wash plus a sparse, seeded scatter of tiny music glyphs, hearts and
// sparkles in the theme accent at low opacity — so the panel feels like a
// listening room, not a blank black/white box.
class _ChatDoodlePainter extends CustomPainter {
  _ChatDoodlePainter(this.accent);
  final Color accent;

  static const List<String> _glyphs = [
    '\u266A', // ♪
    '\u266B', // ♫
    '\u2669', // ♩
    '\u266C', // ♬
    '\u2661', // ♡
    '\u2727', // ✧
    '\u2606', // ☆
  ];

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final rect = Offset.zero & size;
    // Soft accent wash, strongest at the top, fading down.
    final wash = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          accent.withValues(alpha: 0.06),
          accent.withValues(alpha: 0.0),
        ],
      ).createShader(rect);
    canvas.drawRect(rect, wash);

    // Sparse scatter, seeded so it's stable across rebuilds.
    final rnd = math.Random(1973);
    final count =
        ((size.width * size.height) / 7000).clamp(10, 70).round();
    for (var i = 0; i < count; i++) {
      final g = _glyphs[rnd.nextInt(_glyphs.length)];
      final x = rnd.nextDouble() * size.width;
      final y = rnd.nextDouble() * size.height;
      final fs = 12.0 + rnd.nextDouble() * 22.0;
      final a = 0.04 + rnd.nextDouble() * 0.06;
      final angle = (rnd.nextDouble() - 0.5) * 0.9;
      final tp = TextPainter(
        text: TextSpan(
          text: g,
          style: TextStyle(fontSize: fs, color: accent.withValues(alpha: a)),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(angle);
      tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_ChatDoodlePainter old) => old.accent != accent;
}

// The Up next column's wallpaper — a sibling of the chat doodles but with a
// record-shop motif: a large faint vinyl peeking from the bottom corner, a
// row of EQ bars along the bottom, and a sparse scatter of notes. Painted
// behind the list, so a short queue never leaves a blank white column.
class _QueueDoodlePainter extends CustomPainter {
  _QueueDoodlePainter(this.accent);
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final w = size.width, h = size.height;
    final rect = Offset.zero & size;
    // Wash rising from the bottom (the chat's falls from the top).
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [
            accent.withValues(alpha: 0.08),
            accent.withValues(alpha: 0.0),
          ],
        ).createShader(rect),
    );

    // Big vinyl, mostly off the bottom-right corner.
    final c = Offset(w * 0.92, h * 0.96);
    final r = math.min(w * 0.62, h * 0.5);
    canvas.drawCircle(c, r, Paint()..color = accent.withValues(alpha: 0.05));
    final groove = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = accent.withValues(alpha: 0.07);
    for (var g = r * 0.42; g < r; g += 7) {
      canvas.drawCircle(c, g, groove);
    }
    canvas.drawCircle(
        c, r * 0.34, Paint()..color = accent.withValues(alpha: 0.08));
    canvas.drawCircle(
        c, r * 0.05, Paint()..color = accent.withValues(alpha: 0.14));

    // EQ bars along the bottom-left, fading out toward the record.
    final rnd = math.Random(2026);
    const bw = 5.0, gap = 5.0;
    final bars = ((w * 0.55) / (bw + gap)).floor();
    for (var i = 0; i < bars; i++) {
      final bh = 10 + rnd.nextDouble() * 46;
      final fade = 1 - i / bars;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(14 + i * (bw + gap), h - 10 - bh, bw, bh),
            const Radius.circular(3)),
        Paint()..color = accent.withValues(alpha: 0.10 * fade + 0.02),
      );
    }

    // A few notes drifting up the column.
    const glyphs = ['\u266A', '\u266B', '\u266C', '\u2661'];
    final count = ((w * h) / 16000).clamp(6, 28).round();
    for (var i = 0; i < count; i++) {
      final tp = TextPainter(
        text: TextSpan(
          text: glyphs[rnd.nextInt(glyphs.length)],
          style: TextStyle(
              fontSize: 13 + rnd.nextDouble() * 18,
              color: accent.withValues(alpha: 0.04 + rnd.nextDouble() * 0.05)),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      canvas.save();
      canvas.translate(rnd.nextDouble() * w, rnd.nextDouble() * h);
      canvas.rotate((rnd.nextDouble() - 0.5) * 0.8);
      tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_QueueDoodlePainter old) => old.accent != accent;
}
