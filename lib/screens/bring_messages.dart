import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../e2ee/seal_handover.dart';
import '../e2ee/seal_primitives.dart' show XKeys, sealFingerprint;
import '../utils/radii.dart';
import '../utils/toast_helper.dart';
import 'api_service.dart';
import 'device_link.dart' show DeviceLinkScanScreen, kHistoryQrPrefix;

/// 🔒 "Bring my messages from my other device".
///
/// This device was set up after some sealed messages, so it can't open them.
/// It makes a one-time key and shows a code (QR + text) that carries the
/// key's fingerprint; another device of the same account that CAN open them
/// scans or types it, seals its texts to that key, and they arrive here.
/// The server only ever passes the sealed package along
/// (my_aluta_api/e2ee_history.py).
class BringMessagesScreen extends StatefulWidget {
  const BringMessagesScreen({super.key});

  @override
  State<BringMessagesScreen> createState() => _BringMessagesScreenState();
}

enum _Bring { loading, waiting, arrived, allHere, nothing, error }

class _BringMessagesScreenState extends State<BringMessagesScreen> {
  _Bring _state = _Bring.loading;
  String _code = ''; // H-<code>~<fingerprint>
  int _count = 0;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    setState(() => _state = _Bring.loading);
    XKeys? key;
    String? code;
    try {
      key = await XKeys.generate();
      code = await ApiService().newHistoryRequest(base64Encode(key.public));
      if (code != null) {
        final fp = await sealFingerprint(key.public);
        code = '${SealHandover.historyPrefix}$code~$fp';
      }
    } catch (_) {
      code = null;
    }
    if (!mounted) return;
    if (code == null || key == null) {
      setState(() => _state = _Bring.error);
      return;
    }
    setState(() {
      _code = code!;
      _state = _Bring.waiting;
    });
    final n = await SealHandover.instance.receive(_code, key,
        path: '/e2ee/history',
        wait: const Duration(minutes: 15),
        cancelled: () => !mounted);
    if (!mounted) return;
    setState(() {
      _count = n ?? 0;
      _state = n == null
          ? _Bring.nothing
          : n > 0
              ? _Bring.arrived
              : _Bring.allHere;
    });
  }

  /// The text form, in groups so it can be read out and typed.
  String get _spaced {
    final c = _code;
    final i = c.indexOf('~');
    if (i < 0) return c;
    final head = c.substring(0, i);
    final fp = c.substring(i + 1);
    final parts = <String>[];
    for (var k = 0; k < fp.length; k += 4) {
      parts.add(fp.substring(k, k + 4 > fp.length ? fp.length : k + 4));
    }
    return '$head ~ ${parts.join(' ')}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Bring my messages')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
            children: [
              Text(
                'Messages sent before this device was set up are locked '
                'here. Another device of yours that can read them can send '
                'them over, sealed so only this device can open them.',
                style: TextStyle(
                    fontSize: 14, height: 1.45, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 18),
              ..._body(scheme),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _body(ColorScheme scheme) {
    switch (_state) {
      case _Bring.loading:
        return const [
          SizedBox(
              height: 240, child: Center(child: CircularProgressIndicator())),
        ];
      case _Bring.error:
        return [
          _note(scheme, Icons.wifi_off_rounded,
              'Couldn’t reach the server. Check your connection.'),
          const SizedBox(height: 12),
          FilledButton(onPressed: _start, child: const Text('Try again')),
        ];
      case _Bring.arrived:
        return [
          _note(scheme, Icons.check_circle_rounded,
              _count == 1
                  ? '1 message is here — open the chat to read it.'
                  : '$_count messages are here — open your chats to read them.',
              good: true),
          const SizedBox(height: 12),
          FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Done')),
        ];
      case _Bring.allHere:
        return [
          _note(scheme, Icons.check_circle_rounded,
              'Your other device answered — everything it can read is already '
              'here. Messages it can’t read itself can only come from the '
              'person who sent them (“Ask … to send it again”).',
              good: true),
          const SizedBox(height: 12),
          FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Done')),
        ];
      case _Bring.nothing:
        return [
          _note(scheme, Icons.hourglass_empty_rounded,
              'Nothing arrived. Either the code ran out (it lasts 15 '
              'minutes) or your other device had nothing it could read. '
              'Make a new code to try again.'),
          const SizedBox(height: 12),
          FilledButton(
              onPressed: _start, child: const Text('Make a new code')),
        ];
      case _Bring.waiting:
        return [
          Text('On your other device',
              style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 15,
                  color: scheme.onSurface)),
          const SizedBox(height: 6),
          Text(
            'Menu (⋮) → Devices → Linked devices → “Send my messages to a '
            'new device”, then scan this code (or type it on a computer).',
            style: TextStyle(
                fontSize: 13, height: 1.4, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 16),
          Center(
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(Radii.xl),
                border: Border.all(color: scheme.primary.withAlpha(60)),
              ),
              child: QrImageView(
                data:
                    '$kHistoryQrPrefix${_code.substring(SealHandover.historyPrefix.length)}',
                version: QrVersions.auto,
                size: 220,
                backgroundColor: Colors.white,
              ),
            ),
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(Radii.md),
            ),
            child: Row(children: [
              Expanded(
                child: SelectableText(_spaced,
                    style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 13.5,
                        letterSpacing: 0.6,
                        height: 1.4)),
              ),
              IconButton(
                tooltip: 'Copy',
                icon: const Icon(Icons.copy_rounded, size: 18),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: _code));
                  showToast(context, 'Code copied', type: ToastType.info);
                },
              ),
            ]),
          ),
          const SizedBox(height: 16),
          Row(children: [
            const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 10),
            Expanded(
              child: Text('Waiting for your other device…',
                  style: TextStyle(color: scheme.onSurfaceVariant)),
            ),
          ]),
          const SizedBox(height: 10),
          Text(
            'Only your own devices, signed in to this account, can answer '
            'this code. Never share it with anyone.',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ];
    }
  }

  Widget _note(ColorScheme scheme, IconData icon, String text,
      {bool good = false}) {
    final c = good ? Colors.green : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(Radii.md),
      ),
      child: Row(children: [
        Icon(icon, color: c),
        const SizedBox(width: 10),
        Expanded(child: Text(text)),
      ]),
    );
  }
}

