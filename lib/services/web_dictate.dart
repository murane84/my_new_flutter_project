// Speech to text for the Wallet Diary's quick entry: the browser's own
// speech recognition on the web (Chrome, Edge, Safari); elsewhere none yet,
// so the microphone button doesn't show.
export 'web_dictate_stub.dart' if (dart.library.html) 'web_dictate_web.dart';
