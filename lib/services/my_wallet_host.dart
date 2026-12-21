import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:pochi/pochi.dart' as pochi;
import 'package:url_launcher/url_launcher.dart';

import '../screens/api_service.dart';
import '../screens/backup_screen.dart';
import '../screens/feedback_screen.dart';
import '../screens/wallet_report_sheet.dart';
import '../utils/popup_shell.dart';
import '../screens/stories/camera_capture.dart' show capturePhoto;
import 'auto_backup.dart';
import 'device_report.dart';
import 'haptics.dart';
import 'pochi_wallet_names.dart';
import 'receipt_reader.dart';
import 'wallet_sync_service.dart';
import 'wallet_vault.dart';
import 'native_dictate.dart';
import 'notif_service.dart' show syncWalletNotes, syncWalletReminders;
import 'web_dictate.dart' as webdictate;
import 'wallet_outbox.dart';

/// My Wallet Diary inside Aluta, for one account: its own saved money
/// (`aluta_pochi_<id>`, carried by Aluta's encrypted backups), Aluta's lock,
/// light / dark, haptics and shared wallet names. One place, so the Wallet
/// Diary layer and Our Wallet Diary (which shares its money format and its
/// 👁 hide-amounts switch) always set it up the same way.
/// Ozily's phone header speaks for the Wallet Diary on screen (its 🔍 and
/// ⋮ instead of a second row of them right below — pochi/bar_hook.dart).
final pochi.PochiBarHook myWalletBarHook = pochi.PochiBarHook();

pochi.PochiHost myWalletHost(int uid,
        {required int accent, VoidCallback? onExit}) =>
    pochi.PochiHost(
      storagePrefix: 'aluta_pochi_$uid',
      // Phones and computers: the money in its own small file (no rewrite
      // of the whole settings file per save). Signing out and backups reach
      // it through Coin Diary (WalletVault / LocalBackupService). Null on
      // the web (the settings), and until the folder is known.
      diaryDir: WalletVault.diaryDirNow,
      ownLock: false,
      title: 'My Wallet Diary',
      tagline: 'Your money, privately',
      defaultAccent: accent,
      backupNudge: false,
      exitLabel: 'Chats',
      onExit: onExit,
      barHook: myWalletBarHook,
      walletNames: const AlutaWalletNames(),
      // Category names people made, shared once 5 made the same one.
      categoryNames: const AlutaCategoryNames(),
      ownThemeMode: false, // Aluta's global light / dark decides
      ownAccent: false, // and Aluta's accent colours it, live
      tabTick: Haptics.tab, // Aluta's vibration / tab-tick settings apply
      // "Report a problem" → the admin panel's Feedback, tagged Wallet Diary.
      reportProblem: (context, where) => showWalletReport(context, where: where),
      // The Wallet Diary's own reports page: what was flagged from here
      // (problems, unread formats) — Waiting · Being fixed · Resolved.
      myReports: (context) =>
          showAppPopup(context, const FeedbackScreen(onlyArea: 'wallet')),
      // A message / receipt the Wallet Diary can't read: its format (every
      // name, number, amount and date replaced on the phone, then checked by
      // the person) → Feedback, grouped by its fingerprint.
      reportFormat: _reportFormat,
      // "Log today's money" in the evening (Settings → Evening reminder):
      // local notifications on Android; tapped → My Wallet Diary.
      scheduleReminders: !kIsWeb && defaultTargetPlatform == TargetPlatform.android
          ? syncWalletReminders
          : null,
      // Loans due (on the day, and three days on if still open).
      scheduleNotes: !kIsWeb && defaultTargetPlatform == TargetPlatform.android
          ? syncWalletNotes
          : null,
      // Formats learned from people confirming a reading (no values):
      // shared once 5 agree, no one disagreeing, within 30 days.
      shareLearnedFormat: (f) => ApiService().shareLearnedFormat(f),
      fetchLearnedFormats: () => ApiService().learnedFormats(),
      // "Verify with TRA" and other links: the browser.
      openLink: (url) async {
        await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      },
      // Signed out earlier on this phone? Its Wallet Diary was locked away
      // then — open it and put it back before it loads.
      beforeOpen: () async {
        await WalletVault.restore(uid);
        // The server backup kept up to date as the money changes (daily).
        AutoBackup.watchMoney();
      },
      // Its encrypted backup, on Wallet Settings: whether it runs here and
      // when it last did; tapped → Aluta's Backup page.
      backupState: AutoBackup.state,
      openBackup: (c) async {
        await showAppPopup<void>(c, const BackupScreen());
      },
      // The same diary on this account's phone and computers: sealed here
      // with the backup recovery key, carried by Aluta's server.
      sync: AlutaWalletSync(),
      // "Scan receipt" and statement PDFs on Windows and Android (read on
      // this device by the system's own text recognition).
      receipts: alutaReceiptReader(),
      // On the web, a paper receipt is photographed with Aluta's own camera
      // (webcams too) and read in the browser.
      camera: kIsWeb ? _webCamera : null,
      // Say an entry ("chai elfu mbili"): the browser's speech recognition
      // on the web, the device's on Android and Windows.
      dictate: webdictate.canDictate
          ? webdictate.dictate
          : nativeDictation
              ? nativeDictate
              : null,
    );

Future<String?> _reportFormat(String shape, String source, String fingerprint) async {
  final info = await DeviceReport.info();
  final message = 'Format the Wallet Diary can’t read yet ($source):\n$shape';
  final platform =
      info.os == null ? info.platform : '${info.platform} · ${info.os}';
  final context = 'unread format · $source · $fingerprint';
  final err = await ApiService().sendFeedback(
    message: message,
    kind: 'problem',
    area: 'wallet',
    platform: platform,
    appVersion: info.version,
    context: context,
  );
  if (!WalletOutbox.noConnection(err)) return err;
  // No internet: kept on this device and sent by itself when it's back.
  await WalletOutbox.addReport(
      message: message,
      kind: 'problem',
      area: 'wallet',
      platform: platform,
      appVersion: info.version,
      context: context);
  return null;
}

Future<({List<int> bytes, String name})?> _webCamera() async {
  final ctx = receiptPickerContext();
  if (ctx == null || !ctx.mounted) return null;
  final x = await capturePhoto(ctx);
  if (x == null) return null;
  return (bytes: await x.readAsBytes(), name: x.name.isEmpty ? 'receipt.jpg' : x.name);
}

/// Make sure this account's My Wallet Diary is loaded (for its 👁 switch and
/// money format) without taking over a Wallet Diary layer already open.
Future<void> ensureMyWalletLoaded(int uid, int accent) async {
  if (pochi.Pochi.isOpenFor('aluta_pochi_$uid')) return;
  await WalletVault.diaryDir(); // the diary's folder, before it opens
  await pochi.Pochi.open(myWalletHost(uid, accent: accent));
}
