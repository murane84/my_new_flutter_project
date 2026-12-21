import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../e2ee/seal_media.dart';

/// What the memory backup keeps, by kind (KINDS in backup_media.py).
/// Voice notes are for everyone; the rest comes with a plan.
const mediaBackupKinds = ['voice', 'photo', 'video', 'song', 'file'];

/// The memory backup's keys and names, all made from the person's recovery
/// key — so nothing about a file has to be written down anywhere: a restored
/// phone knows each chat's media addresses (they're in the chats' backup) and
/// works out the same names and keys again.
///
/// A file's name on the server ([fidOf], 64 hex characters):
///  - the first 16 tell which recovery key it belongs to ([tag]);
///  - the other 48 are a keyed hash of the media's own identity. The server
///    can't tell which message it was, nor that two people keep the same file.
class MediaBackupKeys {
  MediaBackupKeys._(this._names, this._files, this.tag);

  final SecretKey _names;
  final SecretKey _files;

  /// Which recovery key: the start of every name made with it.
  final String tag;

  static final _hmac = Hmac.sha256();

  static Future<MediaBackupKeys> from(List<int> recovery) async {
    Future<SecretKey> make(String what) =>
        Hkdf(hmac: _hmac, outputLength: 32).deriveKey(
            secretKey: SecretKey(recovery),
            info: utf8.encode('AlutaMediaBackup v1 $what'),
            nonce: const []);
    final names = await make('names');
    final files = await make('files');
    final t = await _hmac.calculateMac(utf8.encode('tag'), secretKey: names);
    return MediaBackupKeys._(names, files, _hex(t.bytes).substring(0, 16));
  }

  /// The name on the server of the media called [id] ([idOf]).
  Future<String> fidOf(String id) async {
    final m = await _hmac.calculateMac(utf8.encode(id), secretKey: _names);
    return tag + _hex(m.bytes).substring(0, 48);
  }

  /// The key that locks the file named [fid] (each file has its own).
  Future<Uint8List> keyFor(String fid) async => Uint8List.fromList(
      (await _hmac.calculateMac(utf8.encode(fid), secretKey: _files)).bytes);

  /// Does the file named [fid] belong to this recovery key?
  bool owns(String fid) => fid.startsWith(tag);

  /// What a media address stands for, the same on every device: the file's
  /// own key when it was sent sealed, else its address on Ozily's server.
  /// Null for anything that isn't ours to keep (a GIF from the web).
  static String? idOf(String? url) {
    if (url == null || url.isEmpty) return null;
    final key = SealMedia.keyOf(url);
    if (key != null) return 'k:${base64Url.encode(key)}';
    final plain = SealMedia.bare(url).split('?').first;
    for (final part in const ['/attachments/', '/media/']) {
      final i = plain.indexOf(part);
      if (i >= 0 && plain.length > i + part.length) {
        return 'p:${plain.substring(i)}';
      }
    }
    return null;
  }

  /// A message's media, by kind; null when it has none worth keeping.
  static String? kindOf(Map<String, dynamic> m) {
    final mime = '${m['media_mime'] ?? ''}'.toLowerCase();
    switch ('${m['message_type'] ?? ''}') {
      case 'audio' || 'voice':
        return 'voice';
      case 'image':
        return 'photo';
      case 'video':
        return 'video';
      case 'song':
        return 'song';
      case 'file':
        return 'file';
    }
    // A secret heart carries any of them.
    if (mime.startsWith('image/')) return 'photo';
    if (mime.startsWith('video/')) return 'video';
    if (mime.startsWith('audio/')) {
      return '${m['media_name'] ?? ''}'.startsWith('heart_voice')
          ? 'voice'
          : 'song';
    }
    return null;
  }

  static String _hex(List<int> b) =>
      b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
}

/// "3.2 GB", "640 MB", "12 KB".
String bytesText(int n) {
  const kb = 1024, mb = kb * 1024, gb = mb * 1024;
  String one(double v) =>
      v >= 100 || v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);
  if (n >= gb) return '${one(n / gb)} GB';
  if (n >= mb) return '${one(n / mb)} MB';
  if (n <= 0) return '0 MB';
  return '${(n / kb).ceil()} KB';
}
