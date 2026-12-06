import 'package:flutter/material.dart';

import 'admin_api.dart';
import 'admin_widgets.dart';

/// Wallet names people added in My Wallet Diary (a SACCOS, a VICOBA…) and
/// that everyone can pick (server routers/pochi_names.py). Only the name,
/// type and colour exist here — never who uses it. Hiding a name takes it
/// out of everyone's list; people who already use it keep their own copy.
class AdminWalletNamesPage extends StatefulWidget {
  const AdminWalletNamesPage({super.key});

  @override
  State<AdminWalletNamesPage> createState() => _AdminWalletNamesPageState();
}

class _AdminWalletNamesPageState extends State<AdminWalletNamesPage> {
  final _api = AdminApi.instance;
  final _search = TextEditingController();
  List<Map<String, dynamic>> _rows = const [];
  Map<String, dynamic> _counts = const {};
  bool? _hidden; // null = all
  bool _loading = false;
  String? _error;
  final Set<int> _saving = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final q = _search.text.trim();
      final qs = <String>[
        'limit=200',
        if (q.isNotEmpty) 'q=${Uri.encodeQueryComponent(q)}',
        if (_hidden != null) 'hidden=$_hidden',
      ].join('&');
      final r = await _api.get('/admin/api/wallet-names?$qs');
      if (!mounted) return;
      setState(() {
        _rows = ((r['names'] as List?) ?? const [])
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

  Future<void> _setHidden(Map<String, dynamic> n, bool hidden) async {
    final id = (n['id'] as num).toInt();
    setState(() => _saving.add(id));
    try {
      final r = await _api.post('/admin/api/wallet-names/$id', {'hidden': hidden});
      if (!mounted) return;
      setState(() {
        _rows = [for (final x in _rows) (x['id'] == id) ? r : x];
        final shown = (_counts['shown'] as num?)?.toInt() ?? 0;
        final hid = (_counts['hidden'] as num?)?.toInt() ?? 0;
        _counts = {
          'shown': shown + (hidden ? -1 : 1),
          'hidden': hid + (hidden ? 1 : -1),
        };
      });
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(hidden
              ? '“${n['name']}” is hidden from everyone’s list'
              : '“${n['name']}” is back in everyone’s list')));
    } on AdminApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _saving.remove(id));
    }
  }

  static String _kind(String? k) => switch (k) {
        'bank' => 'Bank',
        'mobile' => 'Mobile money',
        _ => 'Other',
      };

  @override
  Widget build(BuildContext context) {
    final p = context.adm;
    final shown = (_counts['shown'] as num?)?.toInt() ?? 0;
    final hid = (_counts['hidden'] as num?)?.toInt() ?? 0;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        AdminPageTitle(
          icon: Icons.account_balance_wallet_rounded,
          title: 'Wallet names',
          subtitle: '$shown in everyone’s list · $hid hidden — names only, '
              'never who uses them',
          trailing: IconButton.filledTonal(
            tooltip: 'Refresh',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ),
        Row(children: [
          Expanded(
            child: TextField(
              controller: _search,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _load(),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Search names',
                prefixIcon: const Icon(Icons.search_rounded),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ),
          const SizedBox(width: 10),
          SegmentedButton<bool?>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: null, label: Text('All')),
              ButtonSegment(value: false, label: Text('Shown')),
              ButtonSegment(value: true, label: Text('Hidden')),
            ],
            selected: {_hidden},
            onSelectionChanged: (s) {
              setState(() => _hidden = s.first);
              _load();
            },
          ),
        ]),
        const SizedBox(height: 14),
        if (_error != null)
          Text(_error!, style: const TextStyle(color: kAdminRed))
        else if (_rows.isEmpty && !_loading)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text('No wallet names here yet.',
                textAlign: TextAlign.center, style: TextStyle(color: p.muted)),
          )
        else
          AdminSection(
            title: 'Names people added',
            subtitle: 'Hide anything inappropriate or personal — it leaves '
                'everyone’s list at once.',
            icon: Icons.list_alt_rounded,
            child: Column(children: [
              for (final n in _rows)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    radius: 16,
                    backgroundColor: Color((n['color'] as num?)?.toInt() ?? 0xFF64748B),
                  ),
                  title: Text(
                    '${n['name']}',
                    style: TextStyle(
                        color: n['hidden'] == true ? p.muted : p.text,
                        decoration:
                            n['hidden'] == true ? TextDecoration.lineThrough : null),
                  ),
                  subtitle: Text(
                      '${_kind(n['kind'] as String?)} · used by ${n['users'] ?? 0}',
                      style: TextStyle(color: p.muted, fontSize: 12)),
                  trailing: _saving.contains((n['id'] as num).toInt())
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : TextButton.icon(
                          onPressed: () => _setHidden(n, n['hidden'] != true),
                          icon: Icon(n['hidden'] == true
                              ? Icons.visibility_rounded
                              : Icons.visibility_off_rounded),
                          label: Text(n['hidden'] == true ? 'Show' : 'Hide'),
                        ),
                ),
            ]),
          ),
      ],
    );
  }
}
