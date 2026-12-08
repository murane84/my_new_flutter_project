import 'dart:io';

import 'package:coin_core/coin_core.dart'
    show ParsedMessage, SmsKind, parseMessage, parseReceipt, parseUnknownMoneySms;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:pochi/pochi.dart' as pochi;

import '../screens/token_helper.dart' show mediaAuthHeaders;
import 'media_store.dart';
import 'receipt_reader.dart';
import 'wallet_lock.dart';

/// "Send to Wallet Diary" from a chat message (DM or group) or an Our Space
/// moment, and anything else that hands money paperwork to My Wallet Diary.
///
/// A text (say an M-Pesa SMS someone sent you) is read like pasted text; a
/// photo, screenshot or PDF like "Scan receipt". Home shows the Wallet Diary
/// layer ([showWallet]) and the Diary takes it from there — nothing is
/// uploaded, and the same receipt is never recorded twice.
class WalletForward {
  WalletForward._();

  /// Set by Home: close whatever is open and show the Wallet Diary.
  static void Function()? showWallet;

  static bool get ready => showWallet != null;

  /// Text worth offering to a Wallet Diary: it carries an amount (a money
  /// SMS, "chips mayai 3500") — not every "habari" in a chat.
  static bool looksLikeMoney(String text) {
    final t = text.trim();
    if (t.isEmpty || t.length > 1500) return false;
    return RegExp(r'\d[\d,.]{2,}|\d+\s*[kK]\b').hasMatch(t);
  }

  /// Photos and PDFs can be read on this device (Windows, Android).
  static bool get readsFiles => ready && !kIsWeb && receiptReaderAvailable;

  /// A photo can be read here: Windows and Android, and the web (in the
  /// browser). PDFs: [readsFiles] only.
  static bool get readsPhotos => readsFiles || (ready && kIsWeb);

  /// A chat / Our Space attachment at [url] (🔒 opened on this device when
  /// sealed) → My Wallet Diary, read like "Scan receipt". False when it
  /// couldn't be fetched or isn't a photo / PDF readable here.
  static Future<bool> sendUrl(String url) async {
    if (kIsWeb) {
      if (!readsPhotos) return false;
      final b = await MediaStore.instance.bytes(url, mediaAuthHeaders(url));
      if (b == null || _kind(b.take(16).toList()) == null || _kind(b.take(16).toList()) == 'pdf') {
        return false;
      }
      // Read once the Wallet Diary is unlocked (it asks as it opens).
      WalletLock.instance.whenOpen(() => pochi.Pochi.scanPhotoBytes(b, 'receipt.jpg'));
      showWallet?.call();
      return true;
    }
    final f = await MediaStore.instance.getFile(url, mediaAuthHeaders(url));
    return f != null && await file(f);
  }

  /// The money in a chat / Our Space attachment at [url] (a receipt photo,
  /// or a PDF where it can be read), for a shared wallet's entry.
  static Future<ParsedMessage?> moneyFromUrl(String url) async {
    if (kIsWeb) {
      final b = await MediaStore.instance.bytes(url, mediaAuthHeaders(url));
      if (b == null) return null;
      final k = _kind(b.take(16).toList());
      if (k == null || k == 'pdf') return null;
      final text = await pochi.readReceiptBytes(b, 'receipt.$k');
      return text == null ? null : moneyFrom(text: text);
    }
    final f = await MediaStore.instance.getFile(url, mediaAuthHeaders(url));
    return f == null ? null : moneyFrom(file: f);
  }

  static void text(String text) {
    final t = text.trim();
    if (t.isEmpty || !ready) return;
    WalletLock.instance.whenOpen(() => pochi.Pochi.readSharedText(t));
    showWallet?.call();
  }

