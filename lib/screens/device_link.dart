import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/intl.dart';

import 'api_service.dart';
import 'bring_messages.dart';
import 'home_page.dart';
import '../services/contact_names.dart';
import '../e2ee/seal_handover.dart';
import '../e2ee/seal_primitives.dart' show XKeys;
import '../utils/toast_helper.dart';
import '../utils/popup_shell.dart';
import '../utils/readable.dart' show accentInk;
import '../utils/radii.dart';
import '../utils/motion.dart';
import '../utils/this_device.dart';
import '../widgets/ozily_refresh.dart';

/// A friendly label + platform tag for THIS device (used when it links
/// itself) — the same naming as every other sign-in (utils/this_device).
({String label, String platform}) _describeThisDevice() =>
    describeThisDevice();

// QR payload wrapper so the phone scanner only reacts to Aluta link codes.
const String _linkPrefix = 'aluta://link/';

/// "Bring my messages" QR codes (bring_messages.dart) have their own prefix,
/// so a link code can never be taken for one: `aluta://history/<code>~<fp>`.
const String kHistoryQrPrefix = 'aluta://history/';

// ─────────────────────────────────────────────────────────────────────────────
// DESKTOP: show a QR + short code; poll until the phone approves, then sign in.
// ─────────────────────────────────────────────────────────────────────────────

class DesktopQrLoginScreen extends StatefulWidget {
  const DesktopQrLoginScreen({super.key});

  @override
  State<DesktopQrLoginScreen> createState() => _DesktopQrLoginScreenState();
}

enum _QrState { loading, ready, expired, error }

class _DesktopQrLoginScreenState extends State<DesktopQrLoginScreen> {
  _QrState _state = _QrState.loading;
  String _code = '';
  String _pairCode = '';
  Timer? _poll;
  bool _finishing = false;
  // 🔒 One-time key for this link: the phone that scans the QR seals the
  // chat history to it (its fingerprint is inside the code).
  XKeys? _linkKey;

  @override
  void initState() {
    super.initState();
    _create();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _create() async {
    _poll?.cancel();
    setState(() => _state = _QrState.loading);
    final me = _describeThisDevice();
    XKeys? key;
    try {
      key = await SealHandover.instance.newLinkKey();
    } catch (_) {}
    _linkKey = key;
    final link = await ApiService().createLoginLink(
        label: me.label,
        platform: me.platform,
        sealPub: key == null ? null : base64Encode(key.public));
    if (!mounted) return;
    if (link == null || (link['code'] ?? '').toString().isEmpty) {
      setState(() => _state = _QrState.error);
      return;
    }
    setState(() {
      _code = link['code'].toString();
      _pairCode = (link['pair_code'] ?? '').toString();
      _state = _QrState.ready;
    });
    _poll = Timer.periodic(const Duration(seconds: 2), (_) => _tick());
  }

  Future<void> _tick() async {
    if (_finishing || _code.isEmpty) return;
    final r = await ApiService().pollLoginLink(_code);
    if (!mounted || r == null) return;
    final status = (r['status'] ?? '').toString();
    if (status == 'approved') {
      _finishing = true;
      _poll?.cancel();
      await _finish(r);
    } else if (status == 'expired') {
      _poll?.cancel();
      if (!mounted) return;
      setState(() => _state = _QrState.expired);
    }
  }

  Future<void> _finish(Map<String, dynamic> r) async {
    // Tokens were already saved by pollLoginLink(). Persist the session flags,
    // pull this account's saved contact names, then enter the app.
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('isLoggedIn', true);
    await prefs.setString('username', (r['username'] ?? '').toString());
    // Desktop personalisation: pull the phone-uploaded saved-name map.
    ContactNames.instance.refresh();
    // 🔒 Collect the phone's sealed chat history (arrives in the background).
    final key = _linkKey;
    if (key != null) unawaited(SealHandover.instance.receive(_code, key));
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      PageRouteBuilder(
        pageBuilder: (ctx, anim, sanim) => const HomePage(),
        transitionsBuilder: (ctx, anim, sanim, child) =>
            FadeTransition(opacity: anim, child: child),
        transitionDuration: Motion.emphasized,
      ),
      (route) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Log in with your phone')),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Scan this code with the Ozily app on your phone',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface),
                ),
                const SizedBox(height: 6),
                Text(
                  'On your phone: open the menu (⋮) → “Link a computer”, then scan.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 12.5, color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 22),
                _qrArea(scheme),
                const SizedBox(height: 22),
                if (_state == _QrState.ready) ...[
                  Text('Can’t scan? Enter this code on your phone:',
                      style: TextStyle(
                          fontSize: 12.5, color: scheme.onSurfaceVariant)),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 18, vertical: 12),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(Radii.lg),
                      border:
                          Border.all(color: scheme.primary.withAlpha(90)),
                    ),
                    child: Text(
                      _spaced(_pairCode),
                      style: const TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 4,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text('Scanning also brings your 🔒 encrypted chats over.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 12, color: scheme.onSurfaceVariant)),
                  const SizedBox(height: 18),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: scheme.primary),
                      ),
                      const SizedBox(width: 10),
                      Text('Waiting for your phone…',
                          style: TextStyle(color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _qrArea(ColorScheme scheme) {
    switch (_state) {
      case _QrState.loading:
        return const SizedBox(
            height: 240,
            child: Center(child: CircularProgressIndicator()));
      case _QrState.error:
        return _retry(scheme, 'Couldn’t reach the server. Check your connection.');
      case _QrState.expired:
        return _retry(scheme, 'This code expired. Generate a new one.');
      case _QrState.ready:
        return Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(Radii.xl),
            border: Border.all(color: scheme.primary.withAlpha(60)),
          ),
          child: QrImageView(
            data: '$_linkPrefix$_code',
            version: QrVersions.auto,
            size: 220,
            backgroundColor: Colors.white,
            // eyeStyle/dataModuleStyle default to black — high contrast to scan.
          ),
        );
    }
  }

