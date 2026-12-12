part of '../home_page.dart';

// Split out of home_page.dart (pure code-movement, no behaviour change):
// header overflow menu (grouped submenus). A private extension on HomePageState — a library `part`, so it
// shares the file's imports and reaches every private field/method. None
// of these methods call setState directly, so the extension stays clear of
// @protected members.

extension _HomeMenu on HomePageState {
  // One row of the header overflow menu (icon + label).
  // ── Overflow menu (grouped genie menu with inline submenus) ──────────────

  /// The header overflow menu, grouped by intent so it scales as features grow:
  /// Aluta Together (monetization, top level for visibility), Groups, then the
  /// Friends / Devices / Tools / Account parent submenus, and Sign out. Actions
  /// live with their kin (both "add a friend" flows under Friends; profile +
  /// appearance + legal under Account) rather than piling into one tall list.
  /// On desktop, Tools' only applicable action is Identify song, so it surfaces
  /// at the top level instead of sitting alone in a one-item submenu.
  Widget _buildOverflowMenu(
      BuildContext context, ThemeProvider themeProvider, ColorScheme scheme) {
    final bool mobile = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    // Genie menu (widgets/genie_menu.dart): grows out of the ⋮ button and
    // folds back into it; submenus open inline with the same motion.
    return GenieMenuButton(
      // A newer Aluta waiting → a small dot on ⋮ until it's installed, so
      // a missed "is ready" toast is never the only sign (⋮ → Update to …).
      icon: ValueListenableBuilder<Map<String, dynamic>?>(
        valueListenable: AppUpdater.instance.available,
        builder: (_, rel, child) => rel == null
            ? child!
            : Stack(clipBehavior: Clip.none, children: [
                child!,
                Positioned(
                  right: -1,
                  top: -1,
                  child: Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      color: scheme.primary,
                      shape: BoxShape.circle,
                      border: Border.all(
                          color: scheme.surfaceContainerHighest, width: 1.5),
                    ),
                  ),
                ),
              ]),
        // In the Wallet Diary (phones): its due payments count rides on ⋮,
        // as it did on the diary's own ⋮.
        child: ListenableBuilder(
          listenable: Listenable.merge(
              [myWalletBarHook.due, myWalletBarHook.diaryInFront]),
          builder: (context, icon) {
            final n = _walletBar && myWalletBarHook.ready
                ? myWalletBarHook.due.value
                : 0;
            if (n <= 0) return icon!;
            return Stack(clipBehavior: Clip.none, children: [
              icon!,
              Positioned(
                right: -6,
                top: -5,
                child: Container(
                  constraints:
                      const BoxConstraints(minWidth: 15, minHeight: 15),
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(99),
                    border: Border.all(
                        color: scheme.surfaceContainerHighest, width: 1.5),
                  ),
                  child: Text(n > 9 ? '9+' : '$n',
                      style: TextStyle(
                          color: scheme.onPrimary,
                          fontSize: 9,
                          fontWeight: FontWeight.w800)),
                ),
              ),
            ]);
          },
          child: Icon(Icons.more_vert_rounded, color: scheme.onSurface),
        ),
      ),
      tooltip: 'Menu',
      width: 252,
      entries: () => _walletMenuOr([
        GenieMenuEntry(
          icon: Icons.groups_rounded,
          label: 'Groups',
          onTap: () async {
            final conv = await showAppPopup<Map<String, dynamic>>(
                context, const GroupsScreen(),
                avatarFlight: true);
            if (conv != null && mounted) openGroupInPanel(conv);
          },
        ),
        // Friends — the two "grow your circle" actions together.
        GenieMenuEntry(
          icon: Icons.group_add_rounded,
          label: 'Friends',
          children: [
            // Who's online now (the count sits on Circle; the names live here).
            () {
              // Offline, the list would be stale (like Circle's count).
              final online = _serverReachable
                  ? ref.read(presenceProvider).onlineIds
                  : const <int>{};
              final people = [
                for (final f in _allFriends)
                  if (online.contains((f['id'] as num?)?.toInt())) f,
              ];
              const green = Color(0xFF2FA84F);
              final dot = Container(
                width: 8,
                height: 8,
                decoration:
                    const BoxDecoration(color: green, shape: BoxShape.circle),
              );
              return GenieMenuEntry(
                icon: Icons.wifi_tethering_rounded,
                label: people.isEmpty
                    ? "Who's online"
                    : "Who's online · ${people.length}",
                children: people.isEmpty
                    ? [
                        GenieMenuEntry(
                            label: _serverReachable
                                ? 'Nobody right now'
                                : "You're offline",
                            enabled: false),
                      ]
                    : [
                        for (final f in people.take(15))
                          GenieMenuEntry(
                            icon: Icons.person_rounded,
                            label: _contactDisplayName(f['phone']?.toString(),
                                f['username'] as String? ?? ''),
                            trailing: dot,
                            onTap: () => openChat(f),
                          ),
                      ],
              );
            }(),
            const GenieMenuEntry.divider(),
            GenieMenuEntry(
                icon: Icons.contacts_rounded,
                label: 'Find friends',
                onTap: () => _findFriendsFromContacts()),
            GenieMenuEntry(
                icon: Icons.person_add_alt_1_rounded,
                label: 'Add friend',
                onTap: () => _showAddFriend()),
          ],
        ),
        // Devices — QR linking + the linked-devices manager.
        GenieMenuEntry(
          icon: Icons.devices_rounded,
          label: 'Devices',
          children: [
            if (mobile)
              GenieMenuEntry(
                icon: Icons.laptop_chromebook_rounded,
                label: 'Link a computer',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => const DeviceLinkScanScreen()),
                ),
              ),
            GenieMenuEntry(
              icon: Icons.devices_other_rounded,
              label: 'Linked devices',
              onTap: () => showAppPopup(context, const LinkedDevicesScreen(),
                    avatarFlight: true),
            ),
          ],
        ),
        // Tools — a small submenu on mobile; on desktop Identify song sits at
        // the top level (Call reliability is mobile-only).
        if (mobile)
          GenieMenuEntry(
            icon: Icons.tune_rounded,
            label: 'Tools',
            children: [
              GenieMenuEntry(
                  icon: Icons.hearing_rounded,
                  label: 'Identify song',
                  onTap: () => showSongIdentifier(context)),
              GenieMenuEntry(
                icon: Icons.phonelink_ring_rounded,
                label: 'Call reliability',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => const CallReliabilityScreen()),
                ),
              ),
            ],
          )
        else
          GenieMenuEntry(
              icon: Icons.hearing_rounded,
              label: 'Identify song',
              onTap: () => showSongIdentifier(context)),
        // Account — profile, personalization, backup and legal together.
        GenieMenuEntry(
          icon: Icons.account_circle_outlined,
          label: 'Account',
          // Not on Together yet: a quiet ✨ says the plans live in here
          // (the real invitation comes where a limit is felt).
          trailing: _isTogether
              ? null
              : Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Icon(Icons.auto_awesome_rounded,
                      size: 14, color: accentInk(scheme)),
                ),
          children: [
            // Yours: your plan, your status, your money, your music.
            GenieMenuEntry(
              icon: _isTogether
                  ? Icons.workspace_premium_rounded
                  : Icons.favorite_border_rounded,
              label: _isTogether ? 'My plan ✓' : 'Ozily plans ✨',
              onTap: _openTogether,
            ),
            // Quick status — "Free to talk" / Busy / Driving / Sleeping, ends itself.
            GenieMenuEntry(
              icon: Icons.circle_notifications_rounded,
              label: switch (QuickStatus.instance.mine) {
                null => 'Set a status',
                final m => '${QuickStatus.emoji(m.status)} '
                    '${QuickStatus.label(m.status)}',
              },
              onTap: _showQuickStatusSheet,
            ),
            // 💰 My Wallet Diary — the fourth layer (Harmony · Circle · Glow ·
            // Wallet Diary): your own money diary, private to this account.
            GenieMenuEntry(
              icon: Icons.account_balance_wallet_rounded,
              label: 'My Wallet Diary',
              onTap: _openMyPochi,
            ),
            // Your listening, any day (not only the Sunday recap).
            GenieMenuEntry(
              icon: Icons.insights_rounded,
              label: 'My week in music',
              onTap: _openWeekInMusic,
            ),
            const GenieMenuEntry.divider(),
            GenieMenuEntry(
              icon: Icons.person_rounded,
              label: 'Profile',
              onTap: () async {
                await showAppPopup(context, const ProfileScreen(),
                    avatarFlight: true);
                if (mounted) _loadUserData();
              },
            ),
            GenieMenuEntry(
                icon: Icons.palette_outlined,
                label: 'Appearance',
                onTap: () =>
                    showAppPopup(context, const AppearanceScreen(),
                    avatarFlight: true)),
            GenieMenuEntry(
                icon: Icons.auto_awesome_rounded,
                label: 'Moments & nudges',
                onTap: () =>
                    showAppPopup(context, const MomentsSettingsScreen(),
                    avatarFlight: true)),
            GenieMenuEntry(
                icon: Icons.lock_outline_rounded,
                label: 'Backup & restore',
                onTap: () => showAppPopup(context, const BackupScreen(),
                    avatarFlight: true)),
            GenieMenuEntry(
                icon: Icons.shield_outlined,
                label: 'Legal & About',
                onTap: () => showLegalMenu(context)),
            if (kIsWeb)
              GenieMenuEntry(
                  icon: Icons.system_update_rounded,
                  label: 'Check for updates',
                  onTap: () =>
                      AppUpdater.instance.checkWeb(context, manual: true)),
            if (AppUpdater.instance.supported)
              GenieMenuEntry(
                  icon: Icons.system_update_rounded,
                  label: AppUpdater.instance.available.value == null
                      ? 'Check for updates'
                      : 'Update to ${AppUpdater.instance.available.value!['version']} ✨',
                  onTap: () =>
                      AppUpdater.instance.check(context, manual: true)),
          ],
        ),
        // Its own top-level entry, so sharing a view is always one tap away.
        GenieMenuEntry(
            icon: Icons.rate_review_rounded,
            label: 'Help & feedback',
            onTap: () => showAppPopup(context, const FeedbackScreen(),
                    avatarFlight: true)),
        const GenieMenuEntry.divider(),
        GenieMenuEntry(
            icon: Icons.logout_rounded,
            label: 'Sign out',
            onTap: _logout,
            destructive: true),
      ]),
    );
  }

  /// While the Wallet Diary is open on a phone, ⋮ is ITS menu (it hides its
  /// own row of 🔍 ⋮ — pochi/bar_hook.dart), with Ozily's menu one tap in.
  List<GenieMenuEntry> _walletMenuOr(List<GenieMenuEntry> ozily) {
    if (!_walletBar || !myWalletBarHook.ready) return _sectionMenuOr(ozily);
    final wallet = myWalletBarHook.items().map(_fromPochiItem).toList();
    if (wallet.isEmpty) return ozily;
    return [
      ...wallet,
      const GenieMenuEntry.divider(),
      GenieMenuEntry(
          icon: Icons.apps_rounded, label: 'Ozily menu', children: ozily),
    ];
  }

  /// Phones, on a section's list: ⋮ starts with two or three of that
  /// section's own things, with the usual menu one tap in ("Ozily menu").
  /// (In a chat, or on a computer, ⋮ is the usual menu.)
  List<GenieMenuEntry> _sectionMenuOr(List<GenieMenuEntry> ozily) {
    if (!_phoneHeader || _activeFriendId != null || _activeGroup != null) {
      return ozily;
    }
    final primary = _primarySpace;
    final own = <GenieMenuEntry>[
      if (_friendLayer == 'harmony') ...[
        if (primary != null)
          GenieMenuEntry(
              icon: Icons.favorite_rounded,
              label: 'Open Our Space',
              onTap: () => _openSpace(primary)),
        GenieMenuEntry(
            icon: Icons.edit_note_rounded,
            label: 'Set a status',
            onTap: _showQuickStatusSheet),
        GenieMenuEntry(
            icon: Icons.auto_graph_rounded,
            label: 'My week in music',
            onTap: _openWeekInMusic),
      ],
      if (_friendLayer == 'circle') ...[
        GenieMenuEntry(
            icon: Icons.person_add_alt_1_rounded,
            label: 'Add a friend',
            onTap: _showAddFriend),
        GenieMenuEntry(
            icon: Icons.groups_rounded,
            label: 'Groups',
            onTap: () async {
              final conv = await showAppPopup<Map<String, dynamic>>(
                  context, const GroupsScreen(),
                  avatarFlight: true);
              if (conv != null && mounted) openGroupInPanel(conv);
            }),
        GenieMenuEntry(
            icon: Icons.contacts_rounded,
            label: 'Find friends in my contacts',
            onTap: () => _findFriendsFromContacts()),
      ],
      if (_friendLayer == 'glow') ...[
        GenieMenuEntry(
            icon: Icons.edit_note_rounded,
            label: 'Set a status',
            onTap: _showQuickStatusSheet),
        GenieMenuEntry(
            icon: Icons.auto_graph_rounded,
            label: 'My week in music',
            onTap: _openWeekInMusic),
      ],
    ];
    if (own.isEmpty) return ozily;
    return [
      ...own,
      const GenieMenuEntry.divider(),
      GenieMenuEntry(
          icon: Icons.apps_rounded, label: 'Ozily menu', children: ozily),
    ];
  }

  GenieMenuEntry _fromPochiItem(pochi.PointerMenuItem i) {
    if (i.isDivider) return const GenieMenuEntry.divider();
    final kids = i.children;
    return GenieMenuEntry(
      icon: i.icon,
      label: i.label,
      onTap: i.onTap,
      destructive: i.danger,
      trailing: i.checked
          ? Icon(Icons.check_rounded,
              size: 18, color: Theme.of(context).colorScheme.primary)
          : null,
      children: kids == null || kids.isEmpty
          ? null
          : kids.map(_fromPochiItem).toList(),
    );
  }

  /// My Wallet Diary: the user's own money diary (Coin Diary inside Aluta),
  /// the fourth layer beside Harmony, Circle and Glow. Saved under this
  /// account only (`aluta_pochi_<id>`), carried by Aluta's encrypted
  /// backups, and protected by Aluta's own lock.
  void _openMyPochi() {
    if (_myUserId == null) return;
    _openLayerFresh('pochi');
  }

  /// The Wallet Diary layer's page (one host per account), behind the
  /// wallet lock (fingerprint / PIN, like Our Space). [preview] is the page
  /// drawn under a swiping finger: it shows the lock but doesn't ask yet.
  Widget _pochiLayer({bool preview = false}) {
    final uid = _myUserId;
    if (uid == null) return const SizedBox.shrink();
    final accent = Theme.of(context).colorScheme.primary.toARGB32();
    return WalletGate(
      key: ValueKey('pochi-gate-$uid'),
      prompt: !preview,
      onBack: () => _setFriendLayer('circle'),
      // Only while the Wallet Diary is the section in view; Cancel goes back
      // to the section you came from.
      askWhile: () => mounted && _friendLayer == 'pochi',
      onCancel: () {
        if (mounted && _friendLayer == 'pochi') {
          _setFriendLayer(_beforePochi == 'pochi' ? 'circle' : _beforePochi);
        }
      },
      // The Wallet Diary sizes itself by the space it's given, not the
      // whole window: in a computer's chat engine (the player beside it)
      // it shows its menu column beside the page once there's room, and
      // the ☰ drawer when there isn't.
      child: LayoutBuilder(
        builder: (context, box) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
              size: Size(box.maxWidth, box.maxHeight)),
          child: pochi.PochiPage(
            key: ValueKey('pochi-$uid'),
            host: myWalletHost(uid,
                accent: accent, onExit: () => _setFriendLayer('circle')),
          ),
        ),
      ),
    );
  }

}
