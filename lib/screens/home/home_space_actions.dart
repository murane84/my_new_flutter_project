part of '../home_page.dart';

// Split out of home_page.dart (pure code-movement, no behaviour change):
// Our Space + friend action flows (open/pin/unpin/moment + sheets). A private extension on HomePageState — a library `part`, so it
// shares the file's imports and reaches every private field/method. None
// of these methods call setState directly, so the extension stays clear of
// @protected members.

extension _HomeSpaceActions on HomePageState {
  /// Opening a Space asks first, so a bystander can't read the couple's
  /// private diary, chat or wallet on an already-open phone: the device
  /// lock (fingerprint / face / PIN / Windows Hello) with quick unlock on —
  /// the password if that's cancelled — and otherwise (no phone lock, the
  /// web) the Aluta password. Open while a Space is, and 2 minutes after;
  /// locked again when Aluta goes to the background ([WalletLock.space]).
  Future<bool> _spaceUnlockGate() => WalletLock.space.ensureUnlocked(
      navigatorKey.currentContext ?? context, 'Unlock Our Space',
      passwordAfterDevice: true);
  /// Open the "Aluta Together" paywall, refreshing plan + spaces on return.
  Future<void> _openTogether() async {
    await showAppPopup(
      navigatorKey.currentContext ?? context,
      TogetherScreen(
        initialTogether: _isTogether,
        myUserId: _myUserId,
        onChanged: () {
          _loadPlan();
          _loadSpaces();
        },
      ),
      avatarFlight: true, // opens like Profile (fade + rise, panel shape)
    );
    _loadPlan();
  }

  /// The primary (hero) Space, if one is pinned.
  Map<String, dynamic>? get _primarySpace {
    for (final s in _spaces) {
      if (s['is_primary'] == true) return s;
    }
    return _spaces.isNotEmpty ? _spaces.first : null;
  }

  /// Open a Space's relationship profile, then refresh the hero on return.
  /// [origin] (a tap point on the bond hero/chip) makes the page genie out of
  /// and back into that exact spot; falls back to the last recorded space tap.
  Future<void> _openSpace(Map<String, dynamic> space,
      {Offset? origin,
      bool startWithSong = false,
      String? startSection,
      List<String>? sharedFiles,
      bool fromDot = false}) async {
    // Extra privacy: the Space lock first. A failed / cancelled check simply
    // doesn't open it.
    if (!await _spaceUnlockGate()) return;
    if (!mounted) return;
    final launchFrom = origin ?? _spaceOpenOrigin;
    // Remember which tile launched this so the minimize genie can re-read that
    // tile's LIVE position each frame — even if the friend list reorders or the
    // user scrolls it up/down while Our Space is open.
    final tappedId = _spaceOpenOriginId ?? (space['id'] as num?)?.toInt();
    _spaceOpenOrigin = null;
    _spaceOpenOriginId = null;
    final resolver = tappedId == null
        ? null
        : () {
            final c = _spaceTileCtx[tappedId];
            if (c == null || !c.mounted) return null;
            final box = c.findRenderObject();
            if (box is! RenderBox || !box.hasSize || !box.attached) {
              return null;
            }
            return box.localToGlobal(box.size.center(Offset.zero));
          };
    // Open while it shows (its wallet isn't asked again), and [grace] after.
    WalletLock.space.enter();
    _openSpaceId = (space['id'] as num?)?.toInt();
    try {
      await showAppPopup(
        navigatorKey.currentContext ?? context,
        // Locked again while open (Aluta went to the background): covered
        // until the same check passes — the Space is kept as it was.
        Builder(builder: (gateCtx) => WalletGate(
          lock: WalletLock.space,
          reason: 'Unlock Our Space',
          title: 'Our Space is locked',
          secure: false,
          opaque: true,
          // The locked page covers the Space's own header: "Not now", and a
          // cancelled check, close the Space (minimise it back to its tile).
          onBack: () => Navigator.of(gateCtx).maybePop(),
          onCancel: () => Navigator.of(gateCtx).maybePop(),
          child: RelationshipSpacePage(
            space: space,
            apiBase: _apiBase,
            myUserId: _myUserId,
            myName: _username.isNotEmpty ? _username : 'You',
            myAvatarUrl: _avatarFull(_myAvatar),
            onChanged: _loadSpaces,
            startWithSong: startWithSong,
            startSection: startSection,
            sharedFiles: sharedFiles,
            // Hand Our Space the SAME app-wide ⋮ menu the home header uses, so the
            // user can navigate the platform (Together, Groups, Friends, Profile,
            // Sign out…) without minimising the Space first. Built here because
            // these actions live on HomePageState; anchored to the Space header's
            // own context so its popups present over the current route.
            mainMenuBuilder: (menuCtx) => _buildOverflowMenu(
              menuCtx,
              Provider.of<ThemeProvider>(menuCtx, listen: false),
              Theme.of(menuCtx).colorScheme,
            ),
          ),
        )),
        // Dismiss reads as "minimize" — and when we know where it was opened from,
        // it genies straight back into that bond point instead of sliding down.
        // [origin] seeds the spot; [originResolver] keeps it live as the tile moves.
        minimizeStyle: true,
        origin: launchFrom,
        originResolver: resolver,
        // Our Space is a whole full-screen page — ease it in/out over a longer
        // beat and grow it softly from the tile (85% → 100%) instead of popping
        // out of a tiny point, so appearing and minimising feel graceful.
        duration: Motion.slow,
        // Reopened where it was left: it grows out of the red dot on the i.
        genieMinScale: fromDot ? 0.06 : 0.85,
      );
    } finally {
      WalletLock.space.leave();
      _openSpaceId = null;
    }
    _loadSpaces();
  }

