import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:image_picker/image_picker.dart';
import '../utils/net_image.dart';
import '../utils/message_preview.dart';

import 'api_service.dart';
import '../e2ee/seal_space.dart';
import 'token_helper.dart' show mediaAuthHeaders;
import '../utils/toast_helper.dart';
import '../utils/popup_shell.dart';
import '../utils/app_config.dart';
import '../utils/emoji_field.dart';
import '../widgets/genie_menu.dart';
import 'user_profile_sheet.dart';
import '../utils/readable.dart';
import '../services/contact_names.dart';
import '../utils/prefs_now.dart';
import 'chat_page.dart' show ChatPage;
import 'home_page.dart' show HomePage;
import '../widgets/person_avatar.dart';
import '../utils/avatar_widget.dart' show OnlineDot, OnlineDotBadge, onlineDotFor;
import '../services/now_playing_presence.dart';
import '../services/live_rooms_registry.dart';
import '../services/group_meta.dart';
import 'stories/story_viewer.dart' show StoryHooks;
import '../widgets/pill_search.dart';
import '../utils/radii.dart';
import '../widgets/skeleton.dart';
import '../utils/keyboard.dart';
import '../utils/search_match.dart';

// Groups are presented as CARD POPUPS (AppPopupShell) — not full-window routes —
// so on desktop they never hide the music/chat panels. Selecting or creating a
// group pops back the conversation map; the caller (home_page) then opens it
// inside the chat panel (openGroupInPanel).

// ─────────────────────────────────────────────────────────────────────────────
// Groups list
// ─────────────────────────────────────────────────────────────────────────────

class GroupsScreen extends StatefulWidget {
  const GroupsScreen({super.key});

  @override
  State<GroupsScreen> createState() => _GroupsScreenState();
}

