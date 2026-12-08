import 'package:flutter/material.dart';
import 'package:pochi/pochi.dart' as pochi;

import '../e2ee/seal_ingress.dart';
import '../services/device_report.dart';
import '../services/my_wallet_host.dart';
import '../utils/adaptive_sheet.dart';
import '../utils/toast_helper.dart';
import 'api_service.dart';
import '../services/wallet_outbox.dart';

/// "Report a problem" from inside a Wallet Diary (mine, a group's, Our
/// Space's or a chat's). It lands in the admin panel's Feedback as a 🐞
/// problem tagged Wallet Diary; the team's reply comes back in Settings →
/// Send feedback, with a notification.
///
/// [where] is a short label of the screen it came from ("group wallet #12 ·
/// entry #88"). Only that label and what the person types are sent — the
/// wallet's amounts and notes stay locked on their phone.
Future<void> showWalletReport(BuildContext context, {required String where}) async {
  // What's typed is a draft in this account's Wallet Diary drafts: make
  // sure they're the ones loaded.
  final accent = Theme.of(context).colorScheme.primary.toARGB32();
  final uid = await SealIngress.myUid();
  if (uid != null) {
    try {
      await ensureMyWalletLoaded(uid, accent);
    } catch (_) {}
  }
  if (!context.mounted) return;
  await showAdaptiveSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _WalletReportSheet(where: where),
  );
}

class _WalletReportSheet extends StatefulWidget {
  const _WalletReportSheet({required this.where});
  final String where;

  @override
  State<_WalletReportSheet> createState() => _WalletReportSheetState();
}

class _WalletReportSheetState extends State<_WalletReportSheet> {
  // Kept as a draft per screen until sent (closing never loses it).
  late final String _k = 'report:${widget.where}';
  late final _msg = pochi.DraftController('$_k:msg');
  late String? _what = pochi.drafts.chosen('$_k:what', null);
  bool _sending = false;

  static const _whats = [
    ('total', 'Totals look wrong'),
    ('entry', 'An entry didn’t save or shows wrong'),
    ('read', 'A message or receipt was read wrong'),
    ('notify', 'Notifications'),
    ('members', 'Joining, voting or members'),
    ('other', 'Something else'),
  ];

  @override
  void dispose() {
    _msg.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _msg.text.trim();
    final label = _whats.where((w) => w.$1 == _what).map((w) => w.$2).firstOrNull;
    if (text.length < 3 && label == null) {
      showToast(context, 'Pick what went wrong or write a few words',
          type: ToastType.info);
      return;
    }
    setState(() => _sending = true);
    final info = await DeviceReport.info();
    final message = [?label, if (text.isNotEmpty) text].join(' — ');
    final platform =
        info.os == null ? info.platform : '${info.platform} · ${info.os}';
    final err = await ApiService().sendFeedback(
      message: message,
      kind: 'problem',
      area: 'wallet',
      platform: platform,
      appVersion: info.version,
      context: widget.where,
    );
    if (!mounted) return;
    setState(() => _sending = false);
    if (WalletOutbox.noConnection(err)) {
      // No internet: kept here and sent by itself when it's back.
      await WalletOutbox.addReport(
          message: message,
          kind: 'problem',
          area: 'wallet',
          platform: platform,
          appVersion: info.version,
          context: widget.where);
      if (!mounted) return;
      pochi.drafts.clear(_k);
      Navigator.of(context).pop();
      showToast(context,
          'Saved on this device — it goes to the team as soon as you’re back online',
          type: ToastType.info);
      return;
    }
    if (err != null) {
      showToast(context, err, type: ToastType.error);
      return; // the draft stays for another try
    }
    pochi.drafts.clear(_k);
    Navigator.of(context).pop();
    showToast(context,
        'Thanks — the team has it. Their reply shows in Help & feedback',
        type: ToastType.success);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
          20, 0, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Icon(Icons.bug_report_rounded, color: scheme.error),
              const SizedBox(width: 10),
              Expanded(
                child: Text('Report a problem',
                    style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
              ),
            ]),
            const SizedBox(height: 4),
            Text('Something in the Wallet Diary not working right? Tell us and '
                'we’ll sort it out.',
                style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 14),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final w in _whats)
                ChoiceChip(
                  label: Text(w.$2),
                  selected: _what == w.$1,
                  onSelected: (on) {
                    pochi.drafts.choose('$_k:what', on ? w.$1 : null, null);
                    setState(() => _what = on ? w.$1 : null);
                  },
                ),
            ]),
            const SizedBox(height: 14),
            TextField(
              controller: _msg,
              minLines: 3,
              maxLines: 6,
              maxLength: 1500,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                hintText: 'What happened, and what did you expect?',
                border: OutlineInputBorder(),
              ),
            ),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.lock_rounded, size: 16, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                    'We only get what you write here and which screen you were '
                    'on — your amounts and notes stay locked on your phone. '
                    'Please don’t type card or account numbers or PINs.',
                    style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              ),
            ]),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _sending ? null : _send,
              icon: _sending
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.send_rounded),
              label: const Text('Send to the team'),
            ),
          ],
        ),
      ),
    );
  }
}