  /// The Space (if any) that pins this friend.
  /// Have we BOTH saved each other? Only then do the "two friends"
  /// features apply (bonds, watches, moments…) — a one-sided contact can
  /// only message (the server enforces it; this keeps the UI honest).
  bool _isMutual(int friendId) {
    final f = _allFriends.firstWhere(
        (x) => (x['id'] as num?)?.toInt() == friendId,
        orElse: () => const <String, dynamic>{});
    return f.isNotEmpty && f['added_by_me'] != false && f['added_me'] != false;
  }

  /// My Space with [friendId] only once the bond is ACCEPTED (status
  /// 'active'). Every bond signal — the heart pin, heartbeat, rings, the
  /// row's heartbeat blink, header extras — waits for this; until then
  /// they look like any circle friend (the pinned Space itself still opens
  /// via [_spaceWithFriend]). Matches the server, where only an accepted
  /// bond counts (privacy.py).
  Map<String, dynamic>? _bondWith(int friendId) {
    final s = _spaceWithFriend(friendId);
    if (s == null) return null;
    final st = s['status'];
    return (st == null || st == 'active') ? s : null;
  }

  Map<String, dynamic>? _spaceWithFriend(int friendId) {
    for (final s in _spaces) {
      for (final m in ((s['members'] as List?) ?? const []).whereType<Map>()) {
        if ((m['id'] as num?)?.toInt() == friendId) return s;
      }
    }
    return null;
  }

  /// BRIDGE — Listening now → Harmony ("tune in"): from a friend who's playing
  /// right now, jump to the Harmony layer (on mobile) and open the Space you
  /// share, so their space (where Listen Together / the Live Room live) is one
  /// tap from their now-playing row. No shared Space yet → nudge to pin a bond.
  void _tuneInto(int friendId, String name) {
    // They're playing something → ASK to join their song (never push mine).
    final track = NowPlayingPresence.instance.trackFor(friendId);
    if (track != null) {
      final t = (track['title'] ?? '').toString().trim();
      final a = (track['artist'] ?? '').toString().trim();
      askToTuneIn(
        context,
        friendId: friendId,
        name: name,
        avatar: _allFriends.firstWhere(
            (f) => (f['id'] as num?)?.toInt() == friendId,
            orElse: () => const <String, dynamic>{})['avatar_url'] as String?,
        title: a.isNotEmpty ? '$t — $a' : t,
      );
      return;
    }
    _setFriendLayer('harmony');
    final space = _spaceWithFriend(friendId);
    if (space != null) {
      _openSpace(space);
    } else {
      showToast(context, 'Pin a bond with $name to tune in together',
          type: ToastType.info);
    }
  }

