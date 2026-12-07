import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// Speech to text for the Wallet Diary's quick entry on Android and Windows
/// (the web uses the browser's own, see web_dictate.dart). The phone's or
/// computer's recognition does the listening; Aluta keeps no audio.
bool get nativeDictation =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.windows);

final _stt = SpeechToText();
bool? _ready;
Completer<String?>? _waiting;
String _heard = '';

void _finish() {
  final w = _waiting;
  _waiting = null;
  if (w != null && !w.isCompleted) w.complete(_heard.trim().isEmpty ? null : _heard.trim());
}

/// Listens once in [lang] ('sw-TZ', 'en-US') — the closest language the
/// device has — and gives what was said, or null (nothing heard, no
/// Throws [UnsupportedError] when it can't listen at all (microphone
/// refused, no recognition on this device).
Future<String?> nativeDictate(String lang) async {
  if (!nativeDictation) return null;
  try {
    _ready ??= await _stt.initialize(
      onStatus: (s) {
        if (s == SpeechToText.doneStatus || s == SpeechToText.notListeningStatus) _finish();
      },
      onError: (_) => _finish(),
    );
  } catch (_) {
    _ready = false;
  }
  if (_ready != true) {
    _ready = null; // ask again next time (permission may be given later)
    throw UnsupportedError('No microphone permission or speech recognition');
  }
  // The language: exactly, else the same language anywhere, else default.
  String? localeId;
  try {
    final want = lang.replaceAll('-', '_').toLowerCase();
    final base = want.split('_').first;
    final all = await _stt.locales();
    for (final l in all) {
      if (l.localeId.toLowerCase() == want) localeId = l.localeId;
    }
    localeId ??= all.where((l) => l.localeId.toLowerCase().startsWith(base)).firstOrNull?.localeId;
  } catch (_) {}
  _finish(); // an earlier listen still waiting
  _heard = '';
  final done = _waiting = Completer<String?>();
  try {
    await _stt.listen(
      onResult: (SpeechRecognitionResult r) {
        _heard = r.recognizedWords;
        if (r.finalResult) _finish();
      },
      listenOptions: SpeechListenOptions(
        localeId: localeId,
        listenFor: const Duration(seconds: 15),
        pauseFor: const Duration(seconds: 3),
        partialResults: false,
        cancelOnError: true,
      ),
    );
  } catch (_) {
    _finish();
  }
  // Never wait forever.
  return done.future.timeout(const Duration(seconds: 20), onTimeout: () {
    try {
      _stt.stop();
    } catch (_) {}
    return _heard.trim().isEmpty ? null : _heard.trim();
  });
}
