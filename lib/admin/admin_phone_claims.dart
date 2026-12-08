import 'package:flutter/material.dart';

import 'admin_api.dart';
import 'admin_widgets.dart';

const Color _green = Color(0xFF16A34A);
const Color _amber = Color(0xFFD97706);

/// "This is my number now" (server routers/phone_claims.py): someone signing
/// up says a number another account holds is theirs now. The holder answers
/// first in their Profile — "not mine any more" moves it by itself. What
/// lands here: holders who said it's still theirs, and claims nobody
/// answered. Approve moves the number; the holder keeps everything else.
class AdminPhoneClaimsPage extends StatefulWidget {
  const AdminPhoneClaimsPage({super.key});

  @override
  State<AdminPhoneClaimsPage> createState() => _AdminPhoneClaimsPageState();
}

class _AdminPhoneClaimsPageState extends State<AdminPhoneClaimsPage> {
  final _api = AdminApi.instance;
  List<Map<String, dynamic>> _rows = const [];
  Map<String, dynamic> _counts = const {};
  String? _status = 'disputed';
  bool _loading = false;
  String? _error;
  final Set<int> _saving = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final r = await _api.get('/admin/api/phone-claims${_status == null ? '' : '?status=$_status'}');
      if (!mounted) return;
      setState(() {
        _rows = ((r['claims'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => e.cast<String, dynamic>())
            .toList();
        _counts = (r['counts'] as Map?)?.cast<String, dynamic>() ?? const {};
        _error = null;
      });
    } on AdminApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _act(Map<String, dynamic> c, String action) async {
    final id = (c['id'] as num).toInt();
    if (action == 'approve') {
      final yes = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text('Move ${c['phone']}?'),
          content: Text('It leaves ${(c['holder'] as Map?)?['username'] ?? 'its account'} '
              '(who is told) and can be used to sign up with ${c['email']}. '
              'Only do this when you’re satisfied it’s theirs now.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Move it')),
          ],
        ),
      );
      if (yes != true) return;
    }
    setState(() => _saving.add(id));
    try {
      await _api.post('/admin/api/phone-claims/$id', {'action': action});
      if (!mounted) return;
      adminToast(
          context,
          action == 'approve'
              ? '${c['phone']} moved — ${c['email']} can sign up with it'
              : 'Claim on ${c['phone']} turned down',
          kind: action == 'approve' ? AdminToastKind.success : AdminToastKind.info);
      _load();
    } on AdminApiException catch (e) {
      if (mounted) adminToast(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _saving.remove(id));
    }
  }

  static (String, Color) _look(String? s) => switch (s) {
        'disputed' => ('Holder says it’s still theirs', kAdminRed),
        'open' => ('Waiting for the holder', _amber),
        'approved' => ('Moved', _green),
        _ => ('Turned down', const Color(0xFF64748B)),
      };

  @override
  Widget build(BuildContext context) {
    final p = context.adm;
    int n(String k) => (_counts[k] as num?)?.toInt() ?? 0;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        AdminPageTitle(
          icon: Icons.sim_card_alert_rounded,
          title: 'Number claims',
          subtitle: '${n('disputed')} for you to decide · ${n('open')} waiting for the holder',
          trailing: IconButton.filledTonal(
            tooltip: 'Refresh',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SegmentedButton<String?>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'disputed', label: Text('To decide')),
              ButtonSegment(value: 'open', label: Text('Waiting')),
              ButtonSegment(value: null, label: Text('All')),
            ],
            selected: {_status},
            onSelectionChanged: (s) {
              setState(() => _status = s.first);
              _load();
            },
          ),
        ),
        const SizedBox(height: 14),
        if (_error != null)
          Text(_error!, style: const TextStyle(color: kAdminRed))
        else if (_rows.isEmpty && !_loading)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text('Nothing here.', textAlign: TextAlign.center, style: TextStyle(color: p.muted)),
          )
        else
          AdminSection(
            title: 'Claims',
            subtitle: 'The holder answers first in Profile. Approve only when the '
                'number has clearly changed hands — e.g. the holder hasn’t been seen '
                'for months, or the claimant shows proof through Report a problem.',
            icon: Icons.list_alt_rounded,
            child: Column(children: [for (final c in _rows) _row(context, c)]),
          ),
      ],
    );
  }

  Widget _row(BuildContext context, Map<String, dynamic> c) {
    final p = context.adm;
    final id = (c['id'] as num).toInt();
    final (label, color) = _look(c['status'] as String?);
    final h = (c['holder'] as Map?)?.cast<String, dynamic>();
    final open = c['status'] == 'open' || c['status'] == 'disputed';
    String day(Object? iso) {
      final d = DateTime.tryParse('${iso ?? ''}')?.toLocal();
      return d == null ? '—' : '${d.day}/${d.month}/${d.year}';
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text('${c['phone']}', style: TextStyle(color: p.text, fontWeight: FontWeight.w700, fontSize: 15)),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(color: color.withValues(alpha: .14), borderRadius: BorderRadius.circular(99)),
            child: Text(label, style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w700)),
          ),
          Text('asked ${day(c['created_at'])}', style: TextStyle(color: p.muted, fontSize: 12)),
        ]),
        const SizedBox(height: 4),
        Text('Claimant: ${c['name'] ?? '—'} · ${c['email']}', style: TextStyle(color: p.text, fontSize: 13)),
        if ((c['note'] ?? '').toString().isNotEmpty)
          Text('“${c['note']}”', style: TextStyle(color: p.muted, fontSize: 12.5)),
        Text(
            h == null
                ? 'Holder: account gone'
                : 'Holder: ${h['username']} · ${h['email']} · last seen ${day(h['last_seen'])}'
                    '${h['still_has_number'] == true ? '' : ' · no longer has it'}',
            style: TextStyle(color: p.text, fontSize: 13)),
        if ((c['holder_note'] ?? '').toString().isNotEmpty)
          Text('Holder: “${c['holder_note']}”', style: TextStyle(color: p.muted, fontSize: 12.5)),
        if (open) ...[
          const SizedBox(height: 6),
          _saving.contains(id)
              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : Wrap(spacing: 8, children: [
                  FilledButton.tonal(onPressed: () => _act(c, 'approve'), child: const Text('Move the number')),
                  TextButton(onPressed: () => _act(c, 'reject'), child: const Text('Turn down')),
                ]),
        ],
        Divider(color: p.border, height: 20),
      ]),
    );
  }
}
