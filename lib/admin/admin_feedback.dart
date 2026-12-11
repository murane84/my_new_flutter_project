import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'admin_api.dart';
import 'admin_widgets.dart';
import '../widgets/edge_scroll_row.dart';
import '../utils/motion.dart';
import '../utils/radii.dart';

/// Feedback from the app's "Send feedback" page: read, triage (Seen /
/// Planned / Done / Not planned) and reply — the person sees the status and
/// reply in the app, and gets a push.
class AdminFeedbackPage extends StatefulWidget {
  const AdminFeedbackPage(
      {super.key, required this.onChanged, this.area, this.onArea});
  final VoidCallback onChanged;
  /// Only feedback from one part of the app ('wallet': Wallet Diary's
  /// "Report a problem"). Null: everything.
  final String? area;
  final ValueChanged<String?>? onArea;

  @override
  State<AdminFeedbackPage> createState() => _AdminFeedbackPageState();
}

class _AdminFeedbackPageState extends State<AdminFeedbackPage> {
  final _api = AdminApi.instance;
  final List<Map<String, dynamic>> _rows = [];
  Map<String, dynamic> _counts = const {};
  num? _avg;
  String? _status; // null = all
  late String? _area = widget.area;
  bool _loading = false;
  bool _more = true;
  String? _error;

  /// Reports whose long message is shown in full.
  final _open = <Object?>{};

  /// Status steps taken but not yet sent (Seen / Planned / Being fixed):
  /// shown at once, sent after [_undoFor] so a mis-tap or a change of mind
  /// never reaches the person. Id → (status before, timer).
  final _pending = <Object?, (String, Timer)>{};
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _undoBar;
  Object? _undoId; // whose step the Undo bar is for
  static const _undoFor = Duration(seconds: 5);

  /// The order a report moves through; Not planned stands apart.
  static const _track = [
    ('seen', 'Seen', Icons.visibility_rounded),
    ('planned', 'Planned', Icons.construction_rounded),
    ('working', 'Being fixed', Icons.build_circle_rounded),
    ('done', 'Done', Icons.check_circle_rounded),
  ];
  static const _closed = {'done', 'wontfix'};

  static String _label(String s) => switch (s) {
        'new' => 'New',
        'seen' => 'Seen',
        'planned' => 'Planned',
        'working' => 'Being fixed',
        'done' => 'Done',
        'wontfix' => 'Not planned',
        _ => s,
      };

  static const _statuses = [
    (null, 'All', Icons.all_inbox_rounded),
    ('new', 'New', Icons.fiber_new_rounded),
    ('seen', 'Seen', Icons.visibility_rounded),
    ('planned', 'Planned', Icons.construction_rounded),
    ('working', 'Being fixed', Icons.build_circle_rounded),
    ('done', 'Done', Icons.check_circle_rounded),
    ('wontfix', 'Not planned', Icons.do_not_disturb_on_rounded),
  ];

  static (Color, IconData, String) _kind(String? k) => switch (k) {
        'problem' => (const Color(0xFFEF5350), Icons.bug_report_rounded,
            'Problem'),
        'praise' => (const Color(0xFFE91E63), Icons.favorite_rounded,
            'Love it'),
        'idea' => (const Color(0xFFFF9100), Icons.lightbulb_rounded, 'Idea'),
        'help' => (const Color(0xFF00897B), Icons.support_agent_rounded,
            'Help request'),
        _ => (const Color(0xFF78909C), Icons.chat_bubble_rounded, 'Other'),
      };

  static Color _statusColor(String s) => switch (s) {
        'new' => kAdminRed,
        'seen' => const Color(0xFF7C4DFF),
        'planned' => const Color(0xFF2979FF),
        'working' => const Color(0xFFFF9100),
        'done' => const Color(0xFF00C853),
        _ => const Color(0xFF9E9E9E),
      };

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  @override
  void dispose() {
    // Leaving the page sends what was waiting (it was meant).
    for (final e in _pending.entries.toList()) {
      e.value.$2.cancel();
      final f = _rows.firstWhere((x) => x['id'] == e.key, orElse: () => const {});
      if (f.isNotEmpty) {
        _api.post('/admin/api/feedback/${e.key}', {'status': f['status']})
            .then((_) => widget.onChanged(), onError: (_) {});
      }
    }
    _pending.clear();
    super.dispose();
  }

