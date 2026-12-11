import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'share_inbox.dart';

/// Windows: files from outside Aluta — the Windows counterpart of Android's
/// share sheet (a desktop app outside the Microsoft Store can't be a Windows
/// share target). They land in the same [ShareInbox], so Home asks "Where
/// should this go?" (Circle, Harmony, Wallet Diary) exactly as on Android:
///  • dragged onto the Aluta window (WM_DROPFILES in the runner)
///  • File Explorer → right-click → Send to → Aluta: Aluta starts with the
///    files, or hands them to the Aluta already open (main.cpp)
class WindowsIntake {
  WindowsIntake._();

  static const _channel = MethodChannel('aluta/incoming');

  /// [args]: what Aluta was started with ("Send to" passes the files).
  /// [surface]: bring Home forward (close chats / pages over it).
  static void start(List<String> args, {required VoidCallback surface}) {
    if (kIsWeb || !Platform.isWindows) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'files') return;
      final list = [for (final a in (call.arguments as List? ?? const [])) '$a'];
      if (_take(list)) surface();
    });
    _take(args);
    unawaited(_keepSendTo());
  }

  static bool _take(List<String> paths) {
    final files = [
      for (final p in paths)
        if (!p.startsWith('-') && FileSystemEntity.isFileSync(p)) p,
    ];
    if (files.isEmpty) return false;
    ShareInbox.instance.add(files);
    return true;
  }

  /// "Send to → Aluta" in File Explorer: a shortcut in the user's SendTo
  /// folder pointing at this Aluta. Aluta ships as a zip (no installer), so
  /// it keeps the shortcut itself, re-pointing it when Aluta moves (a newer
  /// version unzipped somewhere else). Release builds only.
  static Future<void> _keepSendTo() async {
    if (!kReleaseMode) return;
    try {
      final appData = Platform.environment['APPDATA'];
      if (appData == null) return;
      final exe = Platform.resolvedExecutable;
      final sendTo = '$appData\\Microsoft\\Windows\\SendTo';
      final link = '$sendTo\\Ozily.lnk';
      // The shortcut was "Aluta" before the rename: take it away so the
      // menu doesn't show both.
      try {
        final old = File('$sendTo\\Aluta.lnk');
        if (old.existsSync()) old.deleteSync();
      } catch (_) {}
      const key = 'aluta_sendto_exe';
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString(key) == exe && File(link).existsSync()) return;
      final root = Platform.environment['SystemRoot'] ?? r'C:\Windows';
      final r = await Process.run(
        '$root\\System32\\WindowsPowerShell\\v1.0\\powershell.exe',
        [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          r'$s = (New-Object -ComObject WScript.Shell).CreateShortcut($env:ALUTA_LNK); '
              r'$s.TargetPath = $env:ALUTA_EXE; $s.IconLocation = $env:ALUTA_EXE; '
              r"$s.Description = 'Send to Ozily'; $s.Save()",
        ],
        environment: {'ALUTA_LNK': link, 'ALUTA_EXE': exe},
      );
      if (r.exitCode == 0) await prefs.setString(key, exe);
    } catch (_) {/* "Send to" is a convenience; dragging still works */}
  }
}
