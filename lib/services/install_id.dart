import 'dart:math';

import '../e2ee/seal_keystore.dart';

/// A random id this install of Aluta makes for itself, once — never tied to
/// the device's hardware, the phone number or anything else. Sent as
/// `X-Aluta-Install` so the server can count accounts used on one install as
/// one person when people agree on something shared (server trust.py:
/// category names, message formats). The server keeps only a keyed hash of
/// it. Kept in the device's secure storage, so signing out (which clears
/// the app's other settings) doesn't make a new one.
class InstallId {
  InstallId._();

  static const _slot = 'aluta_install_id_v1';

  /// Loaded (or made) by [load]; null before.
  static String? cached;

  static Future<String?> load() async {
    if (cached != null) return cached;
    try {
      final store = SealKeyStore.platformStorage();
      var id = await store.read(_slot);
      if (id == null || id.length < 16) {
        final r = Random.secure();
        id = List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
        await store.write(_slot, id);
      }
      cached = id;
    } catch (_) {/* no secure storage here: sent without it */}
    return cached;
  }
}