  /// A step on the track. Seen / Planned / Being fixed wait [_undoFor]
  /// before they're sent (only the last one is); Done and Not planned ask
  /// for the reply the person gets with it; reopening a closed one asks.
  Future<void> _step(Map<String, dynamic> f, String to) async {
    final now = (f['status'] ?? 'new').toString();
    if (to == now) return;
    if (to == 'done' || to == 'wontfix') {
      // A step still waiting is dropped: the reply says where it stands.
      _cancelPending(f['id']);
      return _close(f, to);
    }
    if (_closed.contains(now) && !_pending.containsKey(f['id'])) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Reopen this report?'),
          content: Text('It\'s ${_label(now)}. Moving it to ${_label(to)} shows the '
              'person it\'s open again${'${f['reply'] ?? ''}'.trim().isEmpty ? '' : ' — your last reply still shows, so edit it if it says fixed'}.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Move to ${_label(to)}')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    final id = f['id'];
    final was = _pending[id]?.$1 ?? now;
    _pending.remove(id)?.$2.cancel();
    _setLocal(id, to);
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    if (to == was) return; // back where it started: nothing to send
    _pending[id] = (was, Timer(_undoFor, () => _send(id)));
    // Closed by hand when the time is up: a SnackBar with an action may
    // otherwise stay until it's dismissed.
    _undoId = id;
    _undoBar = adminToast(context, '${_label(to)} — sent to them in ${_undoFor.inSeconds} s',
        kind: AdminToastKind.info,
        duration: _undoFor,
        actionLabel: 'Undo',
        onAction: () => _cancelPending(id));
  }

  void _setLocal(Object? id, String status) {
    final i = _rows.indexWhere((x) => x['id'] == id);
    if (i >= 0) setState(() => _rows[i] = {..._rows[i], 'status': status});
  }

  void _cancelPending(Object? id, {bool restore = true}) {
    final p = _pending.remove(id);
    if (p == null) return;
    p.$2.cancel();
    if (mounted) ScaffoldMessenger.of(context).hideCurrentSnackBar();
    if (restore && mounted) _setLocal(id, p.$1);
  }

  Future<void> _send(Object? id) async {
    if (_pending.remove(id) == null || !mounted) return;
    if (_undoId == id) {
      _undoBar?.close();
      _undoBar = null;
    }
    final f = _rows.firstWhere((x) => x['id'] == id, orElse: () => const {});
    if (f.isEmpty) return;
    await _update(f, status: f['status'] as String?);
  }

