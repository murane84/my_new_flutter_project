// 🔒 The memory backup's names and keys: a restored phone must work out
// exactly the same ones from the recovery key, and nobody else may.
import 'dart:io';

import 'package:aluta/e2ee/seal_media.dart';
import 'package:aluta/services/media_backup_keys.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final recovery = List<int>.generate(32, (i) => i);
  final other = List<int>.generate(32, (i) => 255 - i);
  final fileKey = List<int>.generate(32, (i) => i * 3 % 256);

  test('the same recovery key gives the same names and keys', () async {
    final a = await MediaBackupKeys.from(recovery);
    final b = await MediaBackupKeys.from(recovery);
    final id = MediaBackupKeys.idOf('/attachments/abc')!;
    final fid = await a.fidOf(id);
    expect(await b.fidOf(id), fid);
    expect(await b.keyFor(fid), await a.keyFor(fid));
    // What the server accepts as a name.
    expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(fid), isTrue);
    expect(a.owns(fid), isTrue);
  });

  test('another recovery key shares nothing with it', () async {
    final a = await MediaBackupKeys.from(recovery);
    final c = await MediaBackupKeys.from(other);
    final fid = await a.fidOf('p:/attachments/abc');
    expect(c.owns(fid), isFalse);
    expect(await c.fidOf('p:/attachments/abc'), isNot(fid));
    expect(await c.keyFor(fid), isNot(await a.keyFor(fid)));
  });

  // Names already on the server must never change with an update.
  test('names stay as they were', () async {
    final a = await MediaBackupKeys.from(recovery);
    expect(await a.fidOf('p:/attachments/abc'), '636fc19708fe690cb922010ca5eb68ffcc7a2e9a376674b324348cbe7e8febba');
  });

  test('one file has one identity, however its address is written', () {
    final sealed = SealMedia.withKey('/attachments/abc', fileKey);
    expect(MediaBackupKeys.idOf(sealed),
        MediaBackupKeys.idOf('https://x.co$sealed'));
    // (A deleted message hands over only the key.)
    expect(MediaBackupKeys.idOf(SealMedia.withKey('/', fileKey)),
        MediaBackupKeys.idOf(sealed));
    expect(MediaBackupKeys.idOf('https://x.co/attachments/abc?token=1'),
        'p:/attachments/abc');
    expect(MediaBackupKeys.idOf('https://media.giphy.com/a/giphy.gif'), isNull);
    expect(MediaBackupKeys.idOf(null), isNull);
  });

  test('what a message carries', () {
    String? kind(String type, [String mime = '', String name = '']) =>
        MediaBackupKeys.kindOf(
            {'message_type': type, 'media_mime': mime, 'media_name': name});
    expect(kind('audio'), 'voice');
    expect(kind('image'), 'photo');
    expect(kind('song', 'audio/mpeg'), 'song');
    expect(kind('heart', 'audio/mp4', 'heart_voice_1.m4a'), 'voice');
    expect(kind('heart', 'audio/mpeg', 'Our song.mp3'), 'song');
    expect(kind('heart', 'video/mp4'), 'video');
    expect(kind('text'), isNull);
  });

  test('a locked file is exactly the size asked room for, and opens again',
      () async {
    final keys = await MediaBackupKeys.from(recovery);
    final fid = await keys.fidOf('p:/attachments/abc');
    final dir = await Directory.systemTemp.createTemp('mb');
    try {
      for (final n in [0, 1, 65535, 65536, 65537, 200000]) {
        final src = File('${dir.path}/a')
          ..writeAsBytesSync([for (var i = 0; i < n; i++) i * 7 % 256]);
        await SealMedia.sealFile(src.path, '${dir.path}/b',
            withKey: await keys.keyFor(fid));
        expect(File('${dir.path}/b').lengthSync(), SealMedia.sealedSize(n));
        await SealMedia.openFile(
            '${dir.path}/b', '${dir.path}/c', await keys.keyFor(fid));
        expect(File('${dir.path}/c').readAsBytesSync(), src.readAsBytesSync());
      }
    } finally {
      dir.deleteSync(recursive: true);
    }
  });

  test('sizes read well', () {
    expect(bytesText(0), '0 MB');
    expect(bytesText(200 * 1024 * 1024), '200 MB');
    expect(bytesText(5 * 1024 * 1024 * 1024), '5 GB');
    expect(bytesText((3.25 * 1024 * 1024 * 1024).round()), '3.3 GB');
    expect(bytesText(900), '1 KB');
  });
}
