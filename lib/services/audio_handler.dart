import 'dart:io';
import 'dart:typed_data';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

import '../screens/home_page.dart' show playbackBus;

/// A lightweight [BaseAudioHandler] that acts purely as the media-session layer:
/// it does NOT own the AudioPlayer (that stays in MusicControls). Instead it
///   • forwards hardware / notification media-button events (car Bluetooth,
///     steering wheel, headset, lock screen) to the app's [playbackBus], and
///   • mirrors the player's current state into a media notification, whose
///     foreground service keeps the app alive (and online) while music plays.
class AlutaAudioHandler extends BaseAudioHandler {
  String? _lastId;

  @override
  Future<void> play() async => playbackBus.onPlay?.call();

  @override
  Future<void> pause() async => playbackBus.onPause?.call();

  @override
  Future<void> skipToNext() async => playbackBus.onNext?.call();

  @override
  Future<void> skipToPrevious() async => playbackBus.onPrev?.call();

  // The ❤ on the card.
  @override
  Future<dynamic> customAction(String name,
      [Map<String, dynamic>? extras]) async {
    if (name == 'like') playbackBus.onToggleLike?.call();
  }

  static const MediaControl _like = MediaControl(
    androidIcon: 'drawable/ic_np_fav',
    label: 'Like',
    action: MediaAction.custom,
    customAction: CustomMediaAction(name: 'like'),
  );
  static const MediaControl _liked = MediaControl(
    androidIcon: 'drawable/ic_np_fav_on',
    label: 'Unlike',
    action: MediaAction.custom,
    customAction: CustomMediaAction(name: 'like'),
  );

  @override
  Future<void> seek(Duration position) async =>
      playbackBus.onSeekTo?.call(position);

  @override
  Future<void> stop() async {
    playbackBus.onPause?.call();
    _sentSig = null; // the next update after a stop always goes out
    playbackState.add(playbackState.value.copyWith(
      playing: false,
      processingState: AudioProcessingState.idle,
    ));
    await super.stop();
  }

  // Song → its cover (the file's own, or the one found online), so the lock
  // screen shows the same picture as the player. Kept small.
  final Map<String, Uri> _artFor = <String, Uri>{};

  bool hasArt(String id) => _artFor.containsKey(id);

  /// The song's OWN cover (bytes read from the file): saved once as a small
  /// image the system can always open — a content:// audio uri showed as
  /// Android's plain music note on many phones. Old covers are pruned.
  Future<void> setArtBytes(String id, int key, Uint8List bytes) async {
    if (bytes.isEmpty) return;
    try {
      final dir = Directory('${(await getTemporaryDirectory()).path}/covers');
      if (!await dir.exists()) await dir.create(recursive: true);
      final file = File('${dir.path}/$key.jpg');
      if (!await file.exists() || await file.length() != bytes.length) {
        await file.writeAsBytes(bytes, flush: true);
        // Keep the folder small: the 40 newest covers.
        final all = dir.listSync().whereType<File>().toList()
          ..sort((a, b) =>
              b.statSync().modified.compareTo(a.statSync().modified));
        for (final old in all.skip(40)) {
          try {
            old.deleteSync();
          } catch (_) {}
        }
      }
      setArt(id, Uri.file(file.path));
    } catch (_) {}
  }

  /// The cover for song [id]; applied now if it's the song showing.
  void setArt(String id, Uri art) {
    if (_artFor.length > 64) _artFor.remove(_artFor.keys.first);
    _artFor[id] = art;
    final mi = mediaItem.value;
    if (mi != null && mi.id == id && mi.artUri != art) {
      mediaItem.add(mi.copyWith(artUri: art));
    }
  }

  // The last state sent to the system (see [updateFromPlayer]).
  String? _sentSig;
  DateTime? _sentAt;
  Duration _sentPos = Duration.zero;

