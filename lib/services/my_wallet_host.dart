import 'package:flutter/material.dart';
import 'package:pochi/pochi.dart' as pochi;

import '../screens/wallet_report_sheet.dart';
import 'haptics.dart';
import 'pochi_wallet_names.dart';
import 'receipt_reader.dart';
import 'wallet_vault.dart';

/// My Wallet Diary inside Aluta, for one account: its own saved money
/// (`aluta_pochi_<id>`, carried by Aluta's encrypted backups), Aluta's lock,
/// light / dark, haptics and shared wallet names. One place, so the Wallet
/// Diary layer and Our Wallet Diary (which shares its money format and its
/// 👁 hide-amounts switch) always set it up the same way.
pochi.PochiHost myWalletHost(int uid,
        {required int accent, VoidCallback? onExit}) =>
    pochi.PochiHost(
      storagePrefix: 'aluta_pochi_$uid',
      ownLock: false,
      title: 'My Wallet Diary',
      tagline: 'Your money, privately',
      defaultAccent: accent,
      backupNudge: false,
      exitLabel: 'Chats',
      onExit: onExit,
      walletNames: const AlutaWalletNames(),
      ownThemeMode: false, // Aluta's global light / dark decides
      tabTick: Haptics.tab, // Aluta's vibration / tab-tick settings apply
      // "Report a problem" → the admin panel's Feedback, tagged Wallet Diary.
      reportProblem: (context, where) => showWalletReport(context, where: where),
      // Signed out earlier on this phone? Its Wallet Diary was locked away
      // then — open it and put it back before it loads.
      beforeOpen: () => WalletVault.restore(uid),
      // "Scan receipt" and statement PDFs on Windows and Android (read on
      // this device by the system's own text recognition).
      receipts: alutaReceiptReader(),
    );

/// Make sure this account's My Wallet Diary is loaded (for its 👁 switch and
/// money format) without taking over a Wallet Diary layer already open.
Future<void> ensureMyWalletLoaded(int uid, int accent) async {
  if (pochi.Pochi.isOpenFor('aluta_pochi_$uid')) return;
  await pochi.Pochi.open(myWalletHost(uid, accent: accent));
}
