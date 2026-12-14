import 'dart:async';

import 'package:audioplayers/audioplayers.dart'
    show AssetSource, AudioPlayer, ReleaseMode;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../screens/api_service.dart';
import '../state/call_state.dart';
import '../state/playback_state.dart' show providerContainer;
import 'ice_config.dart';
import 'notif_service.dart';
import 'call_lock.dart';
import 'contact_names.dart';
import 'desktop_sound.dart';
import 'telecom_service.dart';
import 'group_call_service.dart' show GroupCallService;
import 'live_session_service.dart' show activeLiveSession;
import 'plan_limits.dart';

/// High-level state of the single active Aluta voice call.
enum CallState {
  idle, // nothing happening
  calling, // outgoing: offer sent, waiting for the other side to pick up
  ringing, // incoming: an offer arrived, waiting for us to accept/decline
  connecting, // accepted on one side, media negotiating
  connected, // media flowing — talk!
  ended, // just finished (screens use this to pop, then we reset to idle)
}

/// Why a call ended — lets the UI show the right message / offer a phone
/// fallback when the friend couldn't be reached over the internet.
/// `unreachable` = the friend's device is offline / not reachable at all (no
/// live app, no push token), so it never even rang.
enum CallEndReason {
  none,
  hangup,
  declined,
  busy,
  cancelled,
  failed,
  unanswered,
  unreachable,
}

/// The caller's OUTGOING progress before the callee answers, so the UI can be
/// honest about what's happening instead of a blind "Calling…":
///   dialing   → offer sent, no confirmation yet
///   notified  → their app is closed; we've pushed a ring to their phone
///   ringing   → their device actually received the call and is ringing now
enum CallOutgoing { none, dialing, notified, ringing }

/// Aluta in-app **voice** calling over WebRTC.
///
/// Signaling (offer / answer / ICE) rides the app's existing per-user
/// notification WebSocket: [sendSignal] is wired by the app to push a message
/// to the peer, and [onSignal] is fed every inbound `call_*` event. Media never
/// touches our server — it's a direct (or TURN-relayed) peer connection.
///
/// This is a singleton because there is only ever one active call, and it must
/// outlive individual screens (an incoming call can arrive on any screen).
class CallService {
  CallService._();
  static final CallService instance = CallService._();

  /// Publish the current call state into Riverpod. Replaces notifyListeners():
  /// screens now `ref.watch(callProvider)` instead of add/removeListener. Called
  /// from non-widget engine code, so it writes through the app-wide container.
  void _publish() {
    providerContainer.read(callProvider.notifier).set(CallSnapshot(
          state: state,
          endReason: endReason,
          muted: muted,
          speakerOn: speakerOn,
          outgoing: outgoing,
          reconnecting: reconnecting,
        ));
    _syncTone();
    _syncOngoing();
    _syncLiveSession();
  }

  // A Listen Together session on this device waits while I'm on an Aluta
  // call (dialling, connecting or talking) and comes back with a 3·2·1.
  bool _liveHeld = false;
  void _syncLiveSession() {
    final on = state == CallState.calling ||
        state == CallState.connecting ||
        state == CallState.connected;
    if (on == _liveHeld) return;
    _liveHeld = on;
    activeLiveSession?.controller.setOnCall(on);
  }

  // ── Call tones ────────────────────────────────────────────────────────────
  // The caller hears a ringback (425 Hz, 1 s on / 4 s off) once the friend's
  // phone is ringing; the callee hears a ring. On Android the callee's ring is
  // the system ringtone via the call notification (rung locally as soon as the
  // offer arrives, so it never depends on the push getting through); web and
  // desktop have no system ringtone, so they play our own.
  AudioPlayer? _tonePlayer;
  String? _tone;
  // Computers: the tones play through just_audio / media_kit (DesktopSound)
  // — audioplayers on Windows posts from a background thread.
  DesktopSound? _deskTone;
  int _deskGen = 0; // the latest tone asked for wins