  /// Push the player's current state so the media notification / car display
  /// stays accurate and its buttons keep working. Called by MusicControls.
  void updateFromPlayer({
    required String id,
    required String title,
    required String artist,
    required bool playing,
    required Duration position,
    Duration? duration,
    bool buffering = false,
    String? line, // the one smart line under the artist (album slot)
    bool? liked, // null → no ❤ (e.g. a Listen Together song)
  }) {
    if (id != _lastId) {
      _lastId = id;
      _sentSig = null; // a new song: its state always goes out
      mediaItem.add(MediaItem(
        id: id,
        title: title.isEmpty ? 'Ozily' : title,
        artist: artist.isEmpty ? 'Ozily' : artist,
        album: line,
        duration: duration,
        // The song's cover when we know it (see [setArt]); else the Aluta
        // logo instead of Android's generic music-note placeholder.
        artUri: _artFor[id] ?? _notificationArtUri,
      ));
    } else {
      final mi = mediaItem.value;
      if (mi != null &&
          ((duration != null && mi.duration != duration) ||
              (mi.album ?? '') != (line ?? '') ||
              mi.title != (title.isEmpty ? 'Ozily' : title) ||
              mi.artist != (artist.isEmpty ? 'Ozily' : artist))) {
        mediaItem.add(mi.copyWith(
          duration: duration ?? mi.duration,
          // (copyWith keeps a null; '' clears a line that no longer applies)
          album: line ?? '',
          title: title.isEmpty ? 'Ozily' : title,
          artist: artist.isEmpty ? 'Ozily' : artist,
        ));
      }
    }

    // The system works the lock-screen position out by itself from the last
    // one sent (position + time + speed), so a playing song needs no update
    // while it simply plays on. Sending one on every position tick (5 a
    // second) rebuilt the media notification each time on Android's main
    // thread — over a long listen the app stuttered and Android stopped it.
    // Only a real change goes through: play / pause, buffering, the ❤, or
    // the position jumping (a seek, a new song) away from where it should be.
    final sig = '$playing|$buffering|$liked';
    final now = DateTime.now();
    final last = _sentAt;
    if (sig == _sentSig && last != null) {
      final expected = playing
          ? _sentPos + now.difference(last) * playbackState.value.speed
          : _sentPos;
      final drift = (position - expected).inMilliseconds.abs();
      if (drift < (playing ? 1500 : 400)) return;
    }
    _sentSig = sig;
    _sentAt = now;
    _sentPos = position;
    playbackState.add(playbackState.value.copyWith(
      controls: [
        MediaControl.skipToPrevious,
        if (playing) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
        if (liked != null) liked ? _liked : _like,
      ],
      systemActions: const {MediaAction.seek},
      androidCompactActionIndices: const [0, 1, 2],
      processingState: buffering
          ? AudioProcessingState.buffering
          : AudioProcessingState.ready,
      playing: playing,
      updatePosition: position,
    ));
  }
}

/// Non-null once [initAudioService] succeeds. Null on platforms/without a media
/// session (web/desktop, or if init fails) — callers must null-check.
AlutaAudioHandler? audioHandler;

/// Cached file URI of the app logo, copied out of the bundle once so
/// audio_service can load it as the media-notification artwork — it needs a
/// real file URI, not an `assets/...` path. Null until [_prepareNotificationArt]
/// has run (and stays null on any platform where the copy fails).
Uri? _notificationArtUri;

Future<void> _prepareNotificationArt() async {
  if (_notificationArtUri != null) return;
  try {
    final dir = await getApplicationSupportDirectory();
    final file = File('${dir.path}/aluta_notification_art.png');
    if (!await file.exists()) {
      final data = await rootBundle.load('assets/images/logo.png');
      await file.writeAsBytes(data.buffer.asUint8List(), flush: true);
    }
    _notificationArtUri = Uri.file(file.path);
  } catch (_) {
    // No artwork — the notification just falls back to the default glyph.
  }
}

/// Initialise the media session. Wrapped so a failure (e.g. on a platform that
/// doesn't support it) can never stop the app from launching.
Future<void> initAudioService() async {
  try {
    await _prepareNotificationArt();
    audioHandler = await AudioService.init(
      builder: () => AlutaAudioHandler(),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.aluta.playback',
        androidNotificationChannelName: 'Ozily playback',
        // Clean monochrome glyph instead of the colored logo (which Android
        // was showing as a small duplicate copy on the notification).
        androidNotificationIcon: 'drawable/ic_notification',
        // NOTE: androidNotificationOngoing must be false here because
        // androidStopForegroundOnPause is false. audio_service asserts that an
        // "ongoing" (non-dismissable) notification is only valid when the
        // foreground service is stopped on pause; combining ongoing:true with
        // stopForegroundOnPause:false is disallowed. We prioritise keeping the
        // service alive when paused (below) over making the notification
        // non-dismissable.
        androidNotificationOngoing: false,
        // Keep the foreground service alive even when paused — so a live
        // session (or backgrounded playback) is never killed when the user
        // switches to another app. The notification stays until stopped.
        androidStopForegroundOnPause: false,
      ),
    );
  } catch (_) {
    audioHandler = null;
  }
}
