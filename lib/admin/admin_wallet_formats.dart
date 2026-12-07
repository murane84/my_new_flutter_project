import 'package:flutter/material.dart';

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
      });
      await _load();
    } on AdminApiException catch (e) {
      if (mounted) adminToast(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _saving.remove(fp));
    }
  }

  static (String, Color) _status(String s) => switch (s) {
        'disagree' => ('People disagree', kAdminRed),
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
    final open = _rows.where((r) => r['status'] == 'disagree' || r['status'] == 'waiting').length;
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
                title: '${r['source'] == 'receipt' ? 'Receipt' : 'Message'} · ${r['fp']}',
                subtitle: '${r['people'] ?? 0} people · last ${r['last_at'] ?? '—'}',
                icon: r['source'] == 'receipt' ? Icons.receipt_long_rounded : Icons.sms_rounded,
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
                          '${l['people']} ${l['people'] == 1 ? 'person' : 'people'}: '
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