  static bool get _androidApp =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  static bool get _desktopApp =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.linux);

  Future<void> _deskPlay(String? name,
      {bool loop = false, double volume = 0.8}) async {
    final gen = ++_deskGen;
    final old = _deskTone;
    _deskTone = null;
    if (old != null) {
      await old.stop();
      unawaited(old.dispose());
    }
    if (name == null) return;
    final d = await DesktopSound.load('sounds/$name.wav',
        volume: volume, loop: loop);
    if (d == null) return;
    if (gen != _deskGen) {
      unawaited(d.dispose()); // a newer tone (or silence) came meanwhile
      return;
    }
    _deskTone = d;
    d.play();
  }

  void _syncTone() {
    String? want;
    // From the moment Call is pressed until they answer (or it ends) — a
    // silent "searching" call felt broken.
    if (isCaller && state == CallState.calling) {
      want = 'ringback';
    } else if (!isCaller && state == CallState.ringing && !_androidApp) {
      want = 'ring';
    }
    if (want == _tone) return;
    _tone = want;
    unawaited(_applyTone(want));
  }

  /// The "call ended" beeps, on both sides, whoever hung up.
  Future<void> _playEndTone() async {
    if (_androidApp) {
      await TelecomService.instance.endTone();
      return;
    }
    if (_desktopApp) {
      _tone = null;
      await _deskPlay('hangup', volume: 0.7);
      return;
    }
    try {
      _tone = null;
      final p = _tonePlayer ??= AudioPlayer();
      await p.stop();
      await p.setReleaseMode(ReleaseMode.stop);
      await p.play(AssetSource('sounds/hangup.wav'), volume: 0.7);
    } catch (_) {}
  }

  Future<void> _applyTone(String? want) async {
    // Android: the ringback is the phone's own tone on the CALL stream (plays
    // alongside WebRTC's call audio mode, where a media player was muted).
    if (_androidApp) {
      await TelecomService.instance.ringback(want == 'ringback');
      if (want == 'ringback') return;
    }
    if (_desktopApp) {
      if (want != null && _tone != want) return;
      await _deskPlay(want,
          loop: true, volume: want == 'ringback' ? 0.55 : 0.9);
      return;
    }
    try {
      final p = _tonePlayer ??= AudioPlayer();
      await p.stop();
      if (want == null || _tone != want) return;
      await p.setReleaseMode(ReleaseMode.loop);
      await p.play(AssetSource('sounds/$want.wav'),
          volume: want == 'ringback' ? 0.55 : 0.9);
    } catch (_) {
      // Tones are a nicety — never let them break a call.
    }
  }

  // ── Public state (screens listen to this) ────────────────────────────────
  CallState state = CallState.idle;
  int? peerId;
  String peerName = '';

  // ── Mid-call network drop recovery ────────────────────────────────────────
  // A phone switching Wi-Fi ↔ data (or a blip) breaks the media path. Instead
  // of ending the call we show "Reconnecting…" and run an ICE restart: the
  // caller re-offers with fresh candidates/TURN every few seconds (the callee
  // asks it to via call_restart), until the path is back or 30 s pass.
  bool reconnecting = false;

  // ── Ongoing-call notification (Android) + answer-from-banner ─────────────
  /// Set when the call was answered from the ringing banner while Aluta was
  /// closed / in the background: once it connects, Aluta tucks itself away
  /// and the call carries on from the "In call" notification (Option A).
  bool tuckAwayOnConnect = false;
  String _ongoingSig = '';

  void _syncOngoing() {
    if (!_androidApp) return;
    if (state == CallState.connected && connectedAt != null) {
      final sig = '$peerName|$muted|$speakerOn|${connectedAt!.millisecondsSinceEpoch}';
      if (sig != _ongoingSig) {
        _ongoingSig = sig;
        unawaited(TelecomService.instance.ongoing(
          name: peerName.isEmpty ? 'Ozily call' : peerName,
          sinceMs: connectedAt!.millisecondsSinceEpoch,
          muted: muted,
          speaker: speakerOn,
        ));
      }
      if (tuckAwayOnConnect) {
        tuckAwayOnConnect = false;
        // A beat so the connected screen paints and the service is up first.
        Future<void>.delayed(const Duration(milliseconds: 700), () {
          if (state == CallState.connected) {
            unawaited(TelecomService.instance.moveToBack());
          }
        });
      }
    } else if (_ongoingSig.isNotEmpty) {
      _ongoingSig = '';
      unawaited(TelecomService.instance.ongoingStop());
    }
    if (state == CallState.ended || state == CallState.idle) {
      tuckAwayOnConnect = false;
    }
  }
  Timer? _recoverTimer;
  DateTime? _recoverSince;
  static const Duration _recoverBudget = Duration(seconds: 30);

  void _onPathLost(RTCPeerConnection pc) {
    if (_pc != pc || state != CallState.connected) return;
    if (!reconnecting) {
      reconnecting = true;
      _recoverSince = DateTime.now();
      _publish();
    }
    _recoverTimer ??= Timer.periodic(const Duration(seconds: 4), (_) {
      _recoverTick(pc);
    });
    _recoverTick(pc);
  }

  void _recoverTick(RTCPeerConnection pc) {
    if (_pc != pc || !reconnecting || state != CallState.connected) {
      _stopRecovery();
      return;
    }
    final since = _recoverSince ?? DateTime.now();
    if (DateTime.now().difference(since) > _recoverBudget) {
      _stopRecovery();
      _signal({'type': 'call_end'});
      _finish(CallEndReason.failed);
      return;
    }
    if (isCaller) {
      unawaited(_iceRestartOffer(pc));
    } else {
      _signal({'type': 'call_restart'});
    }
  }

  Future<void> _iceRestartOffer(RTCPeerConnection pc) async {
    try {
      IceConfig.instance.invalidate();
      try {
        await pc.setConfiguration(await _iceConfig);
      } catch (_) {}
      try {
        await pc.restartIce();
      } catch (_) {}
      final offer = await pc.createOffer({
        ..._offerAnswerConstraints,
        'iceRestart': true,
      });
      await pc.setLocalDescription(offer);
      _signal({'type': 'call_reoffer', 'sdp': offer.sdp});
    } catch (_) {/* next tick retries */}
  }

  void _onPathBack() {
    if (!reconnecting) return;
    _stopRecovery();
    reconnecting = false;
    _publish();
  }

  void _stopRecovery() {
    _recoverTimer?.cancel();
    _recoverTimer = null;
  }
  String? peerAvatar;
  bool isCaller = false;
  bool muted = false;
  bool speakerOn = false;
  CallEndReason endReason = CallEndReason.none;
  // Caller-side: how far the outgoing call has progressed (see CallOutgoing).
  CallOutgoing outgoing = CallOutgoing.none;
  DateTime? connectedAt;
  // Guards against posting more than one call-log message per call (the caller
  // posts it when the call ends). Reset when the call is torn down.
  bool _callLogged = false;
  /// The friend's phone number, if known — used to offer a normal phone call
  /// when the Aluta (internet) call can't be connected.
  String? fallbackPhone;

  String _myName = '';
  String? _myAvatar;

  /// Wired by the app layer to actually transmit a signaling message to the
  /// peer over the notification WebSocket. `msg` always carries `to` + `type`.
  void Function(Map<String, dynamic> msg)? sendSignal;

  /// Called by the app when a call should be shown to the user (incoming ring
  /// or an outgoing call we just started) so it can push the call screen.
  void Function()? onShowCallUI;

  bool get isActive => state != CallState.idle && state != CallState.ended;

  // Stable id for mirroring this call into the system telecom stack (car / BT
  // answer-hangup). Only one 1:1 call is ever active.
  String get _telecomId => 'dm_${peerId ?? 0}';

  // ── Internals ─────────────────────────────────────────────────────────────
  RTCPeerConnection? _pc;
  MediaStream? _localStream;
  // WEB ONLY: an offscreen renderer that the remote audio stream is attached to
  // so the browser actually plays the friend's voice (web can't auto-play a
  // remote WebRTC track the way native does).
  RTCVideoRenderer? _remoteRenderer;
  RTCSessionDescription? _pendingOffer; // incoming offer awaiting accept
  final List<RTCIceCandidate> _pendingRemote = []; // ICE before remote SDP set
  bool _remoteDescSet = false;
  Timer? _ringTimeout;
  // Set when the user tapped "Accept" on the call notification while the app was
  // KILLED: we launched fresh with no offer in memory, so we ask the caller to
  // re-send it (call_rejoin) and auto-answer the moment it arrives.
  bool _pendingAutoAccept = false;
  Timer? _rejoinTimer;
  // Caller side: have we already rebuilt+re-sent the offer for a killed-app
  // rejoin? Guards against re-sending on every retry (which made the callee
  // reply busy) and against rebuilding the peer more than once.
  bool _reoffered = false;

  // STUN keeps it free for same-network / simple NATs; the TURN entries relay
  // media when a direct path can't be punched (common on cellular). The ICE
  // servers are now fetched from the server (see ice_config.dart) so the TURN
  // relay can be swapped/renewed without rebuilding the app — the same shared
  // config Listen Together uses, so calls and live sessions never drift apart.
  static Future<Map<String, dynamic>> get _iceConfig =>
      IceConfig.instance.servers();

  static const Map<String, dynamic> _offerAnswerConstraints = {
    'mandatory': {'OfferToReceiveAudio': true, 'OfferToReceiveVideo': false},
    'optional': [],
  };

  // ── Outgoing ──────────────────────────────────────────────────────────────
  /// Start calling [peerId]. Returns false if we're already in a call.
  Future<bool> startCall({
    required int peerId,
    required String peerName,
    String? peerAvatar,
    required String myName,
    String? myAvatar,
    String? fallbackPhone,
  }) async {
    if (isActive) return false;
    _reset();
    this.peerId = peerId;
    this.peerName = peerName;
    this.peerAvatar = peerAvatar;
    this.fallbackPhone = fallbackPhone;
    _myName = myName;
    _myAvatar = myAvatar;
    isCaller = true;
    state = CallState.calling;
    endReason = CallEndReason.none;
    outgoing = CallOutgoing.dialing;
    _publish();
    onShowCallUI?.call();
    // Mirror to the system so a car / BT device sees the outgoing call.
    TelecomService.instance.startOutgoing(_telecomId, peerName);

    try {
      // Bounded like accept: a microphone that never opens must end the
      // attempt with a reason, not hang on "Calling…".
      await _createPeer().timeout(const Duration(seconds: 15));
      final offer = await _pc!.createOffer(_offerAnswerConstraints);
      await _pc!.setLocalDescription(offer);
      _signal({
        'type': 'call_offer',
        'sdp': offer.sdp,
        'call_type': 'voice',
        // The caller's own identity, so the callee's ring screen shows who it
        // is (peer_name/peer_avatar on their side = us).
        'caller_name': _myName,
        if (_myAvatar != null) 'caller_avatar': _myAvatar,
      });
      // If nobody picks up in 45s, treat as unanswered and clean up.
      _ringTimeout = Timer(const Duration(seconds: 45), () {
        if (state == CallState.calling) {
          _signal({'type': 'call_cancel'});
          _finish(CallEndReason.unanswered);
        }
      });
      return true;
    } catch (_) {
      _finish(CallEndReason.failed);
      return false;
    }
  }

  // ── Incoming ──────────────────────────────────────────────────────────────
  /// Handle an inbound offer. If we're already busy, auto-reply busy.
  Future<void> _handleOffer(Map<String, dynamic> msg) async {
    final from = _asInt(msg['from']);
    if (from == null) return;
    // Re-offer we requested after accepting from a killed-app notification:
    // wire it up and answer immediately instead of ringing again.
    if (_pendingAutoAccept && from == peerId) {
      _pendingAutoAccept = false;
      _rejoinTimer?.cancel();
      _ringTimeout?.cancel();
      // Keep the name we already show (from the banner — my saved name)
      // unless the offer resolves to a saved name of its own.
      final reg = (msg['caller_name'] ?? peerName).toString();
      final known = _knownAs(msg, from, reg);
      if (known != reg || peerName.isEmpty) peerName = known;
      final av = (msg['caller_avatar'] as String?)?.trim();
      if (av != null && av.isNotEmpty) peerAvatar = av;
      _pendingOffer = RTCSessionDescription(msg['sdp'] as String?, 'offer');
      state = CallState.ringing; // acceptCall() requires ringing + a pending offer
      _publish();
      await acceptCall();
      return;
    }
    if (isActive) {
      // A repeat offer from the peer we're ALREADY in/establishing a call with
      // (the killed-app rejoin handshake can send more than one) is the same
      // call — ignore it. Only a DIFFERENT caller means we're busy.
      if (from == peerId) return;
      sendSignal?.call({'type': 'call_busy', 'to': from});
      return;
    }
    _reset();
    peerId = from;
    peerName = _knownAs(msg, from, (msg['caller_name'] ?? '').toString());
    peerAvatar = (msg['caller_avatar'] as String?)?.trim();
    isCaller = false;
    _pendingOffer = RTCSessionDescription(msg['sdp'] as String?, 'offer');
    state = CallState.ringing;
    endReason = CallEndReason.none;
    _publish();
    onShowCallUI?.call();
    // Ring NOW with the phone's ringtone (the call notification), instead of
    // relying on the push: in the app the offer arrives over the socket, and
    // the push may be late, deduplicated or blocked. Same id as the push's
    // notification, so the two never double up.
    if (kIsWeb) {
      // Web: the ringing screen is in the tab; if the tab is in the
      // background, a browser notification brings me back to answer.
      unawaited(showCallNotification(
          caller: peerName.isEmpty ? 'Someone' : peerName,
          callerId: '$from'));
    }
    if (_androidApp) {
      final who = peerName.isEmpty ? 'Someone' : peerName;
      final since = DateTime.now().millisecondsSinceEpoch;
      unawaited(showCallNotification(caller: who, callerId: '$from'));
      // …and keep bringing it back while it rings (Android tucks a banner
      // away after a few seconds); stops on answer / decline / end. Not while
      // Aluta is on screen — the full call screen is already there.
      unawaited(keepCallBannerUp(
        caller: who,
        callerId: '$from',
        since: since,
        quietWhile: () =>
            WidgetsBinding.instance.lifecycleState ==
            AppLifecycleState.resumed,
      ));
    }
    // Mirror as a system incoming call so a car / BT device can ring + answer it.
    TelecomService.instance.reportIncoming(_telecomId, peerName);
    // Tell the caller our device actually received the call and is ringing NOW,
    // so their screen can show a confirmed "Ringing…" instead of a blind
    // "Calling…". (The caller flips to CallOutgoing.ringing on this.)
    _signal({'type': 'call_ringing'});
    // Auto-miss if we don't answer in 45s.
    _ringTimeout = Timer(const Duration(seconds: 45), () {
      if (state == CallState.ringing) {
        _signal({'type': 'call_decline'});
        _finish(CallEndReason.unanswered);
      }
    });
  }

  /// The user tapped "Accept" on the ringing notification while the app was
  /// KILLED, so we launched with no offer in memory. Show a connecting screen
  /// and ask the caller to re-send their offer; [_handleOffer] auto-answers it.
  void prepareAcceptFromNotification(int callerId, {String? callerName}) {
    if (isActive) return; // a live offer already arrived — nothing to recover
    _reset();
    // The ringing notification may still be up (some OEMs don't honour the
    // action's cancel) — clear it now that we're answering.
    cancelCallNotification();
    // Show who it is while we connect (the banner's name — already my
    // phone-book name), instead of "Aluta call" with a "?".
    final n = (callerName ?? '').trim();
    if (n.isNotEmpty) {
      peerName =
          ContactNames.instance.displayName(userId: callerId, registered: n);
    }
    _beginAcceptViaReoffer(callerId);
  }

  /// The app was opened by tapping the call NOTIFICATION BODY while it was
  /// killed (no offer in memory, and the full-screen intent was blocked — MIUI
  /// etc.). Show the in-app ringing screen so the user can Accept/Decline right
  /// there. Accept then requests the offer (see [acceptCall]); Decline hangs up.
  void showIncomingFromNotification(int callerId, String callerName) {
    if (isActive) {
      onShowCallUI?.call(); // a call is already up — just surface it
      return;
    }
    _reset();
    peerId = callerId;
    peerName = ContactNames.instance
        .displayName(userId: callerId, registered: callerName);
    isCaller = false;
    state = CallState.ringing; // ring UI (Accept/Decline) — but no offer yet
    endReason = CallEndReason.none;
    _publish();
    onShowCallUI?.call();
    // If nobody answers in-app within 45s, clean up.
    _ringTimeout = Timer(const Duration(seconds: 45), () {
      if (state == CallState.ringing) _finish(CallEndReason.unanswered);
    });
  }

  /// Enter "connecting" and pull a fresh offer from the caller (call_rejoin),
  /// retrying until it arrives; [_handleOffer] auto-answers it. Shared by the
  /// killed-app accept paths.
  void _beginAcceptViaReoffer(int callerId) {
    peerId = callerId;
    isCaller = false;
    _pendingAutoAccept = true;
    _reoffered = false;
    state = CallState.connecting;
    endReason = CallEndReason.none;
    _publish();
    onShowCallUI?.call();
    void ask() => _signal({'type': 'call_rejoin'});
    ask();
    _rejoinTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (_pendingAutoAccept && state == CallState.connecting) {
        ask();
      } else {
        _rejoinTimer?.cancel();
      }
    });
    _ringTimeout = Timer(const Duration(seconds: 25), () {
      if (_pendingAutoAccept) {
        _rejoinTimer?.cancel();
        _finish(CallEndReason.failed);
      }
    });
  }

  /// Accept the incoming call (build answer, send it back).
  Future<void> acceptCall() async {
    if (state != CallState.ringing) return;
    _ringTimeout?.cancel();
    cancelCallNotification(); // stop the ringing notification once we answer
    // Rang from a notification body-tap (killed app) → no offer in memory yet.
    // Ask the caller to re-send it and auto-answer on arrival.
    if (_pendingOffer == null) {
      final cid = peerId;
      if (cid == null) {
        _finish(CallEndReason.failed);
        return;
      }
      _beginAcceptViaReoffer(cid);
      return;
    }
    state = CallState.connecting;
    _publish();
    // The user answered: tell the system call first, so Android leaves the
    // "ringing" audio mode and hands the microphone to the call.
    TelecomService.instance.setActive(_telecomId);
    try {
      // Bounded: a microphone that never opens (held by another app) or a
      // stuck negotiation must not leave the callee on "Connecting…" while the
      // caller still sees "Ringing…" — end it clearly on both sides instead.
      await () async {
        await _createPeer();
        await _pc!.setRemoteDescription(_pendingOffer!);
        _remoteDescSet = true;
        await _drainPendingCandidates();
        final answer = await _pc!.createAnswer(_offerAnswerConstraints);
        await _pc!.setLocalDescription(answer);
        _signal({'type': 'call_answer', 'sdp': answer.sdp});
      }()
          .timeout(const Duration(seconds: 15));
    } catch (_) {
      _signal({'type': 'call_end'});
      _finish(CallEndReason.failed);
    }
  }

  /// Reject an incoming call.
  void declineCall() {
    if (state == CallState.ringing) _signal({'type': 'call_decline'});
    _finish(CallEndReason.declined);
  }

  /// Hang up (or cancel a still-ringing outgoing call).
  void hangUp() {
    if (state == CallState.calling) {
      _signal({'type': 'call_cancel'});
    } else if (isActive) {
      _signal({'type': 'call_end'});
    }
    _finish(CallEndReason.hangup);
  }

  // ── Inbound signaling dispatch ────────────────────────────────────────────
  Future<void> onSignal(Map<String, dynamic> msg) async {
    switch (msg['type']) {
      case 'call_offer':
        await _handleOffer(msg);
        break;
      case 'call_answer':
        if (isCaller && _pc != null) {
          _ringTimeout?.cancel();
          state = CallState.connecting;
          _publish();
          await _pc!.setRemoteDescription(
              RTCSessionDescription(msg['sdp'] as String?, 'answer'));
          _remoteDescSet = true;
          await _drainPendingCandidates();
        }
        break;
      case 'call_ice':
        final c = msg['candidate'];
        if (c is Map) {
          final cand = RTCIceCandidate(
            c['candidate'] as String?,
            c['sdpMid'] as String?,
            (c['sdpMLineIndex'] as num?)?.toInt(),
          );
          if (_pc != null && _remoteDescSet) {
            await _pc!.addCandidate(cand);
          } else {
            _pendingRemote.add(cand); // queue until remote SDP is set
          }
        }
        break;
      case 'call_restart':
        // The callee lost its path — re-offer now (also covers us not
        // having noticed the drop yet).
        if (isCaller && _pc != null && state == CallState.connected &&
            _fromPeer(msg)) {
          if (!reconnecting) {
            reconnecting = true;
            _recoverSince = DateTime.now();
            _publish();
            final pc = _pc!;
            _recoverTimer ??= Timer.periodic(
                const Duration(seconds: 4), (_) => _recoverTick(pc));
          }
          unawaited(_iceRestartOffer(_pc!));
        }
        break;
      case 'call_reoffer':
        if (!isCaller && _pc != null && state == CallState.connected &&
            _fromPeer(msg)) {
          try {
            final pc = _pc!;
            await pc.setRemoteDescription(
                RTCSessionDescription(msg['sdp'] as String?, 'offer'));
            await _drainPendingCandidates();
            final answer = await pc.createAnswer(_offerAnswerConstraints);
            await pc.setLocalDescription(answer);
            _signal({'type': 'call_reanswer', 'sdp': answer.sdp});
          } catch (_) {/* the caller retries */}
        }
        break;
      case 'call_reanswer':
        if (isCaller && _pc != null && _fromPeer(msg)) {
          try {
            await _pc!.setRemoteDescription(
                RTCSessionDescription(msg['sdp'] as String?, 'answer'));
            await _drainPendingCandidates();
          } catch (_) {}
        }
        break;
      case 'call_ringing':
        // The callee's device confirmed it's ringing — real ring, not a guess.
        if (isCaller && state == CallState.calling) {
          outgoing = CallOutgoing.ringing;
          _publish();
        }
        break;
      case 'call_rejoin':
        // The callee accepted from a notification but launched fresh: they
        // missed BOTH our original offer AND the ICE candidates we gathered
        // while they were offline (those went to a dead socket). Re-using the
        // old offer/ICE can't connect. So the FIRST time, rebuild the peer so
        // ICE is gathered fresh now that they're online, then re-offer. On any
        // later retry, just re-send that same fresh offer (recovers a dropped
        // packet) — never rebuild again, or reply busy.
        if (isCaller && state == CallState.calling && peerId != null) {
          // They tapped Accept and their app is starting up: don't let our
          // 45 s "no answer" timer cut them off mid-connect — give the
          // answer a fresh 30 s from now.
          _ringTimeout?.cancel();
          _ringTimeout = Timer(const Duration(seconds: 30), () {
            if (state == CallState.calling) {
              _signal({'type': 'call_cancel'});
              _finish(CallEndReason.unanswered);
            }
          });
          if (!_reoffered) {
            _reoffered = true;
            outgoing = CallOutgoing.ringing;
            _publish();
            try {
              await _teardownMedia();
              _remoteDescSet = false;
              _pendingRemote.clear();
              await _createPeer();
              final offer = await _pc!.createOffer(_offerAnswerConstraints);
              await _pc!.setLocalDescription(offer);
              _signal({
                'type': 'call_offer',
                'sdp': offer.sdp,
                'call_type': 'voice',
                'caller_name': _myName,
                if (_myAvatar != null) 'caller_avatar': _myAvatar,
                // The callee is already online (they asked us to rejoin) — this
                // is a re-negotiation, NOT a fresh ring. Flag it so the server
                // doesn't push another ringing notification to their phone.
                'reoffer': true,
              });
            } catch (_) {
              _finish(CallEndReason.failed);
            }
          } else if (_pc != null) {
            final desc = await _pc!.getLocalDescription();
            if (desc != null) {
              _signal({
                'type': 'call_offer',
                'sdp': desc.sdp,
                'call_type': 'voice',
                'caller_name': _myName,
                if (_myAvatar != null) 'caller_avatar': _myAvatar,
                'reoffer': true,
              });
            }
          }
        }
        break;
      case 'call_delivered':
        // Server pushed a ring to the callee's phone (their app was closed). We
        // can't confirm it rang, so show "Ringing their phone…" — but never
        // downgrade a confirmed "ringing" back to this.
        if (isCaller &&
            state == CallState.calling &&
            outgoing != CallOutgoing.ringing) {
          outgoing = CallOutgoing.notified;
          _publish();
        }
        break;
      case 'call_unreachable':
        // Server says the friend is fully offline (no live app, no push token)
        // — the call never rang anywhere. End now with a clear reason instead
        // of ringing out the 45s timeout in silence.
        if (isCaller && state == CallState.calling) {
          _finish(CallEndReason.unreachable);
        }
        break;
      case 'call_decline':
        if (!_fromPeer(msg)) break;
        _finish(CallEndReason.declined);
        break;
      case 'call_busy':
        if (!_fromPeer(msg)) break;
        _finish(CallEndReason.busy);
        break;
      case 'call_cancel':
        if (!_fromPeer(msg)) break;
        _finish(CallEndReason.cancelled);
        break;
      case 'call_end':
        if (!_fromPeer(msg)) break;
        _finish(CallEndReason.hangup);
        break;
    }
  }

  /// The caller the way *I* saved them in my phone book ("My wife"), else the
  /// name they registered — same rule as the chat list and the call banner.
  String _knownAs(Map<String, dynamic> msg, int from, String registered) =>
      ContactNames.instance.displayName(
        phone: (msg['caller_phone'] ?? '').toString().trim().isEmpty
            ? null
            : msg['caller_phone'].toString(),
        userId: from,
        registered: registered,
      );

  /// An end/decline/busy signal only counts from the person we're calling
  /// with — a stray one (an old banner's Decline, a stale socket) must never
  /// end a different call.
  bool _fromPeer(Map<String, dynamic> msg) {
    final f = _asInt(msg['from']);
    return f == null || peerId == null || f == peerId;
  }

  // ── Controls ──────────────────────────────────────────────────────────────
  void toggleMute() {
    muted = !muted;
    for (final t in _localStream?.getAudioTracks() ?? const []) {
      t.enabled = !muted;
    }
    _publish();
  }

  Future<void> toggleSpeaker() async {
    speakerOn = !speakerOn;
    try {
      await Helper.setSpeakerphoneOn(speakerOn);
    } catch (_) {}
    _publish();
  }

  String get elapsedLabel {
    if (connectedAt == null) return '';
    final s = DateTime.now().difference(connectedAt!).inSeconds;
    final m = (s ~/ 60).toString().padLeft(2, '0');
    final ss = (s % 60).toString().padLeft(2, '0');
    return '$m:$ss';
  }

  // ── WebRTC plumbing ───────────────────────────────────────────────────────
  Future<void> _createPeer() async {
    _localStream = await navigator.mediaDevices
        .getUserMedia({'audio': true, 'video': false});
    final pc = await createPeerConnection(await _iceConfig);
    _pc = pc;

    // Web needs a media element to play the remote audio; prepare it up-front.
    if (kIsWeb) {
      final r = RTCVideoRenderer();
      await r.initialize();
      _remoteRenderer = r;
    }

    for (final track in _localStream!.getTracks()) {
      await pc.addTrack(track, _localStream!);
    }

    pc.onIceCandidate = (RTCIceCandidate candidate) {
      if (candidate.candidate == null) return;
      _signal({
        'type': 'call_ice',
        'candidate': {
          'candidate': candidate.candidate,
          'sdpMid': candidate.sdpMid,
          'sdpMLineIndex': candidate.sdpMLineIndex,
        },
      });
    };

    pc.onConnectionState = (RTCPeerConnectionState s) {
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        if (state != CallState.connected) {
          state = CallState.connected;
          connectedAt = DateTime.now();
          // The caller's plan sets how long the call runs (free: 10 min).
          if (isCaller) {
            PlanLimits.instance.startCallClock(connectedAt!, hangUp);
          }
          _publish();
          TelecomService.instance.setActive(_telecomId);
        }
        _onPathBack();
      } else if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        // Before it ever connected: a real failure. Mid-call: try to bring
        // the path back (network switch) before giving up.
        if (state == CallState.connected) {
          _onPathLost(pc);
        } else {
          _finish(CallEndReason.failed);
        }
      } else if (s ==
          RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
        // Give ICE a couple of seconds to recover by itself, then restart.
        Future.delayed(const Duration(seconds: 2), () {
          if (_pc == pc &&
              state == CallState.connected &&
              pc.connectionState ==
                  RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
            _onPathLost(pc);
          }
        });
      }
    };
    // Native plays remote audio automatically. On WEB we must route the remote
    // stream into a media element or the friend's voice is silent — attach it
    // to the renderer created above.
    if (kIsWeb) {
      pc.onTrack = (RTCTrackEvent e) {
        if (e.streams.isNotEmpty) {
          _remoteRenderer?.srcObject = e.streams.first;
        }
      };
    }
  }

  Future<void> _drainPendingCandidates() async {
    for (final c in _pendingRemote) {
      try {
        await _pc?.addCandidate(c);
      } catch (_) {}
    }
    _pendingRemote.clear();
  }

  void _signal(Map<String, dynamic> data) {
    final to = peerId;
    if (to == null) return;
    sendSignal?.call({...data, 'to': to});
  }

  /// End the call for whatever [reason], tear down media, and reset to idle
  /// shortly after so screens can react to the `ended` state first.
  void _finish(CallEndReason reason) {
    if (state == CallState.idle) return;
    PlanLimits.instance.stopCallClock();
    _ringTimeout?.cancel();
    _rejoinTimer?.cancel();
    cancelCallNotification(); // stop any ringing call notification
    endReason = reason;
    state = CallState.ended;
    _stopRecovery();
    reconnecting = false;
    _publish();
    TelecomService.instance.endCall(_telecomId);
    unawaited(_playEndTone());
    _teardownMedia();
    _maybeLogCall();
    // Answered past the fingerprint lock → lock again once the "call ended"
    // screen has had a moment.
    if (lockBypassedForCall) {
      Future<void>.delayed(const Duration(seconds: 3), () {
        if (!isActive && lockBypassedForCall) relockAfterCall?.call();
      });
    }
    // NOTE: we stay in `ended` (not `idle`) so the call screen can show the
    // outcome — and, if the internet call couldn't connect, offer a phone
    // fallback. The screen calls reset() when it's dismissed. `ended` doesn't
    // count as active, so a fresh call can still start meanwhile.
  }

  // Post a call-log entry to the thread so both users see the call in their
  // history. Only the CALLER posts (single source of truth); the message is
  // delivered to the peer like any other, so it shows on both sides. Duration
  // is the connected length in seconds (0 = never connected → no answer/missed).
  void _maybeLogCall() {
    if (_callLogged || !isCaller) return;
    final to = peerId;
    if (to == null) return;
    _callLogged = true;
    final secs = connectedAt != null
        ? DateTime.now().difference(connectedAt!).inSeconds
        : 0;
    // Record the OUTCOME in `content` so the thread can show success /
    // unsuccessful / rejected distinctly (renderer falls back to duration for
    // older logs without this tag).
    final outcome = connectedAt != null ? 'answered' : _outcomeTag(endReason);
    unawaited(
      ApiService()
          .sendMessage(to, outcome,
              messageType: 'call', mediaDuration: secs)
          .catchError((_) => null),
    );
  }

  // Map an end reason to a short outcome tag stored on the call-log message.
  static String _outcomeTag(CallEndReason r) {
    switch (r) {
      case CallEndReason.declined:
        return 'declined';
      case CallEndReason.busy:
        return 'busy';
      case CallEndReason.unreachable:
        return 'unreachable';
      case CallEndReason.failed:
        return 'failed';
      case CallEndReason.cancelled:
      case CallEndReason.hangup:
        return 'cancelled';
      case CallEndReason.unanswered:
      case CallEndReason.none:
        return 'missed';
    }
  }

  /// Return to idle once the UI has finished showing the end state.
  void reset() {
    if (state == CallState.ended || state == CallState.idle) {
      state = CallState.idle;
      _reset();
      peerId = null;
      peerName = '';
      peerAvatar = null;
      fallbackPhone = null;
      isCaller = false;
      _publish();
    }
  }

  Future<void> _teardownMedia() async {
    try {
      for (final t in _localStream?.getTracks() ?? const []) {
        await t.stop();
      }
      await _localStream?.dispose();
    } catch (_) {}
    _localStream = null;
    try {
      await _pc?.close();
    } catch (_) {}
    _pc = null;
    try {
      _remoteRenderer?.srcObject = null;
      await _remoteRenderer?.dispose();
    } catch (_) {}
    _remoteRenderer = null;
    try {
      await Helper.setSpeakerphoneOn(false);
    } catch (_) {}
    // Music after the call: stereo media audio again, not call audio.
    unawaited(TelecomService.instance.resetAudioAfterCall(
        () => isActive || GroupCallService.instance.isActive));
  }

  void _reset() {
    _ringTimeout?.cancel();
    _rejoinTimer?.cancel();
    _stopRecovery();
    reconnecting = false;
    _pendingAutoAccept = false;
    _reoffered = false;
    _pendingOffer = null;
    _pendingRemote.clear();
    _remoteDescSet = false;
    muted = false;
    speakerOn = false;
    connectedAt = null;
    endReason = CallEndReason.none;
    outgoing = CallOutgoing.none;
    _callLogged = false;
  }

  int? _asInt(dynamic v) =>
      v is int ? v : int.tryParse(v?.toString() ?? '');
}
