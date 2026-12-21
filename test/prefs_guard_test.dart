// A computer's settings file cut short must never keep Ozily on its splash.
import 'dart:convert';
import 'dart:io';

import 'package:aluta/services/prefs_guard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  File at(String end) => File('${dir.path}/shared_preferences.json$end');
  setUp(() => dir = Directory.systemTemp.createTempSync('prefs'));
  tearDown(() => dir.deleteSync(recursive: true));

  final whole = jsonEncode({'flutter.isLoggedIn': true, 'flutter.my_user_id': '7'});

  test('a whole file stays as it is, with a copy aside', () {
    at('').writeAsStringSync(whole);
    expect(PrefsGuard.mend(dir), isFalse);
    expect(at('').readAsStringSync(), whole);
    expect(at('.good').readAsStringSync(), whole);
  });

  for (final (what, text) in [
    ('emptied', ''),
    ('cut short', whole.substring(0, 30)),
    ('left as zeros', String.fromCharCodes(List.filled(60, 0))),
  ]) {
    test('$what: the last good copy takes its place', () {
      at('').writeAsStringSync(whole);
      PrefsGuard.mend(dir);
      at('').writeAsStringSync(text);
      expect(PrefsGuard.mend(dir), isTrue);
      expect(at('').readAsStringSync(), whole);
      expect(at('.broken').readAsStringSync(), text);
    });
  }

  test('no good copy yet: a fresh start, nothing to trip over', () {
    at('').writeAsStringSync('{"a":');
    expect(PrefsGuard.mend(dir), isTrue);
    expect(at('').existsSync(), isFalse);
    expect(PrefsGuard.mend(dir), isFalse);
  });

  test('the copy keeps up while open, and skips a save under way', () {
    at('').writeAsStringSync(whole);
    PrefsGuard.mend(dir);
    at('').writeAsStringSync('{"a":1}');
    expect(PrefsGuard.copyAside(dir), isTrue);
    expect(at('.good').readAsStringSync(), '{"a":1}');
    at('').writeAsStringSync('{"a":');
    expect(PrefsGuard.copyAside(dir), isFalse);
    expect(at('.good').readAsStringSync(), '{"a":1}');
  });
}
