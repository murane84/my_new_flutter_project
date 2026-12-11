import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/contact_names.dart';
import '../utils/adaptive_sheet.dart';
import 'relationship_space_page.dart' show deriveSpaceName;
import '../utils/search_match.dart';

/// Where a file shared into Aluta (a bank / mobile-money receipt, a photo,
/// a PDF) should go — several places at once, or just one:
///  • Wallet Diary: recorded in my own Wallet Diary (one switch)
///  • Harmony: any Our Space (ticked), pinned as a moment
///  • Circle: any chats and groups (ticked)
/// plus one optional message that goes with it to the chats and moments.
class ShareTargets {
  final List<Map<String, dynamic>> friends;
  final List<Map<String, dynamic>> groups;
  final List<Map<String, dynamic>> spaces;
  final bool wallet;
  final String caption;
  const ShareTargets({
    this.friends = const [],
    this.groups = const [],
    this.spaces = const [],
    this.wallet = false,
    this.caption = '',
  });

  int get count => friends.length + groups.length + spaces.length + (wallet ? 1 : 0);
}

Future<ShareTargets?> showShareDestinations(
  BuildContext context, {
  required int fileCount,
  required List<Map<String, dynamic>> friends,
  required List<Map<String, dynamic>> groups,
  required List<Map<String, dynamic>> spaces,
  required int? myUserId,
  required String? harmonyBlocked, // why Harmony can't take these, or null
  required String? walletBlocked, // why the Wallet Diary can't, or null
  List<String> fileNames = const [], // what was shared (names only)
}) =>
    showAdaptiveSheet<ShareTargets>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ShareDestinations(
        fileCount: fileCount,
        friends: friends,
        groups: groups,
        spaces: spaces,
        myUserId: myUserId,
        harmonyBlocked: harmonyBlocked,
        walletBlocked: walletBlocked,
        fileNames: fileNames,
      ),
    );

/// The places last shared to ('f:12', 'g:4', 's:9'), newest first.
const _recentKey = 'share_recent_targets';

class _ShareDestinations extends StatefulWidget {
  final int fileCount;
  final List<Map<String, dynamic>> friends, groups, spaces;
  final int? myUserId;
  final String? harmonyBlocked, walletBlocked;
  final List<String> fileNames;
  const _ShareDestinations({
    required this.fileCount,
    required this.friends,
    required this.groups,
    required this.spaces,
    required this.myUserId,
    required this.harmonyBlocked,
    required this.walletBlocked,
    required this.fileNames,
  });

  @override
  State<_ShareDestinations> createState() => _ShareDestinationsState();
}