  Widget _retry(ColorScheme scheme, String msg) {
    return SizedBox(
      height: 240,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.qr_code_2_rounded, size: 54, color: scheme.outline),
          const SizedBox(height: 12),
          Text(msg,
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _create,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('New code'),
          ),
        ],
      ),
    );
  }

  String _spaced(String s) =>
      s.length == 8 ? '${s.substring(0, 4)} ${s.substring(4)}' : s;
}

// ─────────────────────────────────────────────────────────────────────────────
// MOBILE: scan the desktop QR (or type the code) to authorise the login.
// ─────────────────────────────────────────────────────────────────────────────

class DeviceLinkScanScreen extends StatefulWidget {
  const DeviceLinkScanScreen({super.key, this.forMessages = false});

  /// Opened as "Send my messages to a new device" (the scanner takes both
  /// kinds of code either way; this only changes the words).
  final bool forMessages;

  @override
  State<DeviceLinkScanScreen> createState() => _DeviceLinkScanScreenState();
}

class _DeviceLinkScanScreenState extends State<DeviceLinkScanScreen> {
  final MobileScannerController _controller = MobileScannerController();
  bool _handling = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_handling) return;
    String? raw;
    var history = false;
    for (final b in capture.barcodes) {
      final v = b.rawValue;
      if (v != null && v.startsWith(_linkPrefix)) {
        raw = v.substring(_linkPrefix.length);
        break;
      }
      if (v != null && v.startsWith(kHistoryQrPrefix) && v.contains('~')) {
        raw = SealHandover.historyPrefix + v.substring(kHistoryQrPrefix.length);
        history = true;
        break;
      }
    }
    if (raw == null) return; // not an Aluta QR — keep scanning
    _handling = true;
    await _controller.stop();
    if (history) {
      await _sendHistory(raw);
    } else {
      await _approve(code: raw);
    }
  }

  /// Another device of mine asked for my messages ("Bring my messages"):
  /// seal what this one can open to the key on its screen.
  Future<void> _sendHistory(String code) async {
    showToast(context, 'Sending your messages to your other device…',
        type: ToastType.info);
    final pub = await ApiService().historyRequestKey(
        code.substring(SealHandover.historyPrefix.length).split('~').first);
    var sent = false;
    if (pub != null) {
      sent = await SealHandover.instance
          .send(code: code, computerPub: pub, path: '/e2ee/history');
    }
    if (!mounted) return;
    if (sent) {
      showToast(context, 'Done — your messages are on their way there.',
          type: ToastType.success);
      Navigator.of(context).pop(true);
    } else {
      showToast(
          context,
          pub == null
              ? 'That code has expired, or it’s from another account.'
              : 'Nothing sent — this device has no messages it can open, or '
                  'the code didn’t match.',
          type: ToastType.error);
      _handling = false;
      try {
        await _controller.start();
      } catch (_) {}
    }
  }

  Future<void> _approve({String? code, String? pairCode}) async {
    // Scanned (not typed): this phone also hands its 🔒 chat history over.
    final res = await ApiService().approveLoginLinkFull(
        code: code, pairCode: pairCode, handover: code != null);
    if (!mounted) return;
    if (res != null) {
      final pub = res['seal_pub'];
      var sent = false;
      if (code != null && pub is String) {
        showToast(context, 'Bringing your chats over to the computer…',
            type: ToastType.info);
        sent = await SealHandover.instance.send(code: code, computerPub: pub);
        if (!mounted) return;
      }
      final bumped = (res['signed_out_device'] ?? '').toString().trim();
      showToast(
          context,
          [
            sent
                ? 'Computer linked — your chats are on their way there.'
                : 'Computer linked — you’re signed in there now.',
            // Past the limit, the device used least recently made room.
            if (bumped.isNotEmpty)
              '$bumped was signed out to make room (5 devices at most).',
          ].join(' '),
          type: ToastType.success);
      Navigator.of(context).pop(true);
    } else {
      showToast(context, 'Couldn’t link — the code may have expired.',
          type: ToastType.error);
      _handling = false;
      try {
        await _controller.start();
      } catch (_) {}
    }
  }

  Future<void> _enterManually() async {
    final ctrl = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('Enter the code'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          maxLength: 40,
          decoration: const InputDecoration(
            hintText: 'e.g. ABCD 2345, or a long H-… code',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dctx),
              child: const Text('Cancel')),
          FilledButton(
              // A "Bring my messages" code keeps its fingerprint's case.
              onPressed: () {
                final t = ctrl.text.replaceAll(' ', '').trim();
                Navigator.pop(
                    dctx,
                    t.contains('~')
                        ? '${t.split('~').first.toUpperCase()}~${t.split('~').last}'
                        : t.toUpperCase());
              },
              child: const Text('Link')),
        ],
      ),
    );
    if (code != null && code.isNotEmpty) {
      if (code.startsWith(SealHandover.historyPrefix) && code.contains('~')) {
        _handling = true;
        await _controller.stop();
        await _sendHistory(code);
      } else {
        await _approve(pairCode: code);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.forMessages
            ? 'Send my messages'
            : 'Link a computer'),
        actions: [
          IconButton(
            tooltip: 'Enter code',
            icon: const Icon(Icons.keyboard_rounded),
            onPressed: _enterManually,
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Stack(
              alignment: Alignment.center,
              children: [
                MobileScanner(
                  controller: _controller,
                  onDetect: _onDetect,
                ),
                // Simple viewfinder frame.
                Container(
                  width: 240,
                  height: 240,
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.white, width: 3),
                    borderRadius: BorderRadius.circular(Radii.xl),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              children: [
                Text(
                  widget.forMessages
                      ? 'Point your camera at the code on your new device '
                          '(Linked devices → “Bring my messages…”).'
                      : 'Point your camera at the QR code shown on the computer.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 10),
                TextButton.icon(
                  onPressed: _enterManually,
                  icon: const Icon(Icons.keyboard_rounded),
                  label: const Text('Enter code manually'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Linked devices — list the account's active sessions and sign them out.
// ─────────────────────────────────────────────────────────────────────────────

class LinkedDevicesScreen extends StatefulWidget {
  const LinkedDevicesScreen({super.key});

  @override
  State<LinkedDevicesScreen> createState() => _LinkedDevicesScreenState();
}

class _LinkedDevicesScreenState extends State<LinkedDevicesScreen> {
  List<Map<String, dynamic>> _devices = [];
  bool _loading = true;
  final Set<int> _busy = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final list = await ApiService().listDevices();
    if (!mounted) return;
    setState(() {
      _devices = list;
      _loading = false;
    });
  }

  IconData _iconFor(String platform) {
    switch (platform) {
      case 'windows':
      case 'linux':
        return Icons.desktop_windows_rounded;
      case 'macos':
        return Icons.laptop_mac_rounded;
      case 'web':
        return Icons.public_rounded;
      case 'android':
      case 'ios':
        return Icons.smartphone_rounded;
      default:
        return Icons.devices_rounded;
    }
  }

  String _lastSeen(String? iso) {
    if (iso == null || iso.isEmpty) return '';
    final t = DateTime.tryParse(iso);
    if (t == null) return '';
    final local = t.toLocal();
    final now = DateTime.now();
    final diff = now.difference(local);
    if (diff.inMinutes < 1) return 'Active now';
    if (diff.inMinutes < 60) return 'Active ${diff.inMinutes}m ago';
    if (diff.inHours < 24) return 'Active ${diff.inHours}h ago';
    return 'Last active ${DateFormat('MMM d, HH:mm').format(local)}';
  }

  Future<void> _revoke(Map<String, dynamic> d) async {
    final id = (d['id'] as num?)?.toInt();
    if (id == null) return;
    final isCurrent = d['current'] == true;
    final yes = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: Text(isCurrent ? 'Sign out this device?' : 'Remove device?'),
        content: Text(isCurrent
            ? 'This is the device you are using now. It will be signed out.'
            : 'This device will be signed out of your account immediately.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(dctx, true),
              child: const Text('Sign out')),
        ],
      ),
    );
    if (yes != true) return;
    if (!mounted) return;
    setState(() => _busy.add(id));
    final ok = await ApiService().revokeDevice(id);
    if (!mounted) return;
    setState(() => _busy.remove(id));
    if (ok) {
      showToast(context, 'Device signed out', type: ToastType.success);
      _load();
    } else {
      showToast(context, 'Could not sign out that device',
          type: ToastType.error);
    }
  }

  bool _signingOutOthers = false;

  /// "N of 5 devices" and, with others signed in, one way to end them all.
  Widget _footer(ColorScheme scheme) {
    final others = _devices.where((d) => d['current'] != true).length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
              '${_devices.length} of 5 devices · each one signs in on its own; '
              'a new one past 5 signs out the one used least recently.',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          // 🔒 Old messages between my own devices (bring_messages.dart).
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => const BringMessagesScreen())),
            icon: const Icon(Icons.download_rounded, size: 18),
            label: const Text('Bring my messages from my other device'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => sendMyMessagesToNewDevice(context),
            icon: const Icon(Icons.upload_rounded, size: 18),
            label: const Text('Send my messages to a new device'),
          ),
          if (others > 0) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _signingOutOthers ? null : _signOutOthers,
              icon: _signingOutOthers
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : Icon(Icons.logout_rounded, color: scheme.error, size: 18),
              label: Text('Sign out all other devices',
                  style: TextStyle(color: scheme.error)),
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: scheme.error.withAlpha(90)),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(Radii.lg)),
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _signOutOthers() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('Sign out all other devices?'),
        content: const Text(
            'Every device except this one will be signed out right away.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(dctx, true),
              child: const Text('Sign out')),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    setState(() => _signingOutOthers = true);
    final n = await ApiService().revokeOtherDevices();
    if (!mounted) return;
    setState(() => _signingOutOthers = false);
    if (n == null) {
      showToast(context, 'Couldn’t sign them out — try again',
          type: ToastType.error);
      return;
    }
    showToast(
        context,
        n == 0
            ? 'No other devices were signed in'
            : '$n device${n == 1 ? '' : 's'} signed out',
        type: ToastType.success);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AppPopupShell(
      title: 'Linked devices',
      icon: Icons.devices_rounded,
      // Same page shape as Profile: a full-width panel card between
      // the header and the footer / now-playing bar.
      edgeToEdge: true,
      headerAction: IconButton(
        tooltip: 'Refresh',
        icon: const Icon(Icons.refresh_rounded),
        onPressed: _loading ? null : _load,
      ),
      builder: (context, isWide) => _body(scheme),
    );
  }

  Widget _body(ColorScheme scheme) {
    if (_loading) {
      return const SizedBox(
          height: 220, child: Center(child: CircularProgressIndicator()));
    }
    if (_devices.isEmpty) {
      return SizedBox(
        height: 300,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.devices_other_rounded,
                    size: 56, color: scheme.outlineVariant),
                const SizedBox(height: 12),
                Text('No other devices',
                    style: TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                Text(
                  'Sign in on another phone or a computer with your '
                  'password, or scan its QR from Menu → Devices → “Link a '
                  'computer”. Up to 5 devices at once.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return OzilyRefresh(
      onRefresh: _load,
      child: ListView.separated(
        shrinkWrap: true,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: _devices.length + 1,
        separatorBuilder: (_, _) => Divider(
            height: 1, color: scheme.outlineVariant.withAlpha(70)),
        itemBuilder: (_, i) {
          if (i == _devices.length) return _footer(scheme);
          final d = _devices[i];
          final id = (d['id'] as num?)?.toInt() ?? -1;
          final platform = (d['platform'] ?? '').toString();
          final isCurrent = d['current'] == true;
          final label = (d['label'] ?? 'Device').toString();
          return ListTile(
            leading: CircleAvatar(
              backgroundColor: scheme.primaryContainer,
              child: Icon(_iconFor(platform),
                  color: scheme.onPrimaryContainer),
            ),
            title: Row(
              children: [
                Flexible(
                    child: Text(label,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontWeight: FontWeight.w600))),
                if (isCurrent) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: scheme.primary.withAlpha(30),
                      borderRadius: BorderRadius.circular(Radii.md),
                    ),
                    child: Text('This device',
                        style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: accentInk(scheme))),
                  ),
                ],
              ],
            ),
            subtitle: Text(_lastSeen(d['last_seen_at']?.toString()),
                style: TextStyle(
                    fontSize: 12, color: scheme.onSurfaceVariant)),
            trailing: _busy.contains(id)
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : IconButton(
                    tooltip: 'Sign out',
                    icon: Icon(Icons.logout_rounded,
                        color: scheme.error),
                    onPressed: () => _revoke(d),
                  ),
          );
        },
      ),
    );
  }
}