  Future<void> _load({bool reset = false}) async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final qs = <String>[
        'limit=40',
        if (_status != null) 'status=$_status',
        if (_area != null) 'area=$_area',
        if (!reset && _rows.isNotEmpty) 'before_id=${_rows.last['id']}',
      ].join('&');
      final r = await _api.get('/admin/api/feedback?$qs');
      final got = ((r['entries'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList();
      if (!mounted) return;
      // A step still waiting to be sent stays shown as taken.
      for (final r in got) {
        if (_pending.containsKey(r['id'])) {
          r['status'] = _rows.firstWhere((x) => x['id'] == r['id'],
              orElse: () => r)['status'];
        }
      }
      setState(() {
        if (reset) _rows.clear();
        _rows.addAll(got);
        _more = got.length == 40;
        _counts = (r['counts'] as Map?)?.cast<String, dynamic>() ?? const {};
        _avg = r['average_rating'] as num?;
        _error = null;
      });
    } on AdminApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _update(Map<String, dynamic> f,
      {String? status, String? reply, bool quiet = false}) async {
    try {
      final r = await _api.post('/admin/api/feedback/${f['id']}', {
        'status': ?status,
        'reply': ?reply,
      });
      if (!mounted) return;
      setState(() {
        final i = _rows.indexWhere((x) => x['id'] == f['id']);
        if (i >= 0) _rows[i] = {..._rows[i], ...r};
      });
      widget.onChanged();
      if (!quiet) adminToast(context, 'Updated — they\'ll see it in the app');
      _load(reset: true);
    } on AdminApiException catch (e) {
      if (mounted) adminToast(context, e.message, error: true);
    }
  }

  // ── Copy for Claude ──────────────────────────────────────────────────
  // A report, or every open problem listed, as one paste-ready request for
  // the Claude conversation that maintains Aluta and the Wallet Diary:
  // what, where in the app, which app and device, the person's own words.
  // Who sent it is left out (a report is "#id").

  static bool _isFormatReport(Map<String, dynamic> f) =>
      '${f['context'] ?? ''}'.startsWith('unread format');

  static String _claudeEntry(Map<String, dynamic> f) {
    final (_, _, kind) = _kind(f['kind'] as String?);
    final where = '${f['context'] ?? ''}'.trim();
    final lines = [
      '#${f['id']} · $kind'
          '${f['area'] == null ? '' : ' · ${f['area'] == 'wallet' ? 'Wallet Diary' : f['area']}'}'
          ' · status ${f['status'] ?? 'new'}',
      if (where.isNotEmpty) 'Where: $where',
      'App: ${f['platform'] ?? '?'} · v${f['app_version'] ?? '?'} · sent ${fmtDateTime(f['created_at'] as String?)}',
      if (f['rating'] != null) 'Rating: ${f['rating']}/5',
      'What they wrote:',
      ...'${f['message'] ?? ''}'.trim().split('\n').map((l) => '  $l'),
      if ('${f['reply'] ?? ''}'.trim().isNotEmpty) 'Our reply so far: ${'${f['reply']}'.trim()}',
    ];
    return lines.join('\n');
  }

  static String _claudeText(List<Map<String, dynamic>> list) {
    final formats = list.where(_isFormatReport).length;
    return [
      list.length == 1
          ? 'Ozily — a report from a user to resolve'
          : 'Ozily — ${list.length} reports from users to resolve',
      '',
      for (final f in list) ...[_claudeEntry(f), ''],
      'Code: Aluta at D:\\new_flutter_project_fixed (Flutter app in lib/, admin in',
      'lib/admin, server in my_aluta_api); the Wallet Diary at D:\\CoinDiary',
      '(packages/pochi for its screens, packages/coin_core for reading messages,',
      'receipts and statements).',
      if (formats > 0)
        'Reports whose "Where" starts with "unread format" are formats the Wallet '
            'Diary can\'t read: their redacted shapes are under Admin → Wallet formats. '
            '"unread format · statement" is a bank statement whose rows weren\'t all read '
            '(web/statement.js and coin_core statement_items.dart read the rows).',
      'Please find the cause of each, fix it (with a test where it fits), audit,',
      'and tell me what to release and a short reply for each person (I send it when I mark it Done).',
    ].join('\n');
  }

  Future<void> _copyForClaude(List<Map<String, dynamic>> list) async {
    if (list.isEmpty) {
      adminToast(context, 'No open problems in this list', kind: AdminToastKind.info);
      return;
    }
    await Clipboard.setData(ClipboardData(text: _claudeText(list)));
    if (!mounted) return;
    // Copied for Claude = the fix has started: each person sees "Being
    // fixed" in Help & feedback (and one quiet notification).
    // A step still waiting is dropped first, so it can't land later on
    // top of "Being fixed".
    for (final f in list) {
      _cancelPending(f['id']);
    }
    String statusOf(Object? id) => '${_rows.firstWhere((x) => x['id'] == id, orElse: () => const {'status': 'new'})['status'] ?? 'new'}';
    final start = [
      for (final f in list)
        if (const {'new', 'seen', 'planned'}.contains(statusOf(f['id']))) f['id'],
    ];
    var started = 0;
    if (start.isNotEmpty) {
      try {
        final r = await _api.post('/admin/api/feedback/working', {'ids': start});
        started = (r['updated'] as num?)?.toInt() ?? 0;
      } on AdminApiException catch (_) {}
    }
    if (!mounted) return;
    adminToast(
        context,
        '${list.length == 1 ? 'Copied — paste it in the Claude conversation' : 'Copied ${list.length} reports — paste them in the Claude conversation'}'
        '${started > 0 ? ' · $started marked Being fixed' : ''}');
    if (started > 0) {
      widget.onChanged();
      _load(reset: true);
    }
  }

  /// The open problems and help requests now listed (with the filters on).
  List<Map<String, dynamic>> get _openProblems => [
        for (final f in _rows)
          if (const {'problem', 'help'}.contains(f['kind']) &&
              const {'new', 'seen', 'planned', 'working'}.contains(f['status'] ?? 'new'))
            f,
      ];

  /// Done (resolved) or Not planned: the reply and the status in one step,
  /// so the person gets one notification with the reply as its text (paste
  /// the reply Claude suggested, or keep the one offered).
  Future<void> _close(Map<String, dynamic> f, String to) async {
    final done = to == 'done';
    final what = switch (f['kind']) {
      'help' => 'Thanks for asking! ',
      'idea' => done ? 'Thanks for the idea — it\'s in the app now. ' : 'Thanks for the idea! ',
      'praise' => 'Thank you — that means a lot! ',
      _ => 'Thanks for telling us! ',
    };
    final ctl = TextEditingController(
        text: '${f['reply'] ?? ''}'.trim().isNotEmpty
            ? '${f['reply']}'.trim()
            : done
                ? (f['kind'] == 'praise'
                    ? what.trim()
                    : '${what}This is fixed — update Ozily to the latest version and it works.')
                : '${what}It isn\'t planned for now — we\'ll tell you if that changes.');
    // All selected: a reply pasted from Claude replaces the offered text
    // instead of landing after it (two replies in one).
    ctl.selection = TextSelection(baseOffset: 0, extentOffset: ctl.text.length);
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(done ? 'Mark done — resolved' : 'Mark not planned'),
        content: SizedBox(
          width: 460,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(
              controller: ctl,
              autofocus: true,
              minLines: 3,
              maxLines: 6,
              maxLength: 2000,
              decoration: const InputDecoration(
                labelText: 'What they\'ll be told',
                border: OutlineInputBorder(),
              ),
            ),
            Text(done
                    ? 'They get one notification — "✅ Fixed" with this text — and see it in Help & feedback.'
                    : 'They see this reply with "Not planned" in Help & feedback.',
                style: TextStyle(color: ctx.adm.muted, fontSize: 12)),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, ctl.text),
              icon: Icon(done ? Icons.task_alt_rounded : Icons.do_not_disturb_on_rounded, size: 18),
              label: Text(done ? 'Done — tell them' : 'Not planned — tell them')),
        ],
      ),
    );
    // Not disposed here: the dialog's field is still on screen while it
    // fades out (as in _reply, the controller is simply let go).
    if (text == null || text.trim().isEmpty) return;
    await _update(f, status: to, reply: text.trim());
  }

  Future<void> _reply(Map<String, dynamic> f) async {
    final ctl = TextEditingController(text: (f['reply'] ?? '').toString());
    ctl.selection = TextSelection(baseOffset: 0, extentOffset: ctl.text.length);
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reply to this feedback'),
        content: SizedBox(
          width: 460,
          child: TextField(
            controller: ctl,
            autofocus: true,
            minLines: 3,
            maxLines: 6,
            maxLength: 2000,
            decoration: const InputDecoration(
              hintText: 'Thanks! We\'re on it — it\'s coming in the next update.',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel')),
          FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, ctl.text),
              icon: const Icon(Icons.send_rounded, size: 18),
              label: const Text('Send reply')),
        ],
      ),
    );
    if (text == null) return;
    await _update(f,
        reply: text,
        status: f['status'] == 'new' ? 'seen' : null);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.adm;
    final newCount = (_counts['new'] as num?)?.toInt() ?? 0;
    final total =
        _counts.values.fold<int>(0, (a, v) => a + ((v as num?)?.toInt() ?? 0));
    return Column(
      children: [
        // Compact: one title row (the counts are on the filters below), then
        // the filters - opaque and clipped, so the list never shows behind.
        ClipRect(
          child: Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          decoration: BoxDecoration(
            color: p.bg,
            border: Border(bottom: BorderSide(color: p.border)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AdminPageTitle(
                dense: true,
                icon: Icons.rate_review_rounded,
                title: 'Feedback',
                subtitle: '$total received · $newCount new'
                    '${_avg == null ? '' : ' · feeling ${_faceFor(_avg!.round())} ${_avg!.toStringAsFixed(1)} / 5'}',
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  // Every open problem listed, as one request to paste into
                  // the Claude conversation (and marked Being fixed).
                  // (On a phone-width admin: the icon, named on long-press.)
                  if (MediaQuery.sizeOf(context).width >= 600)
                    FilledButton.tonalIcon(
                      onPressed: _openProblems.isEmpty ? null : () => _copyForClaude(_openProblems),
                      icon: const Icon(Icons.content_copy_rounded, size: 18),
                      label: Text('Copy open for Claude · ${_openProblems.length}'),
                    )
                  else
                    IconButton.filledTonal(
                      tooltip: 'Copy open for Claude · ${_openProblems.length}',
                      onPressed: _openProblems.isEmpty ? null : () => _copyForClaude(_openProblems),
                      icon: const Icon(Icons.content_copy_rounded),
                    ),
                  const SizedBox(width: 6),
                  IconButton.filledTonal(
                    tooltip: 'Refresh',
                    onPressed: _loading ? null : () => _load(reset: true),
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                ]),
              ),
              SizedBox(
                height: 42,
                child: EdgeScrollRow(builder: (_, edgeCtrl) => ListView(controller: edgeCtrl, 
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final s in _statuses)
                      Padding(
                        padding: const EdgeInsets.only(right: 8, bottom: 8),
                        child: _filterPill(p, s),
                      ),
                    // Wallet Diary's "Report a problem" only.
                    Padding(
                      padding: const EdgeInsets.only(right: 8, bottom: 8),
                      child: _walletPill(p),
                    ),
                  ],
                )),
              ),
            ],
          ),
        ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => _load(reset: true),
            child: ListView(
              // A phone: closer to the edges, more room for each report.
              padding: MediaQuery.sizeOf(context).width < 600
                  ? const EdgeInsets.fromLTRB(8, 10, 8, 12)
                  : const EdgeInsets.fromLTRB(16, 14, 16, 16),
              children: [
                if (_error != null) ...[
                  AdminInline(text: _error!, error: true),
                  const SizedBox(height: 12),
                ],
                if (_rows.isEmpty && !_loading)
                  Padding(
                    padding: const EdgeInsets.all(30),
                    child: Center(
                      child: Text('Nothing here yet.',
                          style: TextStyle(color: p.faint)),
                    ),
                  ),
                for (final f in _rows) ...[
                  _card(p, f),
                  const SizedBox(height: 10),
                ],
                if (_more && _rows.isNotEmpty)
                  Center(
                    child: OutlinedButton(
                      onPressed: _loading ? null : _load,
                      child: const Text('Load older'),
                    ),
                  ),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(child: CircularProgressIndicator()),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  static String _faceFor(int r) =>
      const ['😞', '😕', '😐', '🙂', '😍'][(r.clamp(1, 5)) - 1];

  /// The raised surface used across this page (soft highlight + grounded
  /// shadow; a gradient + glow when [on]).
  static BoxDecoration _raised(AdminPalette p,
      {bool on = false, Color c = kAdminRed, double r = 16}) {
    return BoxDecoration(
      borderRadius: BorderRadius.circular(r),
      gradient: on
          ? LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color.lerp(c, Colors.white, 0.16)!,
                Color.lerp(c, Colors.black, 0.16)!,
              ])
          : LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: p.dark
                  ? [p.card2, p.card]
                  : [Colors.white, Color.alphaBlend(c.withValues(alpha: 0.04), p.card)],
            ),
      border: Border.all(
          color: on ? Color.lerp(c, Colors.white, 0.25)! : p.border),
      boxShadow: [
        BoxShadow(
          color: on
              ? c.withValues(alpha: 0.35)
              : Colors.black.withValues(alpha: p.dark ? 0.4 : 0.07),
          blurRadius: on ? 14 : 10,
          offset: Offset(0, on ? 5 : 4),
        ),
      ],
    );
  }

  Widget _walletPill(AdminPalette p) {
    final on = _area == 'wallet';
    const c = Color(0xFF7C4DFF);
    return InkWell(
      borderRadius: BorderRadius.circular(Radii.xl),
      onTap: () {
        setState(() => _area = on ? null : 'wallet');
        widget.onArea?.call(_area);
        _load(reset: true);
      },
      child: AnimatedContainer(
        duration: Motion.quick,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: _raised(p, on: on, c: c, r: 20),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.account_balance_wallet_rounded,
              size: 15, color: on ? Colors.white : c),
          const SizedBox(width: 6),
          Text('Wallet Diary only',
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: on ? Colors.white : p.text)),
        ]),
      ),
    );
  }

  Widget _filterPill(AdminPalette p, (String?, String, IconData) s) {
    final on = _status == s.$1;
    final c = s.$1 == null ? kAdminRed : _statusColor(s.$1!);
    return InkWell(
      borderRadius: BorderRadius.circular(Radii.xl),
      onTap: () {
        setState(() => _status = s.$1);
        _load(reset: true);
      },
      child: AnimatedContainer(
        duration: Motion.quick,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: _raised(p, on: on, c: c, r: 20),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(s.$3, size: 15, color: on ? Colors.white : c),
          const SizedBox(width: 6),
          Text(s.$1 == null ? s.$2 : '${s.$2} · ${_counts[s.$1] ?? 0}',
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: on ? Colors.white : p.text)),
        ]),
      ),
    );
  }

  Widget _card(AdminPalette p, Map<String, dynamic> f) {
    final (kc, ki, kl) = _kind(f['kind'] as String?);
    final status = (f['status'] ?? 'new').toString();
    final sc = _statusColor(status);
    final rating = (f['rating'] as num?)?.toInt();
    final reply = (f['reply'] ?? '').toString().trim();
    final who = '${f['username'] ?? f['user_id']}';
    final meta = [
      if (f['area'] != null)
        f['area'] == 'wallet' ? 'Wallet Diary' : '${f['area']}',
      if (f['platform'] != null) '${f['platform']}',
      if (f['app_version'] != null) 'v${f['app_version']}',
      fmtDateTime(f['created_at'] as String?),
    ].join(' · ');
    return Container(
      decoration: _raised(p, r: 20).copyWith(
        border: Border.all(
            color: status == 'new' ? kAdminRed : p.border,
            width: status == 'new' ? 1.3 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      // The kind-coloured edge laid over the left side (a Stack, not an
      // IntrinsicHeight row: the content measures itself with LayoutBuilder,
      // which can't report an intrinsic height).
      child: Stack(
          children: [
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 5,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [kc, Color.lerp(kc, Colors.black, 0.3)!],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 5),
              child: Padding(
                padding: MediaQuery.sizeOf(context).width < 600
                    ? const EdgeInsets.fromLTRB(11, 11, 11, 8)
                    : const EdgeInsets.fromLTRB(14, 14, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Wide: the card's buttons sit top right, by the status.
                    LayoutBuilder(builder: (context, cons) => Row(
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: _raised(p, on: true, c: kc, r: 12),
                          child: Icon(ki, size: 19, color: Colors.white),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(children: [
                                Text(kl,
                                    style: TextStyle(
                                        color: p.text,
                                        fontWeight: FontWeight.w800,
                                        fontSize: 14)),
                                if (rating != null) ...[
                                  const SizedBox(width: 8),
                                  Text(_faceFor(rating),
                                      style: const TextStyle(fontSize: 15)),
                                  const SizedBox(width: 3),
                                  Text('$rating/5',
                                      style: TextStyle(
                                          color: p.muted,
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700)),
                                ],
                              ]),
                              Text('@$who',
                                  style: TextStyle(
                                      color: p.muted, fontSize: 12)),
                            ],
                          ),
                        ),
                        if (cons.maxWidth >= _actionsTopAt) ...[
                          _cardActions(p, f, reply),
                          const SizedBox(width: 12),
                        ],
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          decoration: _raised(p, on: true, c: sc, r: 20),
                          child: Text(
                              _pending.containsKey(f['id'])
                                  ? '${_label(status)} · not sent yet'
                                  : _label(status),
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w800)),
                        ),
                      ],
                    )),
                    const SizedBox(height: 12),
                    // The message in a quiet inset well.
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: p.dark
                            ? Colors.black.withValues(alpha: 0.25)
                            : p.card2,
                        borderRadius: BorderRadius.circular(Radii.md),
                        border: Border.all(color: p.border),
                      ),
                      child: Builder(builder: (context) {
                        // Long (a format's shape): 6 lines, then Show all.
                        final msg = (f['message'] ?? '').toString();
                        final lines = '\n'.allMatches(msg).length + 1;
                        final open = _open.contains(f['id']) || lines <= 7;
                        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          SelectableText(msg,
                              maxLines: open ? null : 6,
                              style: TextStyle(color: p.text, fontSize: 14, height: 1.45)),
                          if (lines > 7)
                            TextButton(
                              style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact, padding: EdgeInsets.zero),
                              onPressed: () => setState(() =>
                                  _open.contains(f['id']) ? _open.remove(f['id']) : _open.add(f['id'])),
                              child: Text(open ? 'Show less' : 'Show all · $lines lines'),
                            ),
                        ]);
                      }),
                    ),
                    if ((f['context'] ?? '').toString().isNotEmpty) ...[
                      const SizedBox(height: 8),
                      // Where in the app it was sent from (wallet / entry ids).
                      Row(children: [
                        Icon(Icons.place_rounded, size: 14, color: p.muted),
                        const SizedBox(width: 5),
                        Expanded(
                          child: SelectableText('${f['context']}',
                              style: TextStyle(
                                  color: p.muted,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600)),
                        ),
                      ]),
                    ],
                    const SizedBox(height: 8),
                    Text(meta,
                        style: TextStyle(color: p.faint, fontSize: 11.5)),
                    if (reply.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: kAdminRed.withValues(
                              alpha: p.dark ? 0.12 : 0.06),
                          borderRadius: BorderRadius.circular(Radii.md),
                          border: const Border(
                              left: BorderSide(color: kAdminRed, width: 3)),
                        ),
                        child: Text('Your reply: $reply',
                            style: TextStyle(color: p.text, fontSize: 13)),
                      ),
                    ],
                    const SizedBox(height: 12),
                    // Narrow: the buttons above the status line (wide: top right).
                    LayoutBuilder(builder: (context, cons) => cons.maxWidth >= _actionsTopAt
                        ? _statusTrack(p, f, status)
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Align(alignment: Alignment.centerLeft, child: _cardActions(p, f, reply)),
                              const SizedBox(height: 8),
                              _statusTrack(p, f, status),
                            ],
                          )),
                  ],
                ),
              ),
            ),
          ],
      ),
    );
  }

  /// From this card width the buttons sit top right, on the title row.
  static const double _actionsTopAt = 640;

  /// Copy for Claude (first, on a problem) and Reply / Edit reply.
  Widget _cardActions(AdminPalette p, Map<String, dynamic> f, String reply) => Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          // A problem: copy it for Claude first (pasted into the
          // conversation, it's fixed there).
          if (f['kind'] == 'problem')
            _action(p, 'Copy for Claude', Icons.content_copy_rounded, const Color(0xFF7C4DFF),
                primary: true, onTap: () => _copyForClaude([f])),
          _action(p, reply.isEmpty ? 'Reply' : 'Edit reply', Icons.reply_rounded, kAdminRed,
              primary: f['kind'] != 'problem', onTap: () => _reply(f)),
          if (f['kind'] != 'problem')
            _action(p, 'Copy for Claude', Icons.content_copy_rounded, const Color(0xFF7C4DFF),
                onTap: () => _copyForClaude([f])),
        ],
      );

  Widget _action(AdminPalette p, String label, IconData icon, Color c,
      {bool primary = false, required VoidCallback onTap}) {
    // Its own (clear) Material: an Ink paints on the nearest Material, which
    // was under the card — a filled button came out white on white.
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: _raised(p, on: primary, c: c, r: 14),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 16, color: primary ? Colors.white : c),
            const SizedBox(width: 6),
            Text(label,
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: primary ? Colors.white : p.text)),
          ]),
        ),
      ),
    );
  }

  /// Where the report stands, drawn like the person sees it in Help &
  /// feedback: dots joined by lines, Sent → Seen → Planned → Being fixed →
  /// Done, the reached ones lit in the status colour and the current one
  /// glowing. Tap a dot to move there; Not planned stands apart.
  Widget _statusTrack(AdminPalette p, Map<String, dynamic> f, String status) {
    final steps = [('new', 'Sent'), for (final s in _track) (s.$1, s.$2)];
    final at = status == 'wontfix' ? -1 : steps.indexWhere((s) => s.$1 == status);
    final c = _statusColor(status);
    final off = p.dark ? Colors.white.withValues(alpha: 0.18) : const Color(0xFFD9CDD0);

    // touch: a phone — a bigger tap area around each dot.
    Widget dot(int i, {required bool labelled, bool touch = false}) {
      final (id, name) = steps[i];
      final reached = i <= at;
      final now = i == at;
      final last = id == 'done';
      final label = Text(name,
          maxLines: 1,
          overflow: TextOverflow.fade,
          softWrap: false,
          style: TextStyle(
              fontSize: 11.5,
              fontWeight: now ? FontWeight.w800 : FontWeight.w600,
              color: reached ? c : p.muted));
      final body = Padding(
        padding: touch
            ? const EdgeInsets.symmetric(horizontal: 7, vertical: 11)
            : const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            width: now ? 12 : 10,
            height: now ? 12 : 10,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: reached ? c : Colors.transparent,
              border: Border.all(color: reached ? c : off, width: 2),
              boxShadow: now ? [BoxShadow(color: c.withValues(alpha: 0.55), blurRadius: 8)] : null,
            ),
          ),
          if (labelled || now) ...[const SizedBox(width: 6), label],
        ]),
      );
      if (id == 'new') return Tooltip(message: 'Sent by them', child: body);
      return Tooltip(
        message: now
            ? 'Now: $name'
            : last
                ? 'Done — with a reply, one notification'
                : 'Move to $name (${_undoFor.inSeconds} s to undo)',
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: now ? null : () => _step(f, id),
            child: body,
          ),
        ),
      );
    }

    Widget line(int i) => Expanded(
          child: Container(
            height: 2,
            constraints: const BoxConstraints(minWidth: 8),
            margin: const EdgeInsets.symmetric(horizontal: 2),
            decoration: BoxDecoration(
              color: i <= at ? c : off,
              borderRadius: BorderRadius.circular(1),
            ),
          ),
        );

    final wontfix = status == 'wontfix';
    final nc = _statusColor('wontfix');
    // iconOnly: a small phone — the chip is just its icon (named on long press).
    Widget notPlanned({bool iconOnly = false}) => Tooltip(
      message: wontfix ? 'Now: Not planned' : 'Not planned — with a reply',
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: wontfix ? null : () => _step(f, 'wontfix'),
          child: Container(
            padding: iconOnly
                ? const EdgeInsets.all(8)
                : const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              color: wontfix ? nc : Colors.transparent,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: wontfix ? nc : off),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.do_not_disturb_on_rounded,
                  size: iconOnly ? 16 : 13, color: wontfix ? Colors.white : p.muted),
              if (!iconOnly) ...[
                const SizedBox(width: 4),
                Text(wontfix ? 'Not planned' : 'Not planned…',
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: wontfix ? Colors.white : p.muted)),
              ],
            ]),
          ),
        ),
      ),
    );

    return LayoutBuilder(builder: (context, cons) {
      // Narrow (a phone): names only on the current step; the rest are
      // dots with their name on hover / long press.
      final labelled = cons.maxWidth >= 560;
      final touch = !labelled;
      final tiny = cons.maxWidth < 420;
      return Row(children: [
        Expanded(
          child: Opacity(
            opacity: wontfix ? 0.6 : 1,
            child: Row(children: [
              for (var i = 0; i < steps.length; i++) ...[
                if (i > 0) line(i),
                dot(i, labelled: labelled, touch: touch),
              ],
            ]),
          ),
        ),
        SizedBox(width: tiny ? 6 : 12),
        notPlanned(iconOnly: tiny),
      ]);
    });
  }
}