class _ShareDestinationsState extends State<_ShareDestinations> {
  final _friends = <String>{};
  final _groups = <String>{};
  final _spaces = <String>{};
  bool _wallet = false;
  // Harmony and Circle stay folded until their header is tapped.
  bool _openHarmony = false;
  bool _openCircle = false;
  List<String> _recent = const [];
  final _q = TextEditingController();
  final _caption = TextEditingController();

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      if (!mounted) return;
      setState(() => _recent = p.getStringList(_recentKey) ?? const []);
    });
  }

  @override
  void dispose() {
    _q.dispose();
    _caption.dispose();
    super.dispose();
  }

  /// A receipt, statement or money screenshot, by its file name.
  bool get _looksLikeMoney => widget.fileNames.any((n) => RegExp(
          r'receipt|risiti|statement|taarifa|efd|invoice|ankara|\btra\b|m-?pesa|halo|mixx|tigo|airtel|crdb|nmb|bank|payment|malipo|screenshot',
          caseSensitive: false)
      .hasMatch(n.split(RegExp(r'[\\/]')).last));

  String _friendName(Map<String, dynamic> f) => ContactNames.instance
      .displayName(of: f, registered: (f['username'] ?? 'Friend').toString());

  String _groupName(Map<String, dynamic> g) => (g['title'] ?? 'Group').toString();

  int get _count =>
      _friends.length + _groups.length + _spaces.length + (_wallet ? 1 : 0);

  bool get _anyChat => _friends.isNotEmpty || _groups.isNotEmpty || _spaces.isNotEmpty;

  Set<String> _setFor(String kind) => switch (kind) {
        'f' => _friends,
        'g' => _groups,
        _ => _spaces,
      };

  void _toggle(String kind, String id) => setState(() {
        final s = _setFor(kind);
        if (!s.remove(id)) s.add(id);
      });

  /// A recent place ('f:12') as its name and icon, if it still exists.
  ({String label, IconData icon})? _describe(String key) {
    final i = key.indexOf(':');
    if (i < 0) return null;
    final kind = key.substring(0, i), id = key.substring(i + 1);
    switch (kind) {
      case 'f':
        for (final f in widget.friends) {
          if ('${f['id']}' == id) return (label: _friendName(f), icon: Icons.person_rounded);
        }
      case 'g':
        for (final g in widget.groups) {
          if ('${g['id']}' == id) return (label: _groupName(g), icon: Icons.groups_rounded);
        }
      case 's':
        if (widget.harmonyBlocked != null) return null;
        for (final s in widget.spaces) {
          if ('${s['id']}' == id) {
            return (label: deriveSpaceName(s, widget.myUserId), icon: Icons.favorite_rounded);
          }
        }
    }
    return null;
  }

  void _done() {
    final picked = [
      for (final id in _spaces) 's:$id',
      for (final id in _groups) 'g:$id',
      for (final id in _friends) 'f:$id',
    ];
    // Remember where things went, for one tap next time.
    if (picked.isNotEmpty) {
      final next = [...picked, ..._recent.where((k) => !picked.contains(k))].take(8).toList();
      SharedPreferences.getInstance().then((p) => p.setStringList(_recentKey, next));
    }
    Navigator.pop(
      context,
      ShareTargets(
        friends: [for (final f in widget.friends) if (_friends.contains('${f['id']}')) f],
        groups: [for (final g in widget.groups) if (_groups.contains('${g['id']}')) g],
        spaces: [for (final s in widget.spaces) if (_spaces.contains('${s['id']}')) s],
        wallet: _wallet,
        caption: _anyChat ? _caption.text.trim() : '',
      ),
    );
  }

  /// A section card: its header opens and folds the list (▾) and, while
  /// folded, says how many are ticked and which.
  Widget _section(
    ColorScheme scheme, {
    required IconData icon,
    required String title,
    required String sub,
    required int chosen,
    required bool open,
    required VoidCallback onToggle,
    required List<Widget> children,
    bool enabled = true,
  }) =>
      Container(
        margin: const EdgeInsets.fromLTRB(16, 6, 16, 6),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
              color: chosen > 0
                  ? scheme.primary.withValues(alpha: 0.5)
                  : scheme.outlineVariant.withValues(alpha: 0.6)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          InkWell(
            onTap: enabled ? onToggle : null,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
              child: Row(children: [
                CircleAvatar(
                  radius: 18,
                  backgroundColor: scheme.primary.withValues(alpha: 0.12),
                  child: Icon(icon, size: 19, color: scheme.primary),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                    Text(sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 12,
                            color: chosen > 0 ? scheme.primary : scheme.onSurfaceVariant)),
                  ]),
                ),
                if (chosen > 0)
                  Container(
                    margin: const EdgeInsets.only(right: 4),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: scheme.primary,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text('$chosen',
                        style: TextStyle(
                            color: scheme.onPrimary, fontWeight: FontWeight.w800, fontSize: 12)),
                  ),
                if (enabled)
                  AnimatedRotation(
                    turns: open ? 0.5 : 0,
                    duration: const Duration(milliseconds: 200),
                    child: Icon(Icons.expand_more_rounded, color: scheme.onSurfaceVariant),
                  ),
              ]),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: open && enabled
                ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.5)),
                    ...children,
                    const SizedBox(height: 6),
                  ])
                : const SizedBox(width: double.infinity),
          ),
        ]),
      );

  Widget _tick(ColorScheme scheme, String label, bool on, VoidCallback tap,
          {IconData icon = Icons.person_rounded}) =>
      ListTile(
        dense: true,
        leading: CircleAvatar(
          radius: 16,
          backgroundColor: scheme.primaryContainer,
          child: Icon(icon, size: 17, color: scheme.onPrimaryContainer),
        ),
        title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: Icon(
          on ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
          color: on ? scheme.primary : scheme.outline,
        ),
        onTap: tap,
      );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final q = _q.text.trim().toLowerCase();
    final friends = [
      for (final f in widget.friends)
        if (q.isEmpty || looseMatch(_friendName(f), q)) f,
    ];
    final groups = [
      for (final g in widget.groups)
        if (q.isEmpty || looseMatch(_groupName(g), q)) g,
    ];
    final recent = [
      for (final k in _recent)
        if (_describe(k) case final d?) (key: k, label: d.label, icon: d.icon),
    ].take(6).toList();
    final n = widget.fileCount;
    final circleChosen = _friends.length + _groups.length;
    final money = _looksLikeMoney && widget.walletBlocked == null;

    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.86,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 2),
              child: Text(
                n == 1 ? 'Where should this go?' : 'Where should these $n files go?',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Text('Tick one place or several — it goes to all of them at once.',
                  style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 8),
                children: [
                  // ── Recent: where things went last time, one tap ──
                  if (recent.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 6),
                      child: Text('RECENT',
                          style: TextStyle(
                              fontSize: 11.5,
                              letterSpacing: 1,
                              fontWeight: FontWeight.w800,
                              color: scheme.primary)),
                    ),
                    SizedBox(
                      height: 40,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        children: [
                          for (final r in recent)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: FilterChip(
                                avatar: Icon(r.icon, size: 16),
                                label: ConstrainedBox(
                                  constraints: const BoxConstraints(maxWidth: 160),
                                  child: Text(r.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                                ),
                                selected: _setFor(r.key.substring(0, 1)).contains(r.key.substring(2)),
                                showCheckmark: false,
                                shape: const StadiumBorder(),
                                onSelected: (_) => _toggle(r.key.substring(0, 1), r.key.substring(2)),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                  // ── Wallet Diary: my own record (one switch) ──
                  Container(
                    margin: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                          color: _wallet
                              ? scheme.primary.withValues(alpha: 0.5)
                              : scheme.outlineVariant.withValues(alpha: 0.6)),
                    ),
                    child: SwitchListTile(
                      value: _wallet && widget.walletBlocked == null,
                      onChanged: widget.walletBlocked != null
                          ? null
                          : (v) => setState(() => _wallet = v),
                      secondary: CircleAvatar(
                        radius: 18,
                        backgroundColor: scheme.primary.withValues(alpha: 0.12),
                        child: Icon(Icons.account_balance_wallet_rounded, size: 19, color: scheme.primary),
                      ),
                      title: Row(children: [
                        const Flexible(
                          child: Text('Wallet Diary',
                              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                        ),
                        // Its file name says receipt / statement / money app.
                        if (money && !_wallet) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                            decoration: BoxDecoration(
                              color: scheme.tertiaryContainer,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text('Looks like a receipt',
                                style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    color: scheme.onTertiaryContainer)),
                          ),
                        ],
                      ]),
                      subtitle: Text(
                          widget.walletBlocked ??
                              'Record it — read as receipts or a statement, you check each one',
                          style: const TextStyle(fontSize: 12)),
                    ),
                  ),
                  // ── Harmony: Our Space (folded) ──
                  _section(
                    scheme,
                    icon: Icons.favorite_rounded,
                    title: 'Harmony',
                    sub: widget.harmonyBlocked ??
                        (_spaces.isEmpty
                            ? 'Pin to Our Space as a moment · ${widget.spaces.length}'
                            : [
                                for (final s in widget.spaces)
                                  if (_spaces.contains('${s['id']}')) deriveSpaceName(s, widget.myUserId)
                              ].join(', ')),
                    chosen: _spaces.length,
                    open: _openHarmony,
                    enabled: widget.harmonyBlocked == null && widget.spaces.isNotEmpty,
                    onToggle: () => setState(() => _openHarmony = !_openHarmony),
                    children: [
                      for (final s in widget.spaces)
                        _tick(scheme, deriveSpaceName(s, widget.myUserId), _spaces.contains('${s['id']}'),
                            () => _toggle('s', '${s['id']}'),
                            icon: Icons.favorite_rounded),
                    ],
                  ),
                  // ── Circle: chats and groups (folded; search inside) ──
                  _section(
                    scheme,
                    icon: Icons.forum_rounded,
                    title: 'Circle',
                    sub: circleChosen == 0
                        ? 'Chats and groups · ${widget.friends.length + widget.groups.length}'
                        : [
                            for (final f in widget.friends)
                              if (_friends.contains('${f['id']}')) _friendName(f),
                            for (final g in widget.groups)
                              if (_groups.contains('${g['id']}')) _groupName(g),
                          ].join(', '),
                    chosen: circleChosen,
                    open: _openCircle,
                    onToggle: () => setState(() => _openCircle = !_openCircle),
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                        child: TextField(
                          controller: _q,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            isDense: true,
                            prefixIcon: const Icon(Icons.search_rounded),
                            hintText: 'Search chats and groups',
                            border: const OutlineInputBorder(),
                            suffixIcon: q.isEmpty
                                ? null
                                : IconButton(
                                    icon: const Icon(Icons.close_rounded),
                                    onPressed: () => setState(_q.clear),
                                  ),
                          ),
                        ),
                      ),
                      for (final f in friends)
                        _tick(scheme, _friendName(f), _friends.contains('${f['id']}'),
                            () => _toggle('f', '${f['id']}')),
                      for (final g in groups)
                        _tick(scheme, _groupName(g), _groups.contains('${g['id']}'),
                            () => _toggle('g', '${g['id']}'),
                            icon: Icons.groups_rounded),
                      if (friends.isEmpty && groups.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(20),
                          child: Text(q.isEmpty ? 'No chats yet' : 'No chat matches',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: scheme.onSurfaceVariant)),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            // The message only matters for chats and moments.
            AnimatedSize(
              duration: const Duration(milliseconds: 200),
              alignment: Alignment.bottomCenter,
              child: !_anyChat
                  ? const SizedBox(width: double.infinity)
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
                      child: TextField(
                        controller: _caption,
                        minLines: 1,
                        maxLines: 3,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: const InputDecoration(
                          isDense: true,
                          hintText: 'Add a message (optional)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                child: Row(children: [
                  if (_count > 0) ...[
                    TextButton(
                      onPressed: () => setState(() {
                        _friends.clear();
                        _groups.clear();
                        _spaces.clear();
                        _wallet = false;
                      }),
                      child: const Text('Clear'),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _count == 0 ? null : _done,
                      icon: Icon(_count == 1 && _wallet ? Icons.check_rounded : Icons.send_rounded),
                      label: Text(_count == 0
                          ? 'Choose where it goes'
                          : _count == 1
                              ? (_wallet ? 'Record' : 'Send')
                              : 'Send to $_count places'),
                    ),
                  ),
                ]),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
