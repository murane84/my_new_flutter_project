import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:just_audio/just_audio.dart' as ja;
import 'package:path_provider/path_provider.dart';

/// A short sound effect on a computer, played through just_audio (the same
/// engine as the music player). The audioplayers engine on Windows sends its
/// events from a background thread, which Flutter warns "may result in data
/// loss or crashes" — and it was in use the moment a message tone played.
class DesktopSound {
  DesktopSound._(this._p);
  final ja.AudioPlayer _p;

  static final Map<String, Future<String?>> _files = {};

  /// The asset copied once to a temp file (desktop players read files).
  static Future<String?> _fileFor(String asset) =>
      _files[asset] ??= () async {
        try {
          final data = await rootBundle.load('assets/$asset');
          final dir = await getTemporaryDirectory();
          final f = File(
              '${dir.path}${Platform.pathSeparator}ozily_${asset.replaceAll('/', '_')}');
          if (!await f.exists() || await f.length() != data.lengthInBytes) {
            await f.writeAsBytes(
                data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
                flush: true);
          }
          return f.path;
        } catch (_) {
          return null;
        }
      }();

  static Future<DesktopSound?> load(String asset,
      {double volume = 0.6, bool loop = false}) async {
    final path = await _fileFor(asset);
    if (path == null) return null;
    final p = ja.AudioPlayer();
    try {
      await p.setFilePath(path);
      await p.setVolume(volume);
      if (loop) await p.setLoopMode(ja.LoopMode.one);
      return DesktopSound._(p);
    } catch (_) {
      await p.dispose();
      return null;
    }
  }

  /// From the top, without waiting for it to finish (play() completes only
  /// at the end of the sound).
  void play() {
    _p.seek(Duration.zero).then((_) => _p.play()).catchError((_) {});
  }

  Future<void> stop() => _p.stop().catchError((_) {});

  Future<void> dispose() => _p.dispose();
}
