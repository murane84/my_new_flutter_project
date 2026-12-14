import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

import '../utils/prefs_now.dart';
import 'desktop_sound.dart';

/// Ozily's sound logo: three warm notes — up, up, and settling home with a
/// soft low note beneath — as the red dot lands on the splash. Only on the
/// full opening, only while "Message tones" is on, and it plays as a quiet
/// system sound: it never pauses your music, and a phone on silent stays
/// silent. Not on the web (browsers block sound
/// before a tap), and not on iPhone yet: there a sound's settings apply to
/// the whole app and could change how your music plays.
class OpeningChime {
  OpeningChime._();

  static AudioPlayer? _player;
  static bool _ready = false;
  // Computers play it through just_audio (see DesktopSound).
  static DesktopSound? _desk;
  static int _deskGen = 0; // bumped by release(): a late load is let go
  static bool _deskLoading = false;
  static bool get _onDesktop =>
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.linux;

  static bool get allowed =>
      !kIsWeb &&
      defaultTargetPlatform != TargetPlatform.iOS &&
      (prefsNow?.getBool('message_tones') ?? true);

  /// Load the sound ahead of the moment, so it lands on time.
  static Future<void> prepare() async {
    if (!allowed || _player != null || _desk != null || _deskLoading) return;
    if (_onDesktop) {
      _deskLoading = true;
      final gen = _deskGen;
      try {
        final d = await DesktopSound.load('sounds/chime.wav', volume: 0.55);
        if (gen != _deskGen) {
          await d?.dispose(); // the splash already finished
        } else {
          _desk = d;
        }
      } finally {
        _deskLoading = false;
      }
      return;
    }
    final p = AudioPlayer();
    _player = p;
    // The quiet-system-sound part only exists on phones; elsewhere it's
    // skipped and the chime still plays.
    try {
      await p.setAudioContext(AudioContext(
        android: const AudioContextAndroid(
          usageType: AndroidUsageType.assistanceSonification,
          contentType: AndroidContentType.sonification,
          audioFocus: AndroidAudioFocus.none,
        ),
      ));
    } catch (_) {}
    try {
      await p.setReleaseMode(ReleaseMode.stop);
      await p.setVolume(0.55);
      await p.setSource(AssetSource('sounds/chime.wav'));
      // The splash may have closed (and let this player go) meanwhile.
      if (identical(_player, p)) _ready = true;
    } catch (_) {
      if (identical(_player, p)) _ready = false;
    }
  }

  static void play() {
    if (_desk != null) {
      if (allowed) _desk!.play();
      return;
    }
    final p = _player;
    if (!_ready || p == null || !allowed) return;
    p.resume().catchError((_) {});
  }

  /// Let the player go once the splash is done with it.
  static void release() {
    _deskGen++;
    final d = _desk;
    _desk = null;
    if (d != null) {
      Future.delayed(const Duration(seconds: 2), d.dispose);
    }
    final p = _player;
    _player = null;
    _ready = false;
    if (p == null) return;
    // Give a playing chime time to finish before it's released.
    Future.delayed(const Duration(seconds: 2), () => p.dispose());
  }
}