  /// [f]: a photo, screenshot or PDF on this device (its kind is read from
  /// its first bytes — chat and Space files don't always carry a name).
  /// False when it isn't one the Wallet Diary can read.
  static Future<bool> file(File f) async {
    if (!readsFiles) return false;
    final head = <int>[];
    await for (final chunk in f.openRead(0, 16)) {
      head.addAll(chunk);
    }
    final ext = _kind(head);
    if (ext == null) return false;
    final sep = Platform.pathSeparator;
    final dir = Directory('${Directory.systemTemp.path}${sep}aluta_wallet');
    await dir.create(recursive: true);
    _tidy(dir);
    final out = File(
        '${dir.path}${sep}forwarded_${DateTime.now().microsecondsSinceEpoch}.$ext');
    await f.copy(out.path);
    if (!offerSharedReceipts([out.path])) return false;
    WalletLock.instance.whenOpen(pochi.Pochi.scanShared);
    showWallet?.call();
    return true;
  }

  /// The money in a text or a receipt photo / PDF (read on this device),
  /// for a shared wallet's entry: null when no amount was found.
  static Future<ParsedMessage?> moneyFrom({String? text, File? file}) async {
    var t = text?.trim() ?? '';
    if (t.isEmpty && file != null && !kIsWeb && receiptReaderAvailable) {
      final head = <int>[];
      await for (final chunk in file.openRead(0, 16)) {
        head.addAll(chunk);
      }
      final ext = _kind(head);
      if (ext == null) return null;
      final sep = Platform.pathSeparator;
      final dir = Directory('${Directory.systemTemp.path}${sep}aluta_wallet');
      await dir.create(recursive: true);
      _tidy(dir);
      final copy = await file.copy(
          '${dir.path}${sep}read_${DateTime.now().microsecondsSinceEpoch}.$ext');
      t = (await readMoneyText(copy.path))?.trim() ?? '';
    }
    if (t.isEmpty) return null;
    // Known formats first; then a money message in a new format (its
    // amount beside "Sent" / "Umepokea", never the balance).
    for (final p in [parseReceipt(t), parseMessage(t), parseUnknownMoneySms(t)]) {
      if (p != null &&
          p.amountCents != null &&
          (p.kind == SmsKind.income ||
              p.kind == SmsKind.expense ||
              p.kind == SmsKind.withdrawal)) {
        return p;
      }
    }
    return null;
  }

  static String? _kind(List<int> h) {
    bool starts(List<int> sig, [int at = 0]) =>
        h.length >= at + sig.length &&
        List.generate(sig.length, (i) => h[at + i] == sig[i]).every((x) => x);
    if (starts(const [0x25, 0x50, 0x44, 0x46])) return 'pdf'; // %PDF
    if (starts(const [0xFF, 0xD8, 0xFF])) return 'jpg';
    if (starts(const [0x89, 0x50, 0x4E, 0x47])) return 'png';
    if (starts(const [0x47, 0x49, 0x46, 0x38])) return 'gif';
    if (starts(const [0x42, 0x4D])) return 'bmp';
    if (starts(const [0x52, 0x49, 0x46, 0x46]) && starts(const [0x57, 0x45, 0x42, 0x50], 8)) {
      return 'webp';
    }
    // HEIC photos (iPhone): an "ftyp" box whose brand is a HEIF one — not
    // an MP4 video, which also starts with "ftyp".
    if (starts(const [0x66, 0x74, 0x79, 0x70], 4) && h.length >= 12) {
      final brand = String.fromCharCodes(h.sublist(8, 12));
      if (const {'heic', 'heix', 'hevc', 'heim', 'heis', 'mif1', 'msf1'}.contains(brand)) {
        return 'heic';
      }
    }
    return null;
  }

  /// Copies from earlier days go: they were only needed while being read.
  static void _tidy(Directory dir) {
    try {
      final old = DateTime.now().subtract(const Duration(days: 1));
      for (final e in dir.listSync()) {
        if (e is File && e.statSync().modified.isBefore(old)) e.deleteSync();
      }
    } catch (_) {}
  }
}
