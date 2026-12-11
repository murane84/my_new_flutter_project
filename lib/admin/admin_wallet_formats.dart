import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'admin_api.dart';
import 'admin_widgets.dart';

/// Wallet Diary formats learned together (server routers/wallet_formats.py):
/// what people's apps taught when they recorded a message or receipt in a
/// format the app didn't know — the shape (words and tags, never values or
/// who) and which tag was the amount, fee, balance… A format reaches
/// everyone automatically once 5 people agree with no one disagreeing
/// within 30 days. Here: the disagreements and the ones still short of 5,
/// to promote, revoke or put back to people's agreement.
class AdminWalletFormatsPage extends StatefulWidget {
  const AdminWalletFormatsPage({super.key});

  @override
  State<AdminWalletFormatsPage> createState() => _AdminWalletFormatsPageState();
}

class _AdminWalletFormatsPageState extends State<AdminWalletFormatsPage> {
  final _api = AdminApi.instance;
  List<Map<String, dynamic>> _rows = const [];
  int _agree = 5, _days = 30;
  bool _loading = false;
  String? _error;
  final Set<String> _saving = {};
  Map<String, dynamic>? _health;

  /// Reading health, counts only: what people couldn't read this week and
  /// month (one-tap reports), how many formats, the most reported, learned.
  Widget _healthCard() {
    final h = _health!;
    final p = context.adm;
    final reports = (h['reports'] as Map?)?.cast<String, dynamic>() ?? const {};
    int n(String src, String when) => ((reports[src] as Map?)?[when] as num?)?.toInt() ?? 0;
    Widget stat(String label, String value) => Container(
          width: 150,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: p.muted.withAlpha(60)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(value, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            const SizedBox(height: 2),
            Text(label, style: TextStyle(color: p.muted, fontSize: 12)),
          ]),
        );
    final top = ((h['top'] as List?) ?? const []).whereType<Map>().toList();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AdminSection(
        title: 'Reading health',
        subtitle: 'Counts only — from one-tap reports (a redacted shape, never a '
            'message or a receipt image)',
        icon: Icons.monitor_heart_outlined,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 8, runSpacing: 8, children: [
            stat('Messages not read · 7 days', '${n('sms', 'week')}'),
            stat('Receipts not read · 7 days', '${n('receipt', 'week')}'),
            stat('Messages not read · 30 days', '${n('sms', 'month')}'),
            stat('Receipts not read · 30 days', '${n('receipt', 'month')}'),
            stat('Statements not fully read · 30 days', '${n('statement', 'month')}'),
            stat('Different formats · 30 days', '${h['formats_reported'] ?? 0}'),
            stat('Learned (in everyone’s app)', '${h['learned'] ?? 0}'),
            stat('Waiting · disagree', '${h['waiting'] ?? 0} · ${h['disagree'] ?? 0}'),
          ]),
          if (top.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('Most reported — tap one to see it and hand it to Claude',
                style: TextStyle(color: p.muted, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            for (final t in top)
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => _openReports('${t['fp']}'),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                  child: Row(children: [
                    Icon(_sourceIcon(t['source']),
                        size: 16, color: p.muted),
                    const SizedBox(width: 8),
                    Expanded(
                        child: Text('${t['fp']}',
                            style: const TextStyle(fontFamily: 'monospace', fontSize: 12))),
                    Text('${t['reports']} · last ${_short(t['last_at'])}',
                        style: TextStyle(color: p.muted, fontSize: 12)),
                    const SizedBox(width: 4),
                    Icon(Icons.chevron_right_rounded, size: 18, color: p.muted),
                  ]),
                ),
              ),
          ],
        ]),
      ),
    );
  }

  /// What a report came from: a money SMS, a receipt, a bank statement.
  static IconData _sourceIcon(Object? source) => switch (source) {
        'receipt' => Icons.receipt_long_rounded,
        'statement' => Icons.account_balance_rounded,
        _ => Icons.sms_rounded,
      };
  static String _sourceName(Object? source) => switch (source) {
        'receipt' => 'Receipt',
        'statement' => 'Statement',
        _ => 'Message',
      };

  static String _short(Object? iso) {
    final d = DateTime.tryParse('${iso ?? ''}')?.toLocal();
    if (d == null) return '—';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  /// One reported format: the redacted shapes people sent, a "Copy for
  /// Claude" text to paste into the Claude conversation that keeps the
  /// Wallet Diary's readers, and "Mark fixed" to answer everyone who sent
  /// it (their Help & feedback shows the reply).
  Future<void> _openReports(String fp) async {
    Map<String, dynamic> d;
    try {
      d = await _api.get('/admin/api/wallet-formats/reports/$fp');
    } on AdminApiException catch (e) {
      if (mounted) adminToast(context, e.message, error: true);
      return;
    }
    if (!mounted) return;
    final shapes = ((d['shapes'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
    final text = '${d['claude_text'] ?? ''}';
    final open = (d['open'] as num?)?.toInt() ?? 0;
    final total = (d['reports'] as num?)?.toInt() ?? 0;
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) {
        final p = ctx.adm;
        return AlertDialog(
          title: Text('Format $fp · ${_sourceName(d['source']).toLowerCase()}'),
          content: SizedBox(
            width: 640,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('$total report${total == 1 ? '' : 's'} · $open still open · '
                      'redacted on the person’s phone — no names, numbers or amounts',
                      style: TextStyle(color: p.muted, fontSize: 12)),
                  const SizedBox(height: 10),
                  for (final g in shapes) ...[
                    Text('${g['count']} × ', style: TextStyle(color: p.muted, fontSize: 12)),
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(top: 2, bottom: 10),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: p.muted.withAlpha(60)),
                      ),
                      child: SelectableText('${g['shape']}',
                          style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
                    ),
                  ],
                  Text('1. Copy for Claude → paste it in the Claude conversation; it adds '
                      'the reader and a test.\n2. After the release with the fix, Mark fixed: '
                      'everyone who sent it gets the reply in Help & feedback.',
                      style: TextStyle(color: p.muted, fontSize: 12)),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
            OutlinedButton.icon(
              onPressed: open == 0 ? null : () => Navigator.pop(ctx, 'fixed'),
              icon: const Icon(Icons.task_alt_rounded, size: 18),
              label: const Text('Mark fixed…'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, 'copy'),
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('Copy for Claude'),
            ),
          ],
        );
      },
    );
    if (!mounted || action == null) return;
    if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: text));
      // Copied for Claude = the fix has started: everyone who sent this
      // format sees "Being fixed" (and one quiet notification).
      var started = 0;
      try {
        final r = await _api.post('/admin/api/wallet-formats/reports/$fp/working', {});
        started = (r['updated'] as num?)?.toInt() ?? 0;
      } on AdminApiException catch (_) {}
      if (mounted) {
        adminToast(context,
            'Copied — paste it in the Claude conversation${started > 0 ? ' · $started marked Being fixed' : ''}');
      }
      return;
    }
    // Mark fixed: one reply to everyone who sent this format.
    final note = TextEditingController(
        text: 'Thank you! Your Wallet Diary now reads this format — update '
            'Ozily and it records it for you.');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Mark fixed'),
        content: SizedBox(
          width: 480,
          child: TextField(
            controller: note,
            maxLines: 4,
            maxLength: 500,
            decoration: const InputDecoration(
                labelText: 'Reply each person sees in Help & feedback'),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Mark fixed')),
        ],
      ),
    );
    final reply = note.text.trim();
    // (Not disposed: the dialog's field is still fading out.)
    if (ok != true || !mounted) return;
    try {
      final r = await _api.post('/admin/api/wallet-formats/reports/$fp/resolve',
          {'status': 'done', 'note': reply});
      if (!mounted) return;
      adminToast(context, 'Marked fixed · ${r['updated'] ?? 0} answered');
      await _load();
    } on AdminApiException catch (e) {
      if (mounted) adminToast(context, e.message, error: true);
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final r = await _api.get('/admin/api/wallet-formats');
      if (!mounted) return;
      setState(() {
        _rows = ((r['formats'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => e.cast<String, dynamic>())
            .toList();
        _health = (r['health'] as Map?)?.cast<String, dynamic>();
        _agree = (r['agree'] as num?)?.toInt() ?? 5;
        _days = (r['days'] as num?)?.toInt() ?? 30;
        _error = null;
      });
    } on AdminApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _act(String fp, String action) async {
    setState(() => _saving.add(fp));
    try {
      await _api.post('/admin/api/wallet-formats/$fp', {'action': action});
      if (!mounted) return;
      adminToast(context, switch (action) {
        'promote' => 'Shared with everyone’s app',
        'revoke' => 'Taken out of everyone’s app',
        _ => 'Back to people’s agreement',
      }, kind: action == 'revoke' ? AdminToastKind.warning : AdminToastKind.success);
      await _load();
    } on AdminApiException catch (e) {
      if (mounted) adminToast(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _saving.remove(fp));
    }
  }

  static (String, Color) _status(String s) => switch (s) {
        'disagree' => ('People disagree', kAdminRed),
        // Agreed by 5 people within an hour: promote it if it's real.
        'held' => ('Held — agreed in a rush', const Color(0xFF7C3AED)),
        'waiting' => ('Waiting for agreement', const Color(0xFFD97706)),
        'learned' => ('In everyone’s app', const Color(0xFF16A34A)),
        _ => ('Revoked', const Color(0xFF64748B)),
      };

  static String _roles(Map? roles) => roles == null || roles.isEmpty
      ? '—'
      : (roles.entries.toList()..sort((a, b) => (a.value as num).compareTo(b.value as num)))
          .map((e) => '${e.key} = tag ${(e.value as num).toInt() + 1}')
          .join(' · ');

  @override
  Widget build(BuildContext context) {
    final p = context.adm;
    final open = _rows
        .where((r) => r['status'] == 'disagree' || r['status'] == 'waiting' || r['status'] == 'held')
        .length;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        AdminPageTitle(
          icon: Icons.auto_fix_high_rounded,
          title: 'Wallet formats',
          subtitle: 'Shared automatically when $_agree people agree with no one '
              'disagreeing within $_days days · $open need a look — shapes only, '
              'never values or who',
          trailing: IconButton.filledTonal(
            tooltip: 'Refresh',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ),
        if (_error == null && _health != null) _healthCard(),
        if (_error != null)
          Text(_error!, style: const TextStyle(color: kAdminRed))
        else if (_rows.isEmpty && !_loading)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text('No new formats yet.',
                textAlign: TextAlign.center, style: TextStyle(color: p.muted)),
          )
        else
          for (final r in _rows)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: AdminSection(
                title: '${_sourceName(r['source'])} · ${r['fp']}',
                subtitle: '${r['people'] ?? 0} people · last ${r['last_at'] ?? '—'}',
                icon: _sourceIcon(r['source']),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Builder(builder: (_) {
                    final (label, color) = _status('${r['status']}');
                    return Chip(
                      label: Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w600)),
                      side: BorderSide(color: color.withAlpha(120)),
                      backgroundColor: color.withAlpha(20),
                    );
                  }),
                  const SizedBox(height: 8),
                  SelectableText('${r['shape']}',
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 13)),
                  const SizedBox(height: 8),
                  for (final l in ((r['lessons'] as List?) ?? const []).whereType<Map>())
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                          '${l['people']} ${l['people'] == 1 ? 'person' : 'people'}'
                          // Accounts that don't count (new, or one person's several).
                          '${(l['accounts'] ?? l['people']) != l['people'] ? ' (${l['accounts']} accounts)' : ''}: '
                          '${l['kind']}${(l['provider'] ?? '') == '' ? '' : ' · ${l['provider']}'} · '
                          '${_roles(l['roles'] as Map?)}',
                          style: TextStyle(color: p.muted, fontSize: 12)),
                    ),
                  const SizedBox(height: 6),
                  if (_saving.contains(r['fp']))
                    const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  else
                    Wrap(spacing: 8, children: [
                      if (r['status'] != 'learned')
                        FilledButton.tonalIcon(
                          onPressed: () => _act('${r['fp']}', 'promote'),
                          icon: const Icon(Icons.public_rounded, size: 18),
                          label: const Text('Share with everyone'),
                        ),
                      if (r['status'] != 'revoked')
                        OutlinedButton.icon(
                          onPressed: () => _act('${r['fp']}', 'revoke'),
                          icon: const Icon(Icons.block_rounded, size: 18),
                          label: const Text('Revoke'),
                        ),
                      if (r['status'] == 'learned' || r['status'] == 'revoked')
                        TextButton(
                          onPressed: () => _act('${r['fp']}', 'reset'),
                          child: const Text('Back to agreement'),
                        ),
                    ]),
                ]),
              ),
            ),
      ],
    );
  }
}
