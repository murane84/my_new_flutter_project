// A power cut in the middle of a save must not cost a computer its 🔒 keys.
import 'dart:io';

import 'package:aluta/utils/keys_guard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  File at(String end) => File('${dir.path}/${KeysGuard.fileName}$end');
  setUp(() => dir = Directory.systemTemp.createTempSync('keys'));
  tearDown(() => dir.deleteSync(recursive: true));

  // Like the plugin: no file reads as nothing kept; one that doesn't open is
  // deleted, then it throws.
  Future<void> probe() async {
    if (!at('').existsSync()) return;
    if (!at('').readAsStringSync().startsWith('ok')) {
      at('').deleteSync();
      throw const FormatException();
    }
  }

  test('one that opens gets a copy, and later saves too', () async {
    at('').writeAsStringSync('ok 1');
    final g = KeysGuard(dir);
    await g.open(probe);
    expect(at('.good').readAsStringSync(), 'ok 1');
    at('').writeAsStringSync('ok 2');
    await g.keep();
    expect(at('.good').readAsStringSync(), 'ok 2');
  });

  for (final (what, bytes) in [
    ('emptied', <int>[]),
    ('left as zeros', List.filled(300, 0)),
    ('cut short', [1, 2, 3]),
  ]) {
    test('$what: the last good copy takes its place', () async {
      at('.good').writeAsStringSync('ok 1');
      at('').writeAsBytesSync(bytes);
      await KeysGuard(dir).open(probe);
      expect(at('').readAsStringSync(), 'ok 1');
      expect(at('.good').readAsStringSync(), 'ok 1');
    });
  }

  test('deleted by an earlier run: back too', () async {
    at('.good').writeAsStringSync('ok 1');
    await KeysGuard(dir).open(probe);
    expect(at('').readAsStringSync(), 'ok 1');
  });

  test('neither opens: the copy is kept under another name', () async {
    at('.good').writeAsStringSync('no');
    at('').writeAsStringSync('no');
    await KeysGuard(dir).open(probe);
    expect(at('.damaged').readAsStringSync(), 'no');
    expect(at('.good').existsSync(), isFalse);
  });

  test('a new computer: nothing to do', () async {
    await KeysGuard(dir).open(probe);
    expect(dir.listSync(), isEmpty);
  });

  test('never copied in the middle of a save', () async {
    at('').writeAsStringSync('ok 1');
    final g = KeysGuard(dir);
    await g.open(probe);
    g.busy = () => true;
    at('').writeAsStringSync('ok h');
    await g.keep();
    expect(at('.good').readAsStringSync(), 'ok 1');
  });
}