class _GroupsScreenState extends State<GroupsScreen> {
  List<Map<String, dynamic>> _groups = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // Cache-first: paint the last-known groups instantly (shared with the home
    // list's cache) so the page never opens on a spinner, then refresh.
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('cached_groups_v1');
      if (raw != null && mounted) {
        final list = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
        setState(() {
          _groups = list;
          _loading = false;
        });
      }
    } catch (_) {}
    final all = await ApiService().listConversations();
    if (!mounted) return;
    setState(() {
      _groups = all.where((c) => c['is_group'] == true).toList();
      _loading = false;
    });
  }

  Future<void> _newGroup() async {
    final created = await showAppPopup<Map<String, dynamic>>(
        context, const GroupCreateScreen());
    if (!mounted || created == null) return;
    // Bubble the new group up so home opens it in the chat panel.
    Navigator.pop(context, created);
  }

  @override
  Widget build(BuildContext context) {
    return AppPopupShell(
      title: 'Groups',
      icon: Icons.groups_rounded,
      edgeToEdge: true,
      headerAction: IconButton(
        tooltip: 'New group',
        icon: const Icon(Icons.group_add_rounded),
        onPressed: _newGroup,
      ),
      builder: (ctx, isWide) => _body(ctx),
    );
  }

  Widget _body(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(4),
        child: SkeletonList(rows: 6),
      );
    }
    if (_groups.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 28, 24, 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.groups_rounded,
                size: 56, color: scheme.primary.withAlpha(120)),
            const SizedBox(height: 12),
            const Text('No groups yet',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Text('Create one to chat with several friends at once.',
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _newGroup,
              icon: const Icon(Icons.group_add_rounded),
              label: const Text('New group'),
            ),
          ],
        ),
      );
    }
    return ListView.separated(
      shrinkWrap: true,
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount: _groups.length,
      separatorBuilder: (_, _) =>
          Divider(height: 1, color: scheme.outlineVariant.withAlpha(60)),
      itemBuilder: (_, i) => _tile(_groups[i], scheme),
    );
  }

  Widget _tile(Map<String, dynamic> g, ColorScheme scheme) {
    final members = (g['members'] as List?) ?? const [];
    final unread = (g['unread_count'] as num?)?.toInt() ?? 0;
    final lastRaw = withoutReplyQuote((g['last_message'] ?? '').toString());
    // Friendly label if the preview is a bare call / listen outcome token.
    final last = mapOutcomeToken(lastRaw) ?? lastRaw;
    return ListTile(
      onTap: () => Navigator.pop(context, g), // home opens it in the panel
      leading: CircleAvatar(
        backgroundColor: scheme.primaryContainer,
        child: Icon(Icons.groups_rounded, color: scheme.onPrimaryContainer),
      ),
      title: Text((g['title'] ?? 'Group').toString(),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Text(
        last.isNotEmpty ? last : '${members.length} members',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: unread > 0
          ? Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                  color: scheme.primary,
                  borderRadius: BorderRadius.circular(Radii.xl)),
              child: Text('$unread',
                  style: TextStyle(
                      color: readableOn(scheme.primary),
                      fontSize: 12,
                      fontWeight: FontWeight.bold)),
            )
          : null,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Group creation (name + pick friends) — pops back the created conversation.
// ─────────────────────────────────────────────────────────────────────────────

class GroupCreateScreen extends StatefulWidget {
  const GroupCreateScreen({super.key});

  @override
  State<GroupCreateScreen> createState() => _GroupCreateScreenState();
}

class _GroupCreateScreenState extends State<GroupCreateScreen> {
  final _name = TextEditingController();
  final _search = TextEditingController();
  List<Map<String, dynamic>> _friends = [];
  final Set<int> _selected = {};
  bool _loading = true;
  bool _error = false;
  bool _creating = false;

  @override
  void initState() {
    super.initState();
    _search.addListener(() => setState(() {}));
    _loadFriends();
  }

  @override
  void dispose() {
    _name.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _loadFriends() async {
    setState(() {
      _loading = true;
      _error = false;
    });
    try {
      // Same source as the home chat list (the Friend table) → only the user's
      // own contacts, never every registered account.
      final list = await ApiService().getFriends();
      if (!mounted) return;
      setState(() {
        // Groups are a "two friends" thing: only people who saved me back
        // (the server skips anyone else).
        _friends = list
            .where((f) => f['added_by_me'] != false && f['added_me'] != false)
            .toList();
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = true;
      });
    }
  }

  List<Map<String, dynamic>> get _visibleFriends {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return _friends;
    return _friends
        // Match how I saved them OR their registered name.
        .where((f) =>
            looseMatch(
                ContactNames.instance.displayName(
                    of: f, registered: (f['username'] ?? '').toString()),
                q) ||
            looseMatch((f['username'] ?? '').toString(), q))
        .toList();
  }

  Future<void> _create() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      showToast(context, 'Give the group a name.', type: ToastType.error);
      return;
    }
    if (_selected.isEmpty) {
      showToast(context, 'Pick at least one member.', type: ToastType.error);
      return;
    }
    setState(() => _creating = true);
    final conv = await ApiService().createGroup(name, _selected.toList());
    if (!mounted) return;
    setState(() => _creating = false);
    if (conv != null) {
      Navigator.pop(context, conv); // caller opens the new group
    } else {
      showToast(context,
          ApiService.lastGroupRefusal ?? 'Could not create the group.',
          type: ToastType.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppPopupShell(
      title: 'New group',
      icon: Icons.group_add_rounded,
      edgeToEdge: true,
      headerAction: TextButton(
        onPressed: _creating ? null : _create,
        child: _creating
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2.4))
            : Text('Create (${_selected.length})',
                style: TextStyle(
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.w700)),
      ),
      builder: (ctx, isWide) => _body(ctx),
    );
  }

  Widget _body(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
          child: TextField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(
              labelText: 'Group name',
              prefixIcon: Icon(Icons.groups_rounded),
              border: OutlineInputBorder(),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
          child: Row(
            children: [
              Text('Add members',
                  style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurfaceVariant)),
              const Spacer(),
              Text('from your contacts',
                  style:
                      TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant)),
            ],
          ),
        ),
        if (!_loading && !_error && _friends.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: TextField(
              onTapOutside: unfocusOnTapOutside,
              controller: _search,
              decoration: InputDecoration(
                // Pill, like every search box (theme borders are 12 px boxes).
                border: pillSearchBorder(scheme),
                enabledBorder: pillSearchBorder(scheme),
                focusedBorder: pillSearchBorder(scheme, focused: true),
                // One compact height for every search pill (38 px, like Circle's).
                isDense: true,
                constraints: const BoxConstraints(minHeight: 38, maxHeight: 38),
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                prefixIconConstraints: const BoxConstraints(minWidth: 40, minHeight: 38, maxHeight: 38),
                suffixIconConstraints: const BoxConstraints(minWidth: 38, minHeight: 38, maxHeight: 38),
                hintText: 'Search contacts…',
                prefixIcon: const Icon(Icons.search, size: 20),

                filled: true,
                fillColor: scheme.surfaceContainerHighest,

              ),
            ),
          ),
        Flexible(child: _membersArea(scheme)),
      ],
    );
  }

  Widget _membersArea(ColorScheme scheme) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(4),
        child: SkeletonList(rows: 4, avatar: 38),
      );
    }
    if (_error) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.wifi_off_rounded,
                size: 40, color: scheme.onSurfaceVariant),
            const SizedBox(height: 10),
            Text('Couldn’t load your contacts.',
                style: TextStyle(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: _loadFriends,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Retry'),
            ),
          ],
        ),
      );
    }
    if (_friends.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          'No contacts yet. Start a 1:1 chat with someone first — then you can '
          'add them to a group.',
          textAlign: TextAlign.center,
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
      );
    }
    final list = _visibleFriends;
    if (list.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Text('No contacts match “${_search.text.trim()}”.',
            style: TextStyle(color: scheme.onSurfaceVariant)),
      );
    }
    return ListView.builder(
      shrinkWrap: true,
      padding: const EdgeInsets.only(bottom: 8),
      itemCount: list.length,
      itemBuilder: (_, i) {
        final f = list[i];
        final id = (f['id'] as num).toInt();
        final name = ContactNames.instance.displayName(of: f, registered: (f['username'] ?? 'Friend').toString());
        final checked = _selected.contains(id);
        return CheckboxListTile(
          value: checked,
          onChanged: (v) => setState(() {
            if (v == true) {
              _selected.add(id);
            } else {
              _selected.remove(id);
            }
          }),
          secondary: PersonAvatar(
            name: name,
            avatar: f['avatar_url'] as String?,
          ),
          title: Text(name),
        );
      },
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Group info / settings — avatar · name · members · add/remove · leave
// ─────────────────────────────────────────────────────────────────────────────

class GroupInfoScreen extends StatefulWidget {
  final int conversationId;
  const GroupInfoScreen({super.key, required this.conversationId});

  @override
  State<GroupInfoScreen> createState() => _GroupInfoScreenState();
}

class _GroupInfoScreenState extends State<GroupInfoScreen> {
  Map<String, dynamic>? _conv;
  int? _myUid;
  String _apiBase = '';
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // Who "me" is from the last session, BEFORE the first paint — otherwise
    // the cached member list painted me as someone else (my own saved
    // contact name, "Online", counted in "N online") until the profile call
    // came back.
    _myUid = int.tryParse(prefsNow?.getString('my_user_id') ?? '');
    AppConfig.baseUrl.then((b) {
      if (mounted) setState(() => _apiBase = b);
    });
    _load();
  }

  bool get _isAdmin => (_conv?['my_role']?.toString() ?? '') == 'admin';
  List _members() => (_conv?['members'] as List?) ?? const [];

  String get _infoCacheKey =>
      'cached_group_info_${widget.conversationId}_v1';

  Future<void> _load() async {
    // Cache-first: paint the last-known group info (name, members, roles)
    // instantly so the page never opens on a spinner, then refresh.
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_infoCacheKey);
      if (raw != null && mounted) {
        setState(() {
          _conv = (jsonDecode(raw) as Map).cast<String, dynamic>();
          _loading = false;
        });
      }
    } catch (_) {}
    _myUid ??= (await ApiService().getUserData())['id'] as int?;
    final c = await ApiService().getConversation(widget.conversationId);
    if (!mounted) return;
    if (c != null) {
      setState(() {
        _conv = c;
        _loading = false;
      });
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_infoCacheKey, jsonEncode(c));
      } catch (_) {}
    } else if (_loading) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  String? _fullAvatar() {
    final a = (_conv?['avatar_url'] ?? '').toString();
    if (a.isEmpty) return null;
    return a.startsWith('http') ? a : '$_apiBase$a';
  }

  Future<void> _changeAvatar() async {
    if (!_isAdmin) return;
    try {
      final x = await ImagePicker()
          .pickImage(source: ImageSource.gallery, imageQuality: 80);
      if (x == null) return;
      if (!mounted) return;
      setState(() => _busy = true);
      final bytes = await x.readAsBytes();
      // 🔒 Locked for the members when their Aluta can open it.
      final ok = await ApiService()
          .setGroupPhoto(widget.conversationId, bytes, x.name);
      if (!mounted) return;
      setState(() => _busy = false);
      if (ok) {
        await _load();
      } else {
        showToast(context, 'Could not update the photo.',
            type: ToastType.error);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _busy = false);
        showToast(context, 'Could not update the photo.',
            type: ToastType.error);
      }
    }
  }

  Future<void> _rename() async {
    if (!_isAdmin) return;
    final ctrl =
        TextEditingController(text: (_conv?['title'] ?? '').toString());
    final newName = await showDialog<String>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('Group name'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            // Tap to insert emojis into the group name.
            suffixIcon: emojiSuffixButton(dctx, ctrl),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dctx),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(dctx, ctrl.text.trim()),
              child: const Text('Save')),
        ],
      ),
    );
    if (newName == null || newName.isEmpty) return;
    if (!mounted) return;
    setState(() => _busy = true);
    final ok = await ApiService()
        .updateGroup(widget.conversationId, title: newName);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      await _load();
    } else {
      showToast(context, 'Could not rename.', type: ToastType.error);
    }
  }

  Future<void> _setAdminsOnly(bool v) async {
    if (!_isAdmin) return;
    setState(() {
      _busy = true;
      _conv?['admins_only'] = v; // optimistic
    });
    final ok =
        await ApiService().updateGroup(widget.conversationId, adminsOnly: v);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      showToast(
          context,
          v
              ? 'Only admins can send messages now'
              : 'Everyone can send messages again',
          type: ToastType.success);
      await _load();
    } else {
      if (!mounted) return;
      setState(() => _conv?['admins_only'] = !v);
      showToast(context, 'Could not change that — try again.',
          type: ToastType.error);
    }
  }

  Future<void> _setShareHistory(bool v) async {
    if (!_isAdmin) return;
    setState(() {
      _busy = true;
      _conv?['share_history'] = v; // optimistic
    });
    final ok = await ApiService()
        .updateGroup(widget.conversationId, shareHistory: v);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      if (v) SealSpace.instance.serveHistory(widget.conversationId);
      showToast(
          context,
          v
              ? 'New members can read earlier messages'
              : 'New members see only what’s sent after they join',
          type: ToastType.success);
      await _load();
    } else {
      if (!mounted) return;
      setState(() => _conv?['share_history'] = !v);
      showToast(context, 'Could not change that — try again.',
          type: ToastType.error);
    }
  }

  Future<void> _setRole(int uid, String name, bool makeAdmin) async {
    setState(() => _busy = true);
    final ok = await ApiService().setGroupMemberRole(
        widget.conversationId, uid, makeAdmin ? 'admin' : 'member');
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      showToast(
          context,
          makeAdmin ? '$name is now an admin' : '$name is no longer an admin',
          type: ToastType.success);
      await _load();
    } else {
      showToast(
          context,
          makeAdmin
              ? 'Could not make $name an admin.'
              : 'Could not change that — a group needs at least one admin.',
          type: ToastType.error);
    }
  }

  Future<void> _removeMember(int uid) async {
    setState(() => _busy = true);
    final ok = await ApiService().removeGroupMember(widget.conversationId, uid);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      await _load();
    } else {
      showToast(context, 'Could not remove member.', type: ToastType.error);
    }
  }

  Future<void> _addMembers() async {
    final existing =
        _members().map((m) => (m['user_id'] as num).toInt()).toSet();
    final picked = await showAppPopup<List<int>>(
      context,
      _AddMembersPicker(exclude: existing),
    );
    if (picked == null || picked.isEmpty) return;
    if (!mounted) return;
    setState(() => _busy = true);
    final ok = await ApiService().addGroupMembers(widget.conversationId, picked);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      // 🔒 A group that shares its history: hand the newcomers the earlier
      // messages' keys this phone holds.
      if (_conv?['share_history'] == true) {
        SealSpace.instance.serveHistory(widget.conversationId);
      }
      // 🔒 Its sealed name / photo sealed again so the newcomers can read
      // them.
      await ApiService().resealGroupMeta(widget.conversationId);
      await _load();
    } else {
      showToast(context, ApiService.lastGroupRefusal ?? 'Could not add members.',
          type: ToastType.error);
    }
  }

  Future<void> _leave() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('Leave group?'),
        content: const Text(
            'You will stop receiving this group\'s messages.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(dctx, true),
              child: const Text('Leave')),
        ],
      ),
    );
    if (yes != true) return;
    final ok = await ApiService().leaveConversation(widget.conversationId);
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context, 'left'); // caller closes the panel
    } else {
      showToast(context, 'Could not leave the group.', type: ToastType.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppPopupShell(
      title: 'Group info',
      icon: Icons.info_outline_rounded,
      edgeToEdge: true,
      // Room for the two-pane desktop layout (card + members).
      desktopMaxWidth: 1180,
      builder: (ctx, isWide) => _loading
          ? const Padding(
              padding: EdgeInsets.all(4),
              child: SkeletonList(rows: 6))
          // Live: who's playing, a jam starting/ending, a new crown — the
          // page repaints the moment any of it changes.
          : ListenableBuilder(
              listenable: Listenable.merge([
                NowPlayingPresence.instance,
                LiveRoomsRegistry.instance,
                GroupMeta.instance,
              ]),
              builder: (c, _) => _body(c),
            ),
    );
  }

  // ── Live facts about the group (all from what this phone may already see:
  //    presence only for my mutual friends, the jam room, the DJ crowns) ──

  int _uidOf(dynamic m) => (m['user_id'] as num).toInt();

  /// What a member is playing right now, as I'm allowed to see it (never
  /// for myself — I know what I'm playing).
  Map<String, dynamic>? _playing(int uid) =>
      uid == _myUid ? null : NowPlayingPresence.instance.trackFor(uid);

  /// Members in the order that matters: me, then whoever's listening, then
  /// online, then admins, then everyone else by name.
  List _sortedMembers() {
    final list = List.of(_members());
    int rank(dynamic m) {
      final uid = _uidOf(m);
      if (uid == _myUid) return 0;
      if (_playing(uid) != null) return 1;
      if (m['is_online'] == true) return 2;
      if ((m['role'] ?? '') == 'admin') return 3;
      return 4;
    }

    String name(dynamic m) => ContactNames.instance
        .displayName(of: m, registered: (m['username'] ?? '').toString())
        .toLowerCase();
    list.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : name(a).compareTo(name(b));
    });
    return list;
  }

  String _shownName(dynamic m) {
    final uid = _uidOf(m);
    if (uid == _myUid) return 'You';
    return ContactNames.instance.displayName(
        of: m, registered: (m['username'] ?? 'User').toString());
  }

  dynamic _memberById(int? id) {
    if (id == null) return null;
    for (final m in _members()) {
      if (_uidOf(m) == id) return m;
    }
    return null;
  }

  Widget _body(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, cons) {
      // Wide (desktop / landscape tablet): the group's card on the left, the
      // members filling the right — no more one thin list stretched across
      // the whole width. Phones keep one column with Leave pinned below.
      final wide = cons.maxWidth >= 760;
      if (wide) {
        final listW = cons.maxWidth - 360 - 1;
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1180),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 360,
                  child: Column(children: [
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
                        child: _heroCard(scheme),
                      ),
                    ),
                    _leaveFooter(scheme),
                  ]),
                ),
                VerticalDivider(
                    width: 1,
                    thickness: 1,
                    color: scheme.outlineVariant.withAlpha(70)),
                Expanded(child: _membersPane(scheme, columns: listW >= 720)),
              ],
            ),
          ),
        );
      }
      // Top-aligned (not floating mid-page), Leave pinned at the bottom.
      return Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Column(
            children: [
              Expanded(
                child: CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                      sliver: SliverToBoxAdapter(child: _heroCard(scheme)),
                    ),
                    ..._memberSlivers(scheme, columns: false),
                  ],
                ),
              ),
              _leaveFooter(scheme),
            ],
          ),
        ),
      );
    });
  }

  /// The group's card: photo, name, counts, what's live right now, the DJ
  /// crowns, and the admins-only setting.
  Widget _heroCard(ColorScheme scheme) {
    final title = (_conv?['title'] ?? 'Group').toString();
    final avatar = _fullAvatar();
    final members = _members();
    final online = members
        .where((m) => _uidOf(m) != _myUid && m['is_online'] == true)
        .length;
    return Column(
      children: [
        GestureDetector(
          onTap: (_isAdmin && !_busy) ? _changeAvatar : null,
          child: Stack(
            alignment: Alignment.bottomRight,
            children: [
              CircleAvatar(
                radius: 44,
                backgroundColor: scheme.primaryContainer,
                backgroundImage: avatar != null
                    ? authNetworkImageProvider(avatar, mediaAuthHeaders(avatar), cacheSize: 264)
                    : null,
                child: avatar == null
                    ? Icon(Icons.groups_rounded,
                        size: 40, color: scheme.onPrimaryContainer)
                    : null,
              ),
              if (_isAdmin)
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                      color: scheme.primary, shape: BoxShape.circle),
                  child: Icon(Icons.camera_alt_rounded,
                      size: 15, color: readableOn(scheme.primary)),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(title,
                  style: const TextStyle(
                      fontSize: 19, fontWeight: FontWeight.w800),
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis),
            ),
            if (_isAdmin)
              IconButton(
                icon: const Icon(Icons.edit_rounded, size: 18),
                onPressed: _busy ? null : _rename,
                tooltip: 'Rename',
              ),
          ],
        ),
        Text(
          online > 0
              ? '${members.length} members · $online online'
              : '${members.length} members',
          style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 14),
        _rightNow(scheme),
        const SizedBox(height: 10),
        if (_isAdmin)
          SwitchListTile.adaptive(
            dense: true,
            contentPadding: EdgeInsets.zero,
            secondary: Icon(Icons.shield_rounded, color: accentInk(scheme)),
            title: const Text('Only admins can send messages'),
            subtitle: const Text('Everyone can still read, react and vote'),
            value: _conv?['admins_only'] == true,
            onChanged: _busy ? null : _setAdminsOnly,
          )
        else if (_conv?['admins_only'] == true)
          Row(children: [
            Icon(Icons.shield_outlined, size: 16, color: accentInk(scheme)),
            const SizedBox(width: 8),
            Expanded(
              child: Text('Only admins can send messages in this group',
                  style: TextStyle(
                      fontSize: 12.5, color: scheme.onSurfaceVariant)),
            ),
          ]),
        // 🔒 History for newcomers: members' phones hand over the earlier
        // messages' keys (the server can't read them either way).
        if (_isAdmin)
          SwitchListTile.adaptive(
            dense: true,
            contentPadding: EdgeInsets.zero,
            secondary: Icon(Icons.history_rounded, color: accentInk(scheme)),
            title: const Text('New members can read earlier messages'),
            subtitle: const Text(
                'Members’ phones pass them the keys — still end-to-end '
                'encrypted'),
            value: _conv?['share_history'] == true,
            onChanged: _busy ? null : _setShareHistory,
          )
        else if (_conv?['share_history'] == true)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(children: [
              Icon(Icons.history_rounded,
                  size: 16, color: accentInk(scheme)),
              const SizedBox(width: 8),
              Expanded(
                child: Text('New members can read earlier messages',
                    style: TextStyle(
                        fontSize: 12.5, color: scheme.onSurfaceVariant)),
              ),
            ]),
          ),
      ],
    );
  }

  /// "Right now" — the group's pulse: a live jam (join it), who's listening,
  /// and the week's / today's jam DJ. A calm line when it's all quiet.
  Widget _rightNow(ColorScheme scheme) {
    final cid = widget.conversationId;
    final room = LiveRoomsRegistry.instance.roomForConversation(cid);
    final listening =
        _members().where((m) => _playing(_uidOf(m)) != null).toList();
    final weekDj = _memberById(GroupMeta.instance.djWeekIdOf(cid));
    final dayDj = _memberById(GroupMeta.instance.djDayIdOf(cid));
    final rows = <Widget>[];

    if (room != null) {
      final host = (room['host_username'] ?? 'Someone').toString();
      final n = (room['listeners'] as num?)?.toInt() ?? 0;
      final song = ((room['track'] as Map?)?['title'] ?? '').toString();
      rows.add(_pulseRow(
        scheme,
        icon: Icons.graphic_eq_rounded,
        live: true,
        title: 'Jam live · $host${n > 0 ? ' + $n' : ''}',
        subtitle: song.isEmpty ? null : '♪ $song',
        action: LiveRoomsRegistry.instance.joinRoom == null
            ? null
            : TextButton(
                onPressed: () {
                  final join = LiveRoomsRegistry.instance.joinRoom;
                  Navigator.pop(context);
                  join?.call(room);
                },
                child: const Text('Join'),
              ),
      ));
    }
    if (listening.isNotEmpty) {
      final names = listening.take(2).map(_shownName).join(', ');
      final more = listening.length > 2 ? ' +${listening.length - 2}' : '';
      rows.add(_pulseRow(
        scheme,
        icon: Icons.headphones_rounded,
        title: '${listening.length} listening now',
        subtitle: '$names$more',
      ));
    }
    if (weekDj != null) {
      rows.add(_pulseRow(
        scheme,
        icon: Icons.emoji_events_rounded,
        title: 'DJ of the week · ${_shownName(weekDj)}',
        subtitle: 'Most jam winners played in 7 days',
      ));
    }
    if (dayDj != null && dayDj != weekDj) {
      rows.add(_pulseRow(
        scheme,
        icon: Icons.album_rounded,
        title: "Today's DJ · ${_shownName(dayDj)}",
        subtitle: 'Most jam winners played today',
      ));
    } else if (dayDj != null) {
      // Same person holds both crowns — say so on the one line.
      rows.removeLast();
      rows.add(_pulseRow(
        scheme,
        icon: Icons.emoji_events_rounded,
        title: 'DJ of the week & today · ${_shownName(dayDj)}',
        subtitle: 'Most jam winners played — this week and today',
      ));
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(Radii.lg),
        border: Border.all(color: scheme.outlineVariant.withAlpha(70)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('RIGHT NOW',
              style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.2,
                  color: scheme.onSurfaceVariant)),
          const SizedBox(height: 6),
          if (rows.isEmpty)
            Text('Quiet for now — start a jam from the chat and crown a DJ 🎶',
                style:
                    TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant))
          else
            ...rows,
        ],
      ),
    );
  }

  Widget _pulseRow(ColorScheme scheme,
      {required IconData icon,
      required String title,
      String? subtitle,
      bool live = false,
      Widget? action}) {
    final ink = accentInk(scheme);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: (live ? Colors.redAccent : ink).withValues(alpha: 0.14),
          ),
          child: Icon(icon,
              size: 16, color: live ? Colors.redAccent : ink),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w700)),
              if (subtitle != null)
                Text(subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 11.5, color: scheme.onSurfaceVariant)),
            ],
          ),
        ),
        ?action,
      ]),
    );
  }

  Widget _leaveFooter(ColorScheme scheme) {
    return Container(
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: scheme.outlineVariant.withAlpha(90)),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: _busy ? null : _leave,
          icon: const Icon(Icons.logout_rounded),
          label: const Text('Leave group'),
          style: OutlinedButton.styleFrom(
            foregroundColor: scheme.error,
            side: BorderSide(color: scheme.error.withAlpha(120)),
          ),
        ),
      ),
    );
  }

  /// Members pane for the wide layout (its own scroll).
  Widget _membersPane(ColorScheme scheme, {required bool columns}) {
    return CustomScrollView(
      slivers: [
        const SliverToBoxAdapter(child: SizedBox(height: 8)),
        ..._memberSlivers(scheme, columns: columns),
        const SliverToBoxAdapter(child: SizedBox(height: 16)),
      ],
    );
  }

  String _memberQuery = '';

  /// Header (count · Add · search when the group is big) + the members, as
  /// a list on phones or two columns of cards on a roomy desktop pane.
  List<Widget> _memberSlivers(ColorScheme scheme, {required bool columns}) {
    final all = _sortedMembers();
    final q = _memberQuery.trim().toLowerCase();
    final shown = q.isEmpty
        ? all
        : all
            .where((m) =>
                looseMatch(_shownName(m), q) ||
                looseMatch((m['username'] ?? '').toString(), q))
            .toList();
    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        sliver: SliverToBoxAdapter(
          child: Column(children: [
            Row(children: [
              Text('MEMBERS · ${all.length}',
                  style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.2,
                      color: scheme.onSurfaceVariant)),
              const Spacer(),
              if (_isAdmin)
                TextButton.icon(
                  onPressed: _busy ? null : _addMembers,
                  icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
                  label: const Text('Add'),
                ),
            ]),
            // Big groups get a quick filter.
            if (all.length > 8)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: TextField(
                  onTapOutside: unfocusOnTapOutside,
                  onChanged: (v) => setState(() => _memberQuery = v),
                  decoration: InputDecoration(
                    // Pill, like every search box (theme borders are 12 px boxes).
                    border: pillSearchBorder(scheme),
                    enabledBorder: pillSearchBorder(scheme),
                    focusedBorder: pillSearchBorder(scheme, focused: true),
                    // One compact height for every search pill (38 px, like Circle's).
                    isDense: true,
                    constraints: const BoxConstraints(minHeight: 38, maxHeight: 38),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    prefixIconConstraints: const BoxConstraints(minWidth: 40, minHeight: 38, maxHeight: 38),
                    suffixIconConstraints: const BoxConstraints(minWidth: 38, minHeight: 38, maxHeight: 38),
                    hintText: 'Search members…',
                    prefixIcon: const Icon(Icons.search, size: 20),

                    filled: true,
                    fillColor: scheme.surfaceContainerHighest,

                  ),
                ),
              ),
          ]),
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        sliver: columns
            ? SliverGrid(
                gridDelegate:
                    const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 420,
                  mainAxisExtent: 74,
                  crossAxisSpacing: 8,
                  mainAxisSpacing: 6,
                ),
                delegate: SliverChildBuilderDelegate(
                  (_, i) => _memberTile(shown[i], scheme, card: true),
                  childCount: shown.length,
                ),
              )
            : SliverList(
                delegate: SliverChildBuilderDelegate(
                  (_, i) => _memberTile(shown[i], scheme),
                  childCount: shown.length,
                ),
              ),
      ),
    ];
  }

  // Build a full media URL from a stored relative avatar ref.
  String? _fullUrl(String rel) {
    if (rel.isEmpty) return null;
    return rel.startsWith('http') ? rel : '$_apiBase$rel';
  }

  Widget _badge(ColorScheme scheme, String text, {IconData? icon}) {
    final ink = accentInk(scheme);
    return Container(
      margin: const EdgeInsets.only(left: 6),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(Radii.sm),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.35)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[
          Icon(icon, size: 10, color: ink),
          const SizedBox(width: 3),
        ],
        Text(text,
            style: TextStyle(
                fontSize: 10.5, fontWeight: FontWeight.w800, color: ink)),
      ]),
    );
  }

  Widget _memberTile(dynamic m, ColorScheme scheme, {bool card = false}) {
    final uid = _uidOf(m);
    // The profile card resolves the saved name itself (and shows the
    // registered one under it), so it gets the registered name; the row
    // shows how I saved them.
    final name = (m['username'] ?? 'User').toString();
    final shown = ContactNames.instance.displayName(of: m, registered: name);
    final role = (m['role'] ?? 'member').toString();
    final phone = (m['phone'] ?? '').toString();
    final isSelf = uid == _myUid;
    final online = !isSelf && m['is_online'] == true;
    // Same reading as every online dot: 🎧 ready · ring weak · plain.
    final dot = onlineDotFor(online ? m['net_grade'] : null);
    final avatar = _fullUrl((m['avatar_url'] ?? '').toString());
    final track = _playing(uid);
    final song = (track?['title'] ?? '').toString();
    final artist = (track?['artist'] ?? '').toString();
    final cid = widget.conversationId;
    final weekDj = GroupMeta.instance.djWeekIdOf(cid) == uid;
    final dayDj = GroupMeta.instance.djDayIdOf(cid) == uid;
    final ink = accentInk(scheme);
    final tuneIn = StoryHooks.tuneIn;

    // Photo with presence: an accent ring while they're playing, a green
    // dot when online (both only for people I may see that of).
    final face = SizedBox(
      width: 46,
      height: 46,
      child: Stack(clipBehavior: Clip.none, children: [
        Container(
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
                color: track != null ? ink : Colors.transparent, width: 2),
          ),
          child: CircleAvatar(
            radius: 19,
            backgroundColor: scheme.primaryContainer,
            backgroundImage: avatar != null
                ? authNetworkImageProvider(avatar, mediaAuthHeaders(avatar), cacheSize: 114)
                : null,
            child: avatar == null
                ? Text(shown.isNotEmpty ? shown[0].toUpperCase() : '?',
                    style: TextStyle(color: scheme.onPrimaryContainer))
                : null,
          ),
        ),
        if (track != null)
          Positioned(
            right: -2,
            bottom: -2,
            child: Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                  color: ink,
                  shape: BoxShape.circle,
                  border: Border.all(color: scheme.surface, width: 2)),
              child: Icon(Icons.headphones_rounded,
                  size: 10, color: readableOn(ink)),
            ),
          )
        else if (online)
          Positioned(
            right: dot.$1 == OnlineDot.ready ? -1 : 1,
            bottom: dot.$1 == OnlineDot.ready ? -1 : 1,
            child: Tooltip(
              message: dot.$2,
              child: OnlineDotBadge(
                  style: dot.$1,
                  size: dot.$1 == OnlineDot.ready ? 15 : 12),
            ),
          ),
      ]),
    );

    String? sub;
    if (track != null) {
      sub = artist.isNotEmpty && artist != '<unknown>'
          ? '♪ $song · $artist'
          : '♪ $song';
    } else if (online) {
      sub = dot.$2;
    } else if (isSelf) {
      sub = role == 'admin' ? 'You manage this group' : null;
    }

    final menu = _isAdmin
        ? GeniePopupMenuButton<String>(
            tooltip: 'Member options',
            icon: const Icon(Icons.more_vert_rounded, size: 20),
            onSelected: (v) {
              if (_busy) return;
              if (v == 'admin') _setRole(uid, name, true);
              if (v == 'member') _setRole(uid, name, false);
              if (v == 'remove') _removeMember(uid);
            },
            itemBuilder: (_) => [
              if (role != 'admin')
                const PopupMenuItem(
                    value: 'admin',
                    child: Row(children: [
                      Icon(Icons.shield_rounded, size: 20),
                      SizedBox(width: 12),
                      Text('Make admin'),
                    ])),
              if (role == 'admin')
                PopupMenuItem(
                    value: 'member',
                    child: Row(children: [
                      const Icon(Icons.shield_outlined, size: 20),
                      const SizedBox(width: 12),
                      Text(isSelf ? 'Step down as admin' : 'Dismiss as admin'),
                    ])),
              if (!isSelf)
                PopupMenuItem(
                    value: 'remove',
                    child: Row(children: [
                      Icon(Icons.remove_circle_outline_rounded,
                          size: 20, color: scheme.error),
                      const SizedBox(width: 12),
                      Text('Remove from group',
                          style: TextStyle(color: scheme.error)),
                    ])),
            ],
          )
        : null;

    final row = InkWell(
      borderRadius: BorderRadius.circular(Radii.lg),
      // Tap a member to view their profile details (photo, name, number).
      onTap: () => showUserProfile(
        context,
        username: name,
        userId: uid,
        phone: phone.isEmpty ? null : phone,
        avatarUrl: avatar,
        isOnline: online,
        onTuneIn: (track != null && tuneIn != null)
            ? () => tuneIn(context, uid, shown, song)
            : null,
        // Straight to my DM with them (never with myself) — in the chat
        // panel like any DM: close Group info, open it there.
        onMessage: isSelf
            ? null
            : HomePage.openDm != null
                ? () {
                    Navigator.of(context).maybePop();
                    HomePage.openDm!({
                      'id': uid,
                      'username': name,
                      'phone': phone,
                      'avatar_url': (m['avatar_url'] ?? '').toString(),
                    });
                  }
                : () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => ChatPage(
                    friendId: uid,
                    friendName: shown,
                    friendAvatar: (m['avatar_url'] ?? '').toString(),
                    textColor: scheme.onSurface,
                  ),
                )),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
            horizontal: card ? 10 : 4, vertical: card ? 0 : 6),
        child: Row(children: [
          face,
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Flexible(
                    child: Text(isSelf ? 'Me' : shown,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 14.5, fontWeight: FontWeight.w600)),
                  ),
                  if (role == 'admin')
                    _badge(scheme, 'Admin', icon: Icons.shield_rounded),
                  if (weekDj) _badge(scheme, '👑 DJ'),
                  if (dayDj && !weekDj) _badge(scheme, '🎧 Today'),
                ]),
                if (sub != null)
                  Text(sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight:
                              track != null ? FontWeight.w600 : FontWeight.w400,
                          color: track != null
                              ? ink
                              : online
                                  ? Colors.green
                                  : scheme.onSurfaceVariant)),
              ],
            ),
          ),
          // Playing → one tap to tune in, right from the member row.
          if (track != null && tuneIn != null)
            IconButton(
              tooltip: 'Tune in',
              icon: Icon(Icons.headphones_rounded, color: ink, size: 20),
              onPressed: () => tuneIn(context, uid, shown, song),
            ),
          ?menu,
        ]),
      ),
    );
    if (!card) return row;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(Radii.lg),
        border: Border.all(
            color: track != null
                ? ink.withValues(alpha: 0.45)
                : scheme.outlineVariant.withAlpha(60)),
      ),
      child: row,
    );
  }
}

