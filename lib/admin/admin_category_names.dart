import 'package:flutter/material.dart';

import 'admin_api.dart';
import 'admin_widgets.dart';

/// Category names people made in My Wallet Diary, shared by agreement
/// (server routers/pochi_categories.py): offered to everyone once 5 people
/// made the same one on their own, a keyword once 5 gave the same word.
/// Reports hide a name until the team looks. Here: everything, including
/// names still waiting — show, hide or ban a name, ban a keyword, and keep
/// the block list. Never who made or reported what.
const Color _green = Color(0xFF16A34A);
const Color _amber = Color(0xFFD97706);

class AdminCategoryNamesPage extends StatefulWidget {
  const AdminCategoryNamesPage({super.key});

  @override
  State<AdminCategoryNamesPage> createState() => _AdminCategoryNamesPageState();
}

class _AdminCategoryNamesPageState extends State<AdminCategoryNamesPage> {
  final _api = AdminApi.instance;
  final _search = TextEditingController();
  List<Map<String, dynamic>> _rows = const [];
  Map<String, dynamic> _counts = const {};
  int _threshold = 5;
  int _reportsToHide = 3;
  String? _status; // null = all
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
        if (_status != null) 'status=$_status',
      ].join('&');
      final r = await _api.get('/admin/api/category-names?$qs');
      if (!mounted) return;
      setState(() {
        _rows = ((r['categories'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => e.cast<String, dynamic>())
            .toList();
        _counts = (r['counts'] as Map?)?.cast<String, dynamic>() ?? const {};
        _threshold = (r['threshold'] as num?)?.toInt() ?? 5;
        _reportsToHide = (r['reports_to_hide'] as num?)?.toInt() ?? 3;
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
    setState(() => _saving.add(id));
    try {
      final r = await _api.post('/admin/api/category-names/$id', {'action': action});
      if (!mounted) return;
      setState(() => _rows = [for (final x in _rows) (x['id'] == id) ? r : x]);
      final name = '“${c['sw']}”';
      adminToast(
          context,
          switch (action) {
            'show' => '$name is in everyone’s suggestions — reports won’t hide it again',
            'hide' => '$name is out of everyone’s suggestions',
            'ban' => '$name is banned — never shown, never counted',
            _ => '$name is allowed again',
          },
          kind: action == 'show' || action == 'unban'
              ? AdminToastKind.success
              : AdminToastKind.warning);
      _load(); // counts
    } on AdminApiException catch (e) {
      if (mounted) adminToast(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _saving.remove(id));
    }
  }

  Future<void> _banWord(Map<String, dynamic> c, Map<String, dynamic> w) async {
    final banned = w['banned'] != true;
    try {
      final r = await _api.post(
          '/admin/api/category-words/${(w['id'] as num).toInt()}', {'banned': banned});
      if (!mounted) return;
      setState(() {
        final words = [
          for (final x in (c['words'] as List? ?? const []))
            (x as Map)['id'] == w['id'] ? r : x,
        ];
        _rows = [
          for (final x in _rows) x['id'] == c['id'] ? {...x, 'words': words} : x,
        ];
      });
      adminToast(context,
          banned ? '“${w['word']}” won’t be offered' : '“${w['word']}” can be offered again',
          kind: banned ? AdminToastKind.warning : AdminToastKind.success);
    } on AdminApiException catch (e) {
      if (mounted) adminToast(context, e.message, error: true);
    }
  }

  Future<void> _editBlocked() async {
    Map<String, dynamic> r;
    try {
      r = await _api.get('/admin/api/blocked-words');
    } on AdminApiException catch (e) {
      if (mounted) adminToast(context, e.message, error: true);
      return;
    }
    if (!mounted) return;
    final words = [for (final w in (r['words'] as List? ?? const [])) '$w'];
    final ctrl = TextEditingController(text: words.join('\n'));
    final save = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Blocked words'),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
                'On top of ${r['builtin'] ?? 0} built in (common offensive words, '
                'English and Swahili). A name or keyword with one of these is refused, '
                'and shared ones with it leave everyone’s suggestions at once. One per line.',
                style: TextStyle(color: context.adm.muted, fontSize: 12.5)),
            const SizedBox(height: 10),
            TextField(
              controller: ctrl,
              minLines: 6,
              maxLines: 12,
              decoration: InputDecoration(
                hintText: 'word\nanother word',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Save')),
        ],
      ),
    );
    final text = ctrl.text;
    // (Not disposed: the dialog's field is still on screen while it fades out.)
    if (save != true || !mounted) return;
    try {
      final out = await _api.post('/admin/api/blocked-words', {
        'words': [
          for (final w in text.split(RegExp(r'[\n,]')))
            if (w.trim().isNotEmpty) w.trim(),
        ],
      });
      if (!mounted) return;
      adminToast(context, '${(out['words'] as List?)?.length ?? 0} blocked words saved',
          kind: AdminToastKind.success);
      _load();
    } on AdminApiException catch (e) {
      if (mounted) adminToast(context, e.message, error: true);
    }
  }

  static (String, Color) _statusLook(String? s) => switch (s) {
        'live' => ('Shared', _green),
        'hidden' => ('Hidden', _amber),
        'banned' => ('Banned', kAdminRed),
        'held' => ('Held — agreed in a rush', Color(0xFF7C3AED)),
        _ => ('Waiting', const Color(0xFF64748B)),
      };

  @override
  Widget build(BuildContext context) {
    final p = context.adm;
    int n(String k) => (_counts[k] as num?)?.toInt() ?? 0;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        AdminPageTitle(
          icon: Icons.category_rounded,
          title: 'Category names',
          subtitle: '${n('live')} shared · ${n('held')} held for you · '
              '${n('pending')} waiting for $_threshold people · '
              '${n('hidden')} hidden · ${n('banned')} banned',
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton.filledTonal(
              tooltip: 'Blocked words',
              onPressed: _editBlocked,
              icon: const Icon(Icons.block_rounded),
            ),
            const SizedBox(width: 6),
            IconButton.filledTonal(
              tooltip: 'Refresh',
              onPressed: _loading ? null : _load,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ]),
        ),
        LayoutBuilder(builder: (context, box) {
          final filter = SegmentedButton<String?>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: null, label: Text('All')),
              ButtonSegment(value: 'live', label: Text('Shared')),
              ButtonSegment(value: 'held', label: Text('Held')),
              ButtonSegment(value: 'pending', label: Text('Waiting')),
              ButtonSegment(value: 'hidden', label: Text('Hidden')),
              ButtonSegment(value: 'banned', label: Text('Banned')),
            ],
            selected: {_status},
            onSelectionChanged: (s) {
              setState(() => _status = s.first);
              _load();
            },
          );
          final search = TextField(
            controller: _search,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _load(),
            decoration: InputDecoration(
              isDense: true,
              hintText: 'Search names',
              prefixIcon: const Icon(Icons.search_rounded),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
          );
          // One row on wide screens; on a phone the filter under the search,
          // scrolling sideways on its own if it must.
          if (box.maxWidth >= 760) {
            return Row(children: [Expanded(child: search), const SizedBox(width: 10), filter]);
          }
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            search,
            const SizedBox(height: 8),
            SingleChildScrollView(scrollDirection: Axis.horizontal, child: filter),
          ]);
        }),
        const SizedBox(height: 14),
        if (_error != null)
          Text(_error!, style: const TextStyle(color: kAdminRed))
        else if (_rows.isEmpty && !_loading)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text('No category names here yet.',
                textAlign: TextAlign.center, style: TextStyle(color: p.muted)),
          )
        else
          AdminSection(
            title: 'Names people made',
            subtitle: 'Shared by itself once $_threshold established people made the '
                'same one (one person however many accounts); $_threshold within an '
                'hour wait for you, and $_reportsToHide reports hide it until you look. '
                'Most reported first.',
            icon: Icons.list_alt_rounded,
            child: Column(children: [for (final c in _rows) _row(context, c)]),
          ),
      ],
    );
  }

  Widget _row(BuildContext context, Map<String, dynamic> c) {
    final p = context.adm;
    final id = (c['id'] as num).toInt();
    final status = c['status'] as String?;
    final (label, color) = _statusLook(status);
    final users = (c['users'] as num?)?.toInt() ?? 0;
    final reports = (c['reports'] as num?)?.toInt() ?? 0;
    final words = [for (final w in (c['words'] as List? ?? const [])) (w as Map).cast<String, dynamic>()];
    final sw = '${c['sw']}', en = '${c['en']}';
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 12),
      leading: CircleAvatar(radius: 14, backgroundColor: Color((c['color'] as num?)?.toInt() ?? 0xFF64748B)),
      title: Text(sw == en ? sw : '$sw · $en',
          style: TextStyle(
              color: status == 'banned' ? p.muted : p.text,
              decoration: status == 'banned' ? TextDecoration.lineThrough : null)),
      subtitle: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
              color: color.withValues(alpha: .14), borderRadius: BorderRadius.circular(99)),
          child: Text(label, style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w700)),
        ),
        Text(
            '${c['income'] == true ? 'Income' : 'Spending'} · made by $users'
            '${reports > 0 ? ' · $reports report${reports == 1 ? '' : 's'}' : ''}'
            '${c['reviewed'] == true ? ' · kept by the team' : ''}',
            style: TextStyle(color: reports > 0 ? _amber : p.muted, fontSize: 12)),
      ]),
      trailing: _saving.contains(id)
          ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
          : PopupMenuButton<String>(
              tooltip: 'Actions',
              onSelected: (a) => _act(c, a),
              itemBuilder: (_) => [
                if (status != 'live')
                  const PopupMenuItem(value: 'show', child: Text('Show to everyone')),
                if (status == 'live' || status == 'pending' || status == 'held')
                  const PopupMenuItem(value: 'hide', child: Text('Hide')),
                if (status != 'banned')
                  const PopupMenuItem(value: 'ban', child: Text('Ban (never shown or counted)')),
                if (status == 'banned' || status == 'hidden')
                  const PopupMenuItem(value: 'unban', child: Text('Allow again')),
              ],
            ),
      children: [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: words.isEmpty
              ? Text('No keywords yet.', style: TextStyle(color: p.muted, fontSize: 12.5))
              : Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final w in words)
                    InputChip(
                      label: Text('${w['word']} · ${w['users']}'),
                      selected: ((w['users'] as num?)?.toInt() ?? 0) >= _threshold && w['banned'] != true,
                      showCheckmark: false,
                      tooltip: w['banned'] == true
                          ? 'Banned — tap to allow'
                          : 'Tap to ban this keyword',
                      avatar: w['banned'] == true ? const Icon(Icons.block_rounded, size: 16) : null,
                      onPressed: () => _banWord(c, w),
                    ),
                ]),
        ),
      ],
    );
  }
}
