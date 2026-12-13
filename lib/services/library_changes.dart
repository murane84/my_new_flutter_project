import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Asks Android whether the phone's music library or address book changed
/// since Ozily last read it (LibraryChanges.kt) — a tiny "stamp" that moves
/// on any change. Same stamp → nothing to re-read. Null when the phone can't
/// tell (older Android, no permission, not Android): then the caller reads
/// as before.
class LibraryChanges {
  LibraryChanges._();

  static const _ch = MethodChannel('aluta/library_changes');

  static bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// The music library's stamp (Android 11+).
  static Future<String?> media() => _ask('mediaStamp');

  /// The address book's stamp (needs the contacts permission).
  static Future<String?> contacts() => _ask('contactsStamp');

  static Future<String?> _ask(String m) async {
    if (!_android) return null;
    try {
      final v = await _ch.invokeMethod<String>(m);
      return (v == null || v.isEmpty) ? null : v;
    } catch (_) {
      return null;
    }
  }
}