// A small popup that returns the selected friend ids to add to a group.
class _AddMembersPicker extends StatefulWidget {
  final Set<int> exclude;
  const _AddMembersPicker({required this.exclude});

  @override
  State<_AddMembersPicker> createState() => _AddMembersPickerState();
}

class _AddMembersPickerState extends State<_AddMembersPicker> {
  List<Map<String, dynamic>> _friends = [];
  final Set<int> _selected = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    List<Map<String, dynamic>> list = [];
    try {
      list = await ApiService().getFriends();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _friends = list
          .where((f) => !widget.exclude.contains((f['id'] as num).toInt()))
          // Mutual friends only (the server skips one-sided contacts).
          .where((f) => f['added_by_me'] != false && f['added_me'] != false)
          .toList();
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AppPopupShell(
      title: 'Add members',
      icon: Icons.person_add_alt_1_rounded,
      edgeToEdge: true,
      headerAction: TextButton(
        onPressed:
            _selected.isEmpty ? null : () => Navigator.pop(context, _selected.toList()),
        child: Text('Add (${_selected.length})',
            style: TextStyle(
                color: Theme.of(context).colorScheme.primary,
                fontWeight: FontWeight.w700)),
      ),
      builder: (ctx, isWide) {
        final scheme = Theme.of(ctx).colorScheme;
        if (_loading) {
          return const Padding(
            padding: EdgeInsets.all(4),
            child: SkeletonList(rows: 5, avatar: 38),
          );
        }
        if (_friends.isEmpty) {
          return Padding(
            padding: const EdgeInsets.all(24),
            child: Text('Everyone in your contacts is already here.',
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant)),
          );
        }
        return ListView.builder(
          shrinkWrap: true,
          itemCount: _friends.length,
          itemBuilder: (_, i) {
            final f = _friends[i];
            final id = (f['id'] as num).toInt();
            final name = ContactNames.instance.displayName(of: f, registered: (f['username'] ?? 'Friend').toString());
            return CheckboxListTile(
              value: _selected.contains(id),
              onChanged: (v) => setState(() {
                if (v == true) {
                  _selected.add(id);
                } else {
                  _selected.remove(id);
                }
              }),
              secondary: PersonAvatar(
                name: name,
                avatar: f['avatar_url'] as String?,
              ),
              title: Text(name),
            );
          },
        );
      },
    );
  }
}
