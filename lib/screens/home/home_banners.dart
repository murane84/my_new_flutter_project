part of '../home_page.dart';

// Split out of home_page.dart (pure code-movement, no behaviour change):
// live chip + live capsules in the header (Listen Together, minimised calls). A private extension on HomePageState — a library `part`, so it
// shares the file's imports and reaches every private field/method. None
// of these methods call setState directly, so the extension stays clear of
// @protected members.

extension _HomeBanners on HomePageState {
  // ── Live moments inside the header ─────────────────────────────────────────
  // A Listen Together session, a minimised group call or a minimised 1:1
  // call shows as a small capsule in the header row (no full-width bar
  // pushing everything down). Tap → back into it; press and hold → Leave /
  // End. Music and a call at once: both capsules, side by side.

  Widget _liveCapsules(BuildContext context) {
    return rp.Consumer(builder: (context, ref, _) {
      final session = ref.watch(liveSessionProvider);
      ref.watch(groupCallProvider);
      ref.watch(callProvider);
      // A 1:1 call that ended while minimised: its screen isn't mounted to
      // reset CallService, so do it here (or "ended" would linger).
      ref.listen<CallSnapshot>(callProvider, (prev, next) {
        if (next.state == CallState.ended && !_callScreenOpen) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            CallService.instance.reset();
          });
        }
      });
      final scheme = Theme.of(context).colorScheme;
      final group = GroupCallService.instance;
      final dm = CallService.instance;
      final showGroup = group.isActive && !_groupCallScreenOpen;
      final showDm = dm.isActive && !_callScreenOpen;
      final both = session.active && (showGroup || showDm);
      final peer =
          session.peer.trim().isEmpty ? 'your circle' : session.peer.trim();
      // Call green that stays readable on a dark header too.
      final isDark = scheme.brightness == Brightness.dark;
      final callInk =
          isDark ? const Color(0xFF5BD68A) : const Color(0xFF1A7A43);
      final caps = <Widget>[
        if (session.active)
          _capsule(
            context,
            bg: scheme.primary.withAlpha(34),
            fg: accentInk(scheme),
            rim: scheme.primary.withAlpha(120),
            lead: SizedBox(
              width: 16,
              height: 14,
              child: PlayingBars(color: accentInk(scheme), scale: 0.55),
            ),
            text: both
                ? peer
                : session.asHost
                    ? 'Streaming to $peer'
                    : 'with $peer',
            tip: session.asHost
                ? 'Live · streaming to $peer\n'
                    'Tap to open · hold to end'
                : 'Live · listening with $peer\n'
                    'Tap to open · hold to leave',
            onTap: _reopenLiveSession,
            onHold: () => _confirmLeave(context,
                session.asHost ? 'End the session?' : 'Leave the session?',
                session.asHost ? 'End' : 'Leave',
                _endLiveSession),
          ),
        if (showGroup)
          _CallTicker(builder: () {
            final t = group.title.isEmpty ? 'Group call' : group.title;
            final e = group.elapsedLabel;
            return _capsule(
              context,
              bg: const Color(0xFF1F8B4C).withAlpha(40),
              fg: callInk,
              rim: const Color(0xFF1F8B4C).withAlpha(140),
              lead: Icon(Icons.call_rounded, size: 14, color: callInk),
              text: both ? (e.isEmpty ? 'Call' : e) : (e.isEmpty ? t : '$e · $t'),
              tip: 'Ongoing call · $t\nTap to return · hold to leave',
              onTap: _openGroupCallScreen,
              onHold: () => _confirmLeave(context, 'Leave the call?', 'Leave',
                  () => GroupCallService.instance.leave()),
            );
          }),
        if (showDm)
          _CallTicker(builder: () {
            final n = dm.peerName.isEmpty ? 'Ozily call' : dm.peerName;
            final e = dm.elapsedLabel;
            return _capsule(
              context,
              bg: const Color(0xFF1F8B4C).withAlpha(40),
              fg: callInk,
              rim: const Color(0xFF1F8B4C).withAlpha(140),
              lead: Icon(Icons.call_rounded, size: 14, color: callInk),
              text: both ? (e.isEmpty ? 'Call' : e) : (e.isEmpty ? n : '$e · $n'),
              tip: 'Ongoing call · $n\nTap to return · hold to end',
              onTap: _openCallScreen,
              onHold: () => _confirmLeave(context, 'End the call?', 'End',
                  () => CallService.instance.hangUp()),
            );
          }),
      ];
      if (caps.isEmpty) return const SizedBox.shrink();
      return Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < caps.length; i++) ...[
          if (i > 0) const SizedBox(width: 6),
          Flexible(child: caps[i]),
        ],
      ]);
    });
  }

  Widget _capsule(BuildContext context,
      {required Color bg,
      required Color fg,
      required Color rim,
      required Widget lead,
      required String text,
      required String tip,
      required VoidCallback onTap,
      required VoidCallback onHold}) {
    return Tooltip(
      message: tip,
      waitDuration: const Duration(milliseconds: 600),
      child: Material(
        color: bg,
        shape: StadiumBorder(side: BorderSide(color: rim)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: onHold,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(9, 5, 7, 5),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              lead,
              const SizedBox(width: 6),
              Flexible(
                child: Text(text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: fg, fontSize: 12, fontWeight: FontWeight.w700)),
              ),
              Icon(Icons.chevron_right_rounded, size: 16, color: fg),
            ]),
          ),
        ),
      ),
    );
  }

  Future<void> _confirmLeave(BuildContext context, String question,
      String action, VoidCallback run) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(question),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(c, true), child: Text(action)),
        ],
      ),
    );
    if (ok == true) run();
  }

  Widget _liveChip(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final session = ref.read(liveSessionProvider);
    final peer = session.peer;
    final asHost = session.asHost;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: scheme.primary.withAlpha(30),
        borderRadius: BorderRadius.circular(Radii.xl),
        border: Border.all(color: scheme.primary.withAlpha(120)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Pulsing dot connotes a live stream.
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: scheme.primary,
              boxShadow: [
                BoxShadow(
                    color: scheme.primary.withAlpha(160),
                    blurRadius: Depth.sm,
                    spreadRadius: 1),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              asHost ? 'Streaming to $peer' : 'Listening with $peer',
              style: TextStyle(
                color: accentInk(scheme),
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