  /// BRIDGE — Harmony → Circle ("message"): open the chat with the other person
  /// in a Space, using the existing conversation surface (chat_page untouched).
  /// Prefers the full friend record; falls back to the Space's member snapshot.
  void _messageSpacemate(Map<String, dynamic> space) {
    final other = ((space['members'] as List?) ?? const [])
        .whereType<Map>()
        .firstWhere(
          (m) => (m['id'] as num?)?.toInt() != _myUserId,
          orElse: () => const {},
        );
    final otherId = (other['id'] as num?)?.toInt();
    if (otherId == null) return;
    final full = _allFriends.firstWhere(
      (f) => (f['id'] as num?)?.toInt() == otherId,
      orElse: () => <String, dynamic>{},
    );
    openChat(full.isNotEmpty
        ? full
        : {
            'id': otherId,
            'username': (other['username'] ?? '').toString(),
            'avatar_url': other['avatar_url'],
            'phone': other['phone'],
          });
  }

  /// 🎁 Send a moment (dedication/song/note) to a friend: open their Our Space
  /// to compose it, pinning one first if the bond isn't a Space yet (respecting
  /// the free-tier cap — which routes to the Together paywall).
  Future<void> _sendMomentToFriend(int friendId, String name) async {
    final existing = _spaceWithFriend(friendId);
    if (existing != null) {
      _openSpace(existing);
      return;
    }
    showToast(context, 'Send $name a bond request first to share moments',
        type: ToastType.info);
    _requestBond(friendId, name);
  }

