// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use
import 'dart:async';
import 'dart:html' as html;

/// Whether this browser can listen (Chrome, Edge and Safari can; Firefox not).
bool get canDictate => html.SpeechRecognition.supported;

/// Listens once in [lang] ('sw-TZ', 'en-US') and gives what was said, or
/// null (nothing heard, no microphone permission, or not supported). The
/// browser does the recognition; Aluta keeps no audio.
Future<String?> dictate(String lang) {
  if (!canDictate) return Future.value(null);
  final done = Completer<String?>();
  final r = html.SpeechRecognition()
    ..lang = lang
    ..continuous = false
    ..interimResults = false
    ..maxAlternatives = 1;
  String? heard;
  r.onResult.listen((e) {
    final results = e.results;
    if (results == null || results.isEmpty) return;
    final alt = results.last.item(0);
    heard = alt.transcript;
  });
  void finish() {
    if (!done.isCompleted) done.complete(heard);
  }
  r.onEnd.listen((_) => finish());
  r.onError.listen((e) {
    // The microphone refused: say so, not "didn't catch that".
    final why = e is html.SpeechRecognitionError ? (e.error ?? '') : '';
    if ((why == 'not-allowed' || why == 'service-not-allowed' || why == 'audio-capture') &&
        !done.isCompleted) {
      done.completeError(UnsupportedError('Microphone not allowed'));
      return;
    }
    finish();
  });
  // Never wait forever.
  Timer(const Duration(seconds: 15), () {
    try {
      r.stop();
    } catch (_) {}
    finish();
  });
  try {
    r.start();
  } catch (_) {
    finish();
  }
  return done.future;
}
