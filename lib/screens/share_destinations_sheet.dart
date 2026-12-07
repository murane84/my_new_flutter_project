import 'package:flutter/material.dart';

import '../services/contact_names.dart';
import '../utils/adaptive_sheet.dart';
import 'relationship_space_page.dart' show deriveSpaceName;

/// Where a file shared into Aluta (a bank / mobile-money receipt, a photo,
/// a PDF) should go — several places at once, or just one:
///  • Circle: any chats and groups (ticked)
///  • Harmony: any Our Space (ticked), pinned as a moment
///  • Wallet Diary: recorded in my own Wallet Diary (one switch)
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
      ),
    );

class _ShareDestinations extends StatefulWidget {
  final int fileCount;
  final List<Map<String, dynamic>> friends, groups, spaces;
  final int? myUserId;
  final String? harmonyBlocked, walletBlocked;
  const _ShareDestinations({
    required this.fileCount,
    required this.friends,
    required this.groups,
    required this.spaces,
    required this.myUserId,
    required this.harmonyBlocked,
    required this.walletBlocked,
  });

  @override
  State<_ShareDestinations> createState() => _ShareDestinationsState();
}

class _ShareDestinationsState extends State<_ShareDestinations> {
  final _friends = <String>{};
  final _groups = <String>{};
  final _spaces = <String>{};
  bool _wallet = false;
  final _q = TextEditingController();
  final _caption = TextEditingController();

  @override
  void dispose() {
    _q.dispose();
    _caption.dispose();
    super.dispose();
  }

  String _friendName(Map<String, dynamic> f) => ContactNames.instance
      .displayName(of: f, registered: (f['username'] ?? 'Friend').toString());

  String _groupName(Map<String, dynamic> g) => (g['title'] ?? 'Group').toString();

  int get _count =>
      _friends.length + _groups.length + _spaces.length + (_wallet ? 1 : 0);

  void _done() {
    Navigator.pop(
      context,
      ShareTargets(
        friends: [for (final f in widget.friends) if (_friends.contains('${f['id']}')) f],
        groups: [for (final g in widget.groups) if (_groups.contains('${g['id']}')) g],
        spaces: [for (final s in widget.spaces) if (_spaces.contains('${s['id']}')) s],
        wallet: _wallet,
        caption: _caption.text.trim(),
      ),
    );
  }

  Widget _header(ColorScheme scheme, IconData icon, String title, String sub) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
        child: Row(children: [
          Icon(icon, size: 18, color: scheme.primary),
          const SizedBox(width: 8),
          Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(sub,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          ),
        ]),
      );

  Widget _tick(ColorScheme scheme, String label, bool on, VoidCallback tap,
          {IconData icon = Icons.person_rounded, bool enabled = true}) =>
      ListTile(
        dense: true,
        enabled: enabled,
        leading: CircleAvatar(
          radius: 17,
          backgroundColor: scheme.primaryContainer,
          child: Icon(icon, size: 18, color: scheme.onPrimaryContainer),
        ),
        title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: Icon(
          on ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
          color: on ? scheme.primary : scheme.outline,
        ),
        onTap: enabled ? tap : null,
      );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final q = _q.text.trim().toLowerCase();
    final friends = [
      for (final f in widget.friends)
        if (q.isEmpty || _friendName(f).toLowerCase().contains(q)) f,
    ];
    final groups = [
      for (final g in widget.groups)
        if (q.isEmpty || _groupName(g).toLowerCase().contains(q)) g,
    ];
    final n = widget.fileCount;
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
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
              child: Text('Tick one place or several — it goes to all of them at once.',
                  style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
            ),
            Expanded(
              child: ListView(
                children: [
                  // ── Wallet Diary: my own record ──
                  _header(scheme, Icons.account_balance_wallet_rounded, 'Wallet Diary',
                      'Your own money record'),
                  SwitchListTile(
                    value: _wallet && widget.walletBlocked == null,
                    onChanged: widget.walletBlocked != null
                        ? null
                        : (v) => setState(() => _wallet = v),
                    title: const Text('Record in my Wallet Diary'),
                    subtitle: Text(widget.walletBlocked ??
                        'Read as receipts or a bank statement — you check each one'),
                  ),
                  // ── Harmony: Our Space ──
                  _header(scheme, Icons.favorite_rounded, 'Harmony',
                      widget.harmonyBlocked ?? 'Pin to Our Space as a moment'),
                  if (widget.harmonyBlocked == null)
                    for (final s in widget.spaces)
                      _tick(
                        scheme,
                        deriveSpaceName(s, widget.myUserId),
                        _spaces.contains('${s['id']}'),
                        () => setState(() {
                          if (!_spaces.remove('${s['id']}')) _spaces.add('${s['id']}');
                        }),
                        icon: Icons.favorite_rounded,
                      ),
                  // ── Circle: chats and groups ──
                  _header(scheme, Icons.forum_rounded, 'Circle', 'Chats and groups'),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                    child: TextField(
                      controller: _q,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        isDense: true,
                        prefixIcon: Icon(Icons.search_rounded),
                        hintText: 'Search chats and groups',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  for (final f in friends)
                    _tick(scheme, _friendName(f), _friends.contains('${f['id']}'), () {
                      setState(() {
                        if (!_friends.remove('${f['id']}')) _friends.add('${f['id']}');
                      });
                    }),
                  for (final g in groups)
                    _tick(scheme, _groupName(g), _groups.contains('${g['id']}'), () {
                      setState(() {
                        if (!_groups.remove('${g['id']}')) _groups.add('${g['id']}');
                      });
                    }, icon: Icons.groups_rounded),
                  if (friends.isEmpty && groups.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(q.isEmpty ? 'No chats yet' : 'No chat matches',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: scheme.onSurfaceVariant)),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
              child: TextField(
                controller: _caption,
                minLines: 1,
                maxLines: 3,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: 'Add a message for the chats and moments (optional)',
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                child: FilledButton.icon(
                  onPressed: _count == 0 ? null : _done,
                  icon: const Icon(Icons.send_rounded),
                  label: Text(_count == 0
                      ? 'Choose where it goes'
                      : _count == 1
                          ? 'Send'
                          : 'Send to $_count places'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