  /// Quick manage menu for a Space (long-press the hero or a chip): open, make
  /// hero, or unpin — so a mistaken/duplicate Space can be removed without
  /// digging into the profile.
  void _showSpaceManageSheet(Map<String, dynamic> space) {
    final scheme = Theme.of(context).colorScheme;
    final title = deriveSpaceName(space, _myUserId);
    final isPrimary = space['is_primary'] == true;
    final id = (space['id'] as num).toInt();
    showAdaptiveSheet<void>(
      context: context,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              margin: const EdgeInsets.only(top: 8, bottom: 6),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: scheme.outlineVariant,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
              child: Row(
                children: [
                  Text(title,
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                          color: scheme.onSurface)),
                ],
              ),
            ),
            ListTile(
              leading:
                  Icon(Icons.chat_bubble_rounded, color: accentInk(scheme)),
              title: const Text('Message'),
              subtitle: const Text('Open your chat with them'),
              onTap: () {
                Navigator.pop(ctx);
                _messageSpacemate(space);
              },
            ),
            ListTile(
              leading: Icon(Icons.open_in_full_rounded, color: accentInk(scheme)),
              title: const Text('Open Space'),
              onTap: () {
                Navigator.pop(ctx);
                _openSpace(space);
              },
            ),
            if (!isPrimary)
              ListTile(
                leading: Icon(Icons.push_pin_rounded, color: accentInk(scheme)),
                title: const Text('Make hero'),
                subtitle: const Text('Show at the top of your list'),
                onTap: () async {
                  Navigator.pop(ctx);
                  final ok = await ApiService().updateSpace(id, isPrimary: true);
                  if (ok != null) _loadSpaces();
                },
              ),
            ListTile(
              leading: Icon(Icons.link_off_rounded, color: scheme.error),
              title: Text('Unpin Space',
                  style: TextStyle(color: scheme.error)),
              subtitle: const Text('Removes this Space — your chats stay'),
              onTap: () {
                Navigator.pop(ctx);
                _confirmUnpinSpace(space);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmUnpinSpace(Map<String, dynamic> space) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Unpin this Space?'),
        content: const Text(
            'The relationship profile and its pinned moments are removed. Your '
            'friendship and chats stay exactly as they are.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Unpin'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final done = await ApiService().deleteSpace((space['id'] as num).toInt());
    if (!mounted) return;
    if (done) {
      _loadSpaces();
      showToast(context, 'Space unpinned', type: ToastType.success);
    } else {
      showToast(context, 'Could not unpin — try again',
          type: ToastType.error);
    }
  }

  /// Ask a friend to pin a bond. The Space is NOT created now — it's born for
  /// both partners only when they accept. Handles the free-tier cap with a
  /// gentle upsell instead of a dead error.
  Future<void> _requestBond(int friendId, String name) async {
    final res = await ApiService().requestBond(memberId: friendId);
    if (!mounted) return;
    if (res == null) {
      showToast(context, 'Could not send the request — try again',
          type: ToastType.error);
      return;
    }
    if (res['error'] == 'together_required') {
      showToast(context,
          (res['detail'] ?? 'Upgrade to Together to pin more Spaces.').toString(),
          type: ToastType.info);
      _openTogether();
      return;
    }
    if (res['error'] != null) {
      // e.g. already sharing / already pending / they invited you first.
      showToast(context,
          (res['detail'] ?? 'Could not send that request.').toString(),
          type: ToastType.info);
      _loadBondRequests();
      return;
    }
    showToast(context, 'Bond request sent — waiting for $name to accept 💞',
        type: ToastType.success);
    _loadBondRequests();
  }

  /// Accept an incoming bond request → the Space is created for both of you.
  Future<void> _acceptBondRequest(Map<String, dynamic> req) async {
    final id = (req['id'] as num?)?.toInt();
    if (id == null) return;
    final res = await ApiService().acceptBondRequest(id);
    if (!mounted) return;
    if (res == null) {
      showToast(context, 'Could not accept — try again', type: ToastType.error);
      return;
    }
    if (res['error'] == 'together_required') {
      showToast(context,
          (res['detail'] ?? 'Upgrade to Together to accept this bond.')
              .toString(),
          type: ToastType.info);
      _openTogether();
      return;
    }
    if (res['error'] != null) {
      showToast(context,
          (res['detail'] ?? 'Could not accept that request.').toString(),
          type: ToastType.info);
      _loadBondRequests();
      return;
    }
    await _loadBondRequests();
    await _loadSpaces();
    if (!mounted) return;
    // Our day: the moment they chose each other, named — then their Space
    // (straight to choosing their song, when they tap that).
    final next = await showOurDay(context,
        partner: ContactNames.instance.displayName(
            of: req['from_user'] is Map ? req['from_user'] as Map : null,
            userId: req['from_user_id'],
            registered: ((req['from_user'] is Map
                        ? (req['from_user'] as Map)['username']
                        : null) ??
                    '')
                .toString()));
    if (!mounted) return;
    // The freshly created Space.
    _openSpace(res, startWithSong: next == 'song');
  }

  /// Politely decline an incoming bond request.
  Future<void> _declineBondRequest(Map<String, dynamic> req) async {
    final id = (req['id'] as num?)?.toInt();
    if (id == null) return;
    await ApiService().declineBondRequest(id);
    if (!mounted) return;
    _loadBondRequests();
  }

  /// A friend row's long-press quick sheet: pin as Our Space, call, or open chat.
  /// Pick a quick status for my circle: Free to talk · Busy · Driving ·
  /// Sleeping (1 h; sleeping 8 h), or clear it.
  void _showQuickStatusSheet() {
    final scheme = Theme.of(context).colorScheme;
    final cur = QuickStatus.instance.mine;
    String left(DateTime until) {
      final m = until.difference(DateTime.now()).inMinutes;
      return m >= 60 ? '${(m / 60).round()} h left' : '$m min left';
    }

    Future<void> pick(BuildContext ctx, String? st) async {
      Navigator.pop(ctx);
      Haptics.selectionClick();
      final ok = await QuickStatus.instance.setMine(st);
      if (!mounted) return;
      showToast(
          context,
          !ok
              ? "Couldn't update your status — try again"
              : st == null
                  ? 'Status cleared'
                  : '${QuickStatus.emoji(st)} ${QuickStatus.label(st)} — '
                      'your circle can see it for '
                      '${st == 'sleeping' ? '8 hours' : 'an hour'}',
          type: ok ? ToastType.success : ToastType.error);
    }

    showAdaptiveSheet<void>(
      context: context,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: scheme.outlineVariant,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text('Let your circle know',
                  style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                      color: scheme.onSurface)),
              const SizedBox(height: 2),
              Text(
                  cur == null
                      ? 'It switches itself off — no need to remember'
                      : 'Now: ${QuickStatus.label(cur.status)} · ${left(cur.until)}',
                  style: TextStyle(
                      fontSize: 12, color: scheme.onSurfaceVariant)),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final st in QuickStatus.kinds)
                    ChoiceChip(
                      selected: cur?.status == st,
                      label: Text(
                          '${QuickStatus.emoji(st)}  ${QuickStatus.label(st)}'),
                      onSelected: (_) => pick(ctx, st),
                    ),
                ],
              ),
              if (cur != null) ...[
                const SizedBox(height: 6),
                TextButton.icon(
                  onPressed: () => pick(ctx, null),
                  icon: const Icon(Icons.close_rounded, size: 18),
                  label: const Text('Clear status'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _toggleOnlineWatch(int fid, String first) async {
    final res = await OnlineWatchList.instance.toggle(fid);
    if (!mounted) return;
    switch (res) {
      case 'watching':
        showToast(context, "We'll tell you when $first is online",
            type: ToastType.success);
      case 'online':
        showToast(context, '$first is online right now', type: ToastType.info);
      case 'stopped':
        showToast(context, 'Okay — not waiting for $first anymore');
      default:
        showToast(context, "Couldn't set that up — try again",
            type: ToastType.error);
    }
  }

  Future<void> _togglePlayWatch(int fid, String first) async {
    final res = await OnlineWatchList.instance.togglePlay(fid);
    if (!mounted) return;
    switch (res) {
      case 'watching':
        showToast(context, "We'll tell you when $first plays music 🎶",
            type: ToastType.success);
      case 'playing':
        showToast(context, '$first is playing right now — tune in 🎧',
            type: ToastType.info);
      case 'stopped':
        showToast(context, "Okay — not waiting for $first's music anymore");
      default:
        showToast(context, "Couldn't set that up — try again",
            type: ToastType.error);
    }
  }

  /// Tapped the "Last seen …" line in their chat: the two one-shot heads-ups,
  /// right where you're wondering when they'll be back.
  void _showAwayWatchSheet(int fid, String name) {
    final scheme = Theme.of(context).colorScheme;
    final first = name.trim().split(RegExp(r'\s+')).first;
    showAdaptiveSheet<void>(
      context: context,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (ctx) => SafeArea(
        child: ListenableBuilder(
          listenable: OnlineWatchList.instance,
          builder: (ctx, _) {
            final online = OnlineWatchList.instance.isWatching(fid);
            final play = OnlineWatchList.instance.isWatchingPlay(fid);
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 8),
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: scheme.outlineVariant,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 6),
                ListTile(
                  leading: Icon(
                      online
                          ? Icons.notifications_off_outlined
                          : Icons.notifications_active_outlined,
                      color: accentInk(scheme)),
                  title: Text(online
                      ? 'Stop waiting for $first'
                      : 'Let me know when $first is online'),
                  subtitle:
                      online ? null : const Text('Just once — then it switches off'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _toggleOnlineWatch(fid, first);
                  },
                ),
                ListTile(
                  leading: Icon(
                      play ? Icons.music_off_rounded : Icons.music_note_rounded,
                      color: accentInk(scheme)),
                  title: Text(play
                      ? "Stop waiting for $first's music"
                      : 'Let me know when $first plays music'),
                  subtitle:
                      play ? null : const Text('Just once, with a Tune in button'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _togglePlayWatch(fid, first);
                  },
                ),
                const SizedBox(height: 8),
              ],
            );
          },
        ),
      ),
    );
  }

  /// Long-press on a friend: what fits RIGHT NOW. Online → one row to chat
  /// or call them; playing → Tune in; Our Space knows if you're already
  /// bonded or a request is waiting; a heads-up already set says so (tap to
  /// cancel). Rebuilds live while open (presence, songs, heads-ups).
  void _showFriendQuickSheet(Map<String, dynamic> f, String name) {
    final scheme = Theme.of(context).colorScheme;
    final fid = int.tryParse(f['id'].toString()) ?? -1;
    final first = name.trim().split(RegExp(r'\s+')).first;
    final mutual = fid > 0 && _isMutual(fid);
    void call() => _showCallChoice(
          friendId: fid,
          name: name,
          avatar: f['avatar_url'] as String?,
          phone: f['phone'] as String?,
        );
    Widget inline(BuildContext ctx, IconData icon, String tip, VoidCallback go) =>
        IconButton.filledTonal(
          tooltip: tip,
          visualDensity: VisualDensity.compact,
          icon: Icon(icon, size: 19),
          onPressed: () {
            Navigator.pop(ctx);
            go();
          },
        );

    _showQuickSheet(
      header: _quickSheetHeader(
        scheme,
        face: InitialsAvatar(
            name: name,
            radius: 22,
            imageUrl: _avatarFull(f['avatar_url'])),
        title: name,
        subtitle: null,
      ),
      actions: (ctx) => [
        rp.Consumer(builder: (_, r, _) {
          final online = mutual && r.watch(presenceProvider).isOnline(fid);
          return ListenableBuilder(
            listenable: Listenable.merge(
                [OnlineWatchList.instance, NowPlayingPresence.instance]),
            builder: (_, _) {
              final track =
                  mutual ? NowPlayingPresence.instance.trackFor(fid) : null;
              final rows = <Widget>[];

              // ── Them, right now ────────────────────────────────────────
              if (online) {
                rows.add(ListTile(
                  leading: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: Colors.green.withValues(alpha: 0.14),
                      shape: BoxShape.circle,
                    ),
                    child: const Center(
                      child: Icon(Icons.circle, size: 13, color: Colors.green),
                    ),
                  ),
                  title: Text('$first is online now'),
                  subtitle: const Text('Say hi, or call'),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    inline(ctx, Icons.chat_bubble_rounded, 'Chat',
                        () => openChat(f)),
                    const SizedBox(width: 6),
                    inline(ctx, Icons.call_rounded, 'Call', call),
                  ]),
                  onTap: () {
                    Navigator.pop(ctx);
                    openChat(f);
                  },
                ));
              } else if (mutual) {
                final on = OnlineWatchList.instance.isWatching(fid);
                rows.add(ListTile(
                  leading: _sheetIcon(scheme, on
                      ? Icons.notifications_off_outlined
                      : Icons.notifications_active_outlined),
                  title: Text(on
                      ? "You'll know when $first is online"
                      : 'Let me know when $first is online'),
                  subtitle: Text(on
                      ? 'Tap to cancel'
                      : 'Just once — then it switches off'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _toggleOnlineWatch(fid, first);
                  },
                ));
              }

              // ── Their music ────────────────────────────────────────────
              if (track != null) {
                final t = (track['title'] ?? '').toString().trim();
                final a = (track['artist'] ?? '').toString().trim();
                rows.add(ListTile(
                  leading: _sheetIcon(scheme, Icons.headphones_rounded),
                  title: Text(t.isEmpty ? '$first is playing music' : 'Playing $t',
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(a.isEmpty ? 'Listen along with $first' : a,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: FilledButton.tonal(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _tuneInto(fid, name);
                    },
                    child: const Text('Tune in'),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    _tuneInto(fid, name);
                  },
                ));
              } else if (mutual) {
                final on = OnlineWatchList.instance.isWatchingPlay(fid);
                rows.add(ListTile(
                  leading: _sheetIcon(scheme,
                      on ? Icons.music_off_rounded : Icons.music_note_rounded),
                  title: Text(on
                      ? "You'll know when $first plays music"
                      : 'Let me know when $first plays music'),
                  subtitle: Text(on
                      ? 'Tap to cancel'
                      : 'Just once, with a Tune in button'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _togglePlayWatch(fid, first);
                  },
                ));
              }

              // Offline (or not mutual): chat, with Call beside it.
              if (!online) {
                rows.add(ListTile(
                  leading: _sheetIcon(scheme, Icons.chat_bubble_rounded),
                  title: const Text('Open chat'),
                  trailing: inline(ctx, Icons.call_rounded, 'Call', call),
                  onTap: () {
                    Navigator.pop(ctx);
                    openChat(f);
                  },
                ));
              }

              // ── Our Space: bonded / they asked / I asked / not yet ──────
              if (mutual) rows.add(_spaceRowFor(ctx, scheme, fid, name, first));

              rows.add(ListTile(
                leading: _sheetIcon(scheme, Icons.card_giftcard_rounded),
                title: const Text('Send a moment'),
                subtitle: const Text('Dedicate a song or a note to them'),
                onTap: () {
                  Navigator.pop(ctx);
                  if (fid > 0) _sendMomentToFriend(fid, name);
                },
              ));
              final pinned = _pinnedChats.contains(_pinKeyOf(f));
              rows.add(ListTile(
                leading: _sheetIcon(scheme,
                    pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded),
                title: Text(pinned ? 'Unpin chat' : 'Pin chat to the top'),
                onTap: () {
                  Navigator.pop(ctx);
                  _togglePinChat(f);
                },
              ));
              return Column(mainAxisSize: MainAxisSize.min, children: rows);
            },
          );
        }),
      ],
    );
  }

  /// The Our Space row, knowing where the two of you stand.
  Widget _spaceRowFor(BuildContext ctx, ColorScheme scheme, int fid,
      String name, String first) {
    final space = _spaceWithFriend(fid);
    if (space != null) {
      return ListTile(
        leading: _sheetIcon(scheme, Icons.favorite_rounded),
        title: const Text('Open Our Space'),
        subtitle: Text('Your space with $first'),
        onTap: () {
          Navigator.pop(ctx);
          _openSpace(space);
        },
      );
    }
    final theirs = _incomingBondRequests.firstWhere(
        (r) => (r['from_user_id'] as num?)?.toInt() == fid,
        orElse: () => const <String, dynamic>{});
    if (theirs.isNotEmpty) {
      return ListTile(
        leading: _sheetIcon(scheme, Icons.favorite_rounded),
        title: Text('$first asked to pin Our Space'),
        subtitle: const Text('Accept to make it yours together'),
        trailing: TextButton(
          onPressed: () {
            Navigator.pop(ctx);
            _declineBondRequest(theirs);
          },
          child: const Text('Not now'),
        ),
        onTap: () {
          Navigator.pop(ctx);
          _acceptBondRequest(theirs);
        },
      );
    }
    final mine = _outgoingBondRequests.firstWhere(
        (r) => (r['to_user_id'] as num?)?.toInt() == fid,
        orElse: () => const <String, dynamic>{});
    if (mine.isNotEmpty) {
      return ListTile(
        leading: _sheetIcon(scheme, Icons.hourglass_top_rounded),
        title: const Text('Bond request sent'),
        subtitle: Text('Waiting for $first to confirm · tap to cancel'),
        onTap: () {
          Navigator.pop(ctx);
          _cancelBondRequest(mine, first);
        },
      );
    }
    return ListTile(
      leading: _sheetIcon(scheme, Icons.favorite_rounded),
      title: const Text('Pin as Our Space'),
      subtitle: const Text('Send a bond request — they confirm to pin'),
      onTap: () {
        Navigator.pop(ctx);
        _requestBond(fid, name);
      },
    );
  }

  /// Withdraw the bond request I sent.
  Future<void> _cancelBondRequest(Map<String, dynamic> req, String first) async {
    final id = (req['id'] as num?)?.toInt();
    if (id == null) return;
    final ok = await ApiService().cancelBondRequest(id);
    if (!mounted) return;
    showToast(
        context,
        ok
            ? 'Request withdrawn — $first won’t see it anymore'
            : 'Couldn’t withdraw it — try again',
        type: ok ? ToastType.info : ToastType.error);
    _loadBondRequests();
  }

  // ── Quick sheets (long-press on a friend's / a group's row) ─────────────
  // One look for both: a header with their face, then actions with the
  // accent icon in a soft chip; capped in width so it never stretches
  // across a wide desktop window.

  Widget _sheetIcon(ColorScheme scheme, IconData icon) => Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: scheme.primary.withValues(alpha: 0.12),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 19, color: accentInk(scheme)),
      );

  Widget _quickSheetHeader(ColorScheme scheme,
      {required Widget face, required String title, String? subtitle}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
      child: Row(children: [
        SizedBox(width: 44, height: 44, child: Center(child: face)),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: scheme.onSurface)),
              if (subtitle != null && subtitle.isNotEmpty)
                Text(subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12.5, color: scheme.onSurfaceVariant)),
            ],
          ),
        ),
      ]),
    );
  }

  void _showQuickSheet({
    required Widget header,
    required List<Widget> Function(BuildContext ctx) actions,
  }) {
    final scheme = Theme.of(context).colorScheme;
    showAdaptiveSheet<void>(
      context: context,
      backgroundColor: scheme.surface,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 560),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: scheme.outlineVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 12),
              header,
              Divider(
                  height: 1,
                  indent: 20,
                  endIndent: 20,
                  color: scheme.outlineVariant.withAlpha(70)),
              const SizedBox(height: 4),
              ...actions(ctx),
              const SizedBox(height: 10),
            ],
          ),
        ),
      ),
    );
  }
}