/// The other side: "Send my messages to a new device". Phones scan the code
/// (the link scanner knows both kinds); computers type or paste it.
Future<void> sendMyMessagesToNewDevice(BuildContext context) async {
  final phone = !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);
  if (phone) {
    await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => const DeviceLinkScanScreen(forMessages: true)));
    return;
  }
  final ctrl = TextEditingController();
  final typed = await showDialog<String>(
    context: context,
    builder: (dctx) => AlertDialog(
      title: const Text('Send my messages'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('Type or paste the code shown on your new device '
            '(it starts with H-).'),
        const SizedBox(height: 12),
        TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
              hintText: 'H-ABCD2345 ~ …', border: OutlineInputBorder()),
        ),
      ]),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: const Text('Cancel')),
        FilledButton(
            onPressed: () => Navigator.pop(dctx, ctrl.text),
            child: const Text('Send')),
      ],
    ),
  );
  final t = (typed ?? '').replaceAll(' ', '').trim();
  final i = t.indexOf('~');
  if (i < 0) {
    if (t.isNotEmpty && context.mounted) {
      showToast(context, 'That isn’t a full code — it has a ~ part too.',
          type: ToastType.error);
    }
    return;
  }
  var head = t.substring(0, i).toUpperCase();
  if (!head.startsWith(SealHandover.historyPrefix)) {
    head = '${SealHandover.historyPrefix}$head';
  }
  final code = '$head~${t.substring(i + 1)}';
  if (!context.mounted) return;
  showToast(context, 'Sending your messages…', type: ToastType.info);
  final pub = await ApiService().historyRequestKey(
      head.substring(SealHandover.historyPrefix.length));
  final sent = pub != null &&
      await SealHandover.instance
          .send(code: code, computerPub: pub, path: '/e2ee/history');
  if (!context.mounted) return;
  showToast(
      context,
      sent
          ? 'Done — your messages are on their way there.'
          : pub == null
              ? 'That code has expired, or it’s from another account.'
              : 'Nothing sent — this device has no messages it can open, '
                  'or the code didn’t match.',
      type: sent ? ToastType.success : ToastType.error);
}
