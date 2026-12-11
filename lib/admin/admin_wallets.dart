import 'package:flutter/material.dart';

import 'admin_api.dart';
import 'admin_widgets.dart';

/// Wallet Diary in numbers (server admin_panel /metrics/wallets). Counts
/// only: amounts and notes are locked on people's phones, and My Wallet
/// Diary itself stays on each device — so this shows how much it's used,
/// never what's in it.
class AdminWalletsPage extends StatefulWidget {
  const AdminWalletsPage(
      {super.key, this.onOpenNames, this.onOpenCategories, this.onOpenReports});
  final VoidCallback? onOpenNames;
  final VoidCallback? onOpenCategories;
  /// Feedback, filtered to Wallet Diary's "Report a problem".
  final VoidCallback? onOpenReports;

  @override
  State<AdminWalletsPage> createState() => _AdminWalletsPageState();
}

class _AdminWalletsPageState extends State<AdminWalletsPage> {
  final _api = AdminApi.instance;
  Map<String, dynamic>? _m;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final r = await _api.get('/admin/api/metrics/wallets');
      if (mounted) {
        setState(() {
          _m = r;
          _error = null;
        });
      }
    } on AdminApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _n(Map? m, String k) => '${(m?[k] as num?)?.toInt() ?? 0}';

  @override
  Widget build(BuildContext context) {
    final p = context.adm;
    final m = _m;
    final shared = (m?['shared'] as Map?) ?? const {};
    final entries = (m?['entries'] as Map?) ?? const {};
    final ticks = (entries['ticks'] as Map?) ?? const {};
    final req = (m?['requests_30d'] as Map?) ?? const {};
    final names = (m?['names'] as Map?) ?? const {};
    final cats = (m?['categories'] as Map?) ?? const {};
    final reports = (m?['reports'] as Map?) ?? const {};
    final days = ((entries['days'] as List?) ?? const [])
        .whereType<Map>()
        .map((d) => d.cast<String, dynamic>())
        .toList();
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        AdminPageTitle(
          icon: Icons.account_balance_wallet_rounded,
          title: 'Wallet Diary',
          subtitle: 'How much it’s used — never what’s in it (amounts and notes '
              'are locked on people’s phones)',
          trailing: IconButton.filledTonal(
            tooltip: 'Refresh',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ),
        if (_error != null)
          Text(_error!, style: const TextStyle(color: kAdminRed))
        else if (m == null)
          const Padding(
            padding: EdgeInsets.all(40),
            child: Center(child: CircularProgressIndicator()),
          )
        else ...[
          AdminSection(
            title: 'Problems reported',
            subtitle: 'From “Report a problem” inside the wallets — reply in '
                'Feedback and they see it in the app',
            icon: Icons.bug_report_rounded,
            child: AdminStatGrid(children: [
              AdminStat(
                  label: 'New',
                  value: _n(reports, 'new'),
                  icon: Icons.fiber_new_rounded,
                  accent: kAdminRed,
                  hint: 'Tap to read and reply',
                  onTap: widget.onOpenReports),
              AdminStat(
                  label: 'Still open',
                  value: _n(reports, 'open'),
                  icon: Icons.construction_rounded,
                  accent: const Color(0xFF2979FF),
                  hint: 'New, seen or planned',
                  onTap: widget.onOpenReports),
              AdminStat(
                  label: 'Sorted',
                  value: _n(reports, 'done'),
                  icon: Icons.check_circle_rounded,
                  accent: const Color(0xFF00C853),
                  hint: '${_n(reports, 'd30')} reported in 30 d · '
                      '${_n(reports, 'total')} in all',
                  onTap: widget.onOpenReports),
            ]),
          ),
          const SizedBox(height: 12),
          AdminSection(
            title: 'Our Wallet Diary',
            subtitle: 'Shared wallets in groups, Our Space and chats',
            icon: Icons.groups_rounded,
            child: AdminStatGrid(children: [
              AdminStat(
                  label: 'Group wallets on',
                  value: _n(shared, 'groups_on'),
                  icon: Icons.groups_rounded,
                  accent: const Color(0xFF7C4DFF),
                  hint: '${_n(shared, 'groups_off')} turned off again'),
              AdminStat(
                  label: 'Two-person wallets on',
                  value: _n(shared, 'pairs_on'),
                  icon: Icons.favorite_rounded,
                  accent: const Color(0xFFE91E63),
                  hint: 'Our Space couples + friends in chat · '
                      '${_n(shared, 'pairs_waiting')} waiting to be agreed'),
              AdminStat(
                  label: 'People in a wallet',
                  value: _n(shared, 'people_in'),
                  icon: Icons.person_rounded,
                  accent: const Color(0xFF2979FF),
                  hint: '${_n(shared, 'people_on_old_app')} still on an older '
                      'Ozily that can’t show it'),
              AdminStat(
                  label: 'Active wallets (7 d)',
                  value: _n(entries, 'active_wallets_7d'),
                  icon: Icons.bolt_rounded,
                  accent: const Color(0xFFFF9100),
                  hint: '${_n(entries, 'posters_30d')} people added entries in 30 d'),
            ]),
          ),
          const SizedBox(height: 12),
          AdminSection(
            title: 'Entries',
            subtitle: '${_n(entries, 'total')} in all · '
                '${_n(entries, 'd1')} today · ${_n(entries, 'd7')} this week · '
                '${_n(entries, 'd30')} in 30 days',
            icon: Icons.receipt_long_rounded,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (days.isNotEmpty) AdminDailyBars(days: days),
              const SizedBox(height: 12),
              AdminStatGrid(children: [
                AdminStat(
                    label: 'Waiting for a ✓',
                    value: _n(ticks, 'waiting'),
                    icon: Icons.hourglass_top_rounded,
                    accent: const Color(0xFFFFB300)),
                AdminStat(
                    label: 'Confirmed ✓',
                    value: _n(ticks, 'ok'),
                    icon: Icons.verified_rounded,
                    accent: const Color(0xFF00C853)),
                AdminStat(
                    label: 'Not agreed',
                    value: _n(ticks, 'no'),
                    icon: Icons.do_not_disturb_on_rounded,
                    accent: kAdminRed),
                AdminStat(
                    label: 'Corrections',
                    value: _n(entries, 'corrections'),
                    icon: Icons.edit_rounded,
                    accent: const Color(0xFF00ACC1)),
              ]),
            ]),
          ),
          const SizedBox(height: 12),
          AdminSection(
            title: 'Join requests (30 days)',
            subtitle: 'Asking to (re)join a group’s wallet — all members must say yes',
            icon: Icons.how_to_vote_rounded,
            child: AdminStatGrid(children: [
              AdminStat(
                  label: 'Waiting',
                  value: _n(req, 'open'),
                  icon: Icons.hourglass_top_rounded,
                  accent: const Color(0xFFFFB300)),
              AdminStat(
                  label: 'Accepted',
                  value: _n(req, 'accepted'),
                  icon: Icons.check_circle_rounded,
                  accent: const Color(0xFF00C853)),
              AdminStat(
                  label: 'Declined',
                  value: _n(req, 'declined'),
                  icon: Icons.cancel_rounded,
                  accent: kAdminRed),
              AdminStat(
                  label: 'Ran out of time',
                  value: _n(req, 'expired'),
                  icon: Icons.timer_off_rounded,
                  accent: const Color(0xFF9E9E9E),
                  hint: '${_n(req, 'withdrawn')} withdrawn'),
            ]),
          ),
          const SizedBox(height: 12),
          AdminSection(
            title: 'My Wallet Diary',
            subtitle: 'Kept on each person’s device — the server sees only the '
                'wallet and category names people offer for others to pick, '
                'and sealed sync changes it can’t open',
            icon: Icons.account_balance_wallet_outlined,
            child: AdminStatGrid(children: [
              AdminStat(
                  label: 'Wallet names added',
                  value: _n(names, 'total'),
                  icon: Icons.label_rounded,
                  accent: const Color(0xFF7C4DFF),
                  hint: '${_n(names, 'hidden')} hidden · tap to manage',
                  onTap: widget.onOpenNames),
              AdminStat(
                  label: 'People adding names',
                  value: _n(names, 'people_adding'),
                  icon: Icons.person_add_rounded,
                  accent: const Color(0xFF2979FF),
                  hint: 'Counted, never named'),
              AdminStat(
                  label: 'Category names shared',
                  value: _n(cats, 'live'),
                  icon: Icons.category_rounded,
                  accent: const Color(0xFF00897B),
                  hint: '${_n(cats, 'held')} held for you · '
                      '${_n(cats, 'pending')} waiting for 5 · '
                      '${_n(cats, 'hidden')} hidden · tap to manage',
                  onTap: widget.onOpenCategories),
            ]),
          ),
          const SizedBox(height: 10),
          Text('${m['note'] ?? ''}',
              style: TextStyle(color: p.muted, fontSize: 12)),
        ],
      ],
    );
  }
}
