import 'package:coin_core/coin_core.dart' show ParsedMessage, SmsKind, formatCents;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pochi/pochi.dart' as pochi;

import '../e2ee/seal_ingress.dart';
import '../services/contact_names.dart';
import '../services/my_wallet_host.dart';
import '../services/our_wallet_service.dart';
import '../services/receipt_reader.dart';
import '../services/wallet_forward.dart';
import '../services/wallet_lock.dart';
import '../services/wallet_outbox.dart';
import '../utils/one_at_a_time.dart';
import '../utils/adaptive_sheet.dart';
import '../utils/popup_shell.dart';
import '../utils/radii.dart';
import '../utils/readable.dart';
import '../utils/toast_helper.dart';
import 'stories/camera_capture.dart' show capturePhoto;
import '../widgets/avatar_flight.dart';
import '../widgets/genie_menu.dart';
import 'wallet_report_sheet.dart';
import '../widgets/ozily_refresh.dart';

/// A shared-wallet entry filled in from a receipt or a money message (sent
/// in a chat or pinned in Our Space): the person checks it and saves.
class WalletEntryPrefill {
  final WalletPurpose purpose;
  final int amountCents;
  final String note;
  final DateTime? at;

  /// Who paid / was paid, and the transaction reference, as on the receipt
  /// (to pick the member, and to notice a receipt already recorded).
  final String who;
  final String ref;
  const WalletEntryPrefill(
      {required this.purpose,
      required this.amountCents,
      this.note = '',
      this.at,
      this.who = '',
      this.ref = ''});

  /// Money received is a contribution to the pot; money paid out, an expense.
  factory WalletEntryPrefill.fromParsed(ParsedMessage p) {
    // A receipt from a business whose receipt this person corrected in
    // My Wallet Diary: read its amount from the line they showed.
    p = pochi.store.applyReceiptLessons(p);
    final income = p.kind == SmsKind.income;
    final who = (p.counterparty ?? p.fromName ?? '').trim();
    final note = [
      if (who.isNotEmpty) income ? 'From $who' : 'To $who',
      if ((p.note ?? '').trim().isNotEmpty) p.note!.trim(),
      if ((p.ref ?? '').trim().isNotEmpty) 'Ref ${p.ref!.trim()}',
    ].join(' · ');
    return WalletEntryPrefill(
      purpose: income ? WalletPurpose.contribution : WalletPurpose.expense,
      amountCents: p.amountCents ?? 0,
      note: note.length > 200 ? note.substring(0, 200) : note,
      at: p.occurredAt,
      who: who,
      ref: (p.ref ?? '').trim(),
    );
  }
}

/// Our Space's Our Wallet Diary as its own page (e.g. a receipt pinned as a
/// moment, added to it).
Future<void> openSpaceWallet(BuildContext context, int spaceId,
        {List<int>? spaceMembers, WalletEntryPrefill? prefill}) =>
    showAppPopup(
      context,
      AppPopupShell(
        title: 'Our Wallet Diary',
        icon: Icons.account_balance_wallet_rounded,
        edgeToEdge: true,
        // Wide screens get two columns (totals | entries), not a phone strip.
        desktopMaxWidth: 1240,
        builder: (context, isWide) => OurWalletView(
          kind: 'space',
          ref: spaceId,
          spaceMembers: spaceMembers,
          prefill: prefill,
        ),
      ),
    );

/// The wallet I share with a friend, from our chat's menu: for a bonded
/// partner it is our Our Space wallet; otherwise it starts when we both agree.
/// Asks for the wallet lock first (from inside Our Space it isn't asked).
Future<void> openPairWallet(BuildContext context, int friendId,
    {String? name, WalletEntryPrefill? prefill, int? focusEntry, Widget? face}) async {
  if (!await WalletLock.instance.ensureUnlocked(context, 'Open Our Wallet Diary')) {
    return;
  }
  if (!context.mounted) return;
  await showAppPopup(
    context,
    AppPopupShell(
      title: 'Our Wallet Diary',
      icon: Icons.account_balance_wallet_rounded,
      edgeToEdge: true,
      // Wide screens get two columns (totals | entries), not a phone strip.
      desktopMaxWidth: 1240,
      lead: _flyingLead(face),
      subtitle: _flyingName(face, name),
      builder: (context, isWide) => WalletGate(
        reason: 'Open Our Wallet Diary',
        // Locked again while open: "Not now" or a cancelled check closes it.
        onBack: () => Navigator.of(context).maybePop(),
        onCancel: () => Navigator.of(context).maybePop(),
        child: OurWalletView(
          kind: 'pair',
          ref: friendId,
          placeTitle: name,
          prefill: prefill,
          focusEntry: focusEntry,
        ),
      ),
    ),
  );
}

/// A group's Our Wallet Diary as its own page (from the group's ☰ menu or a
/// notification). Our Space shows [OurWalletView] inside its section panel.
Future<void> openGroupWallet(BuildContext context, int cid,
    {String? groupTitle, WalletEntryPrefill? prefill, int? focusEntry, Widget? face}) async {
  if (!await WalletLock.instance.ensureUnlocked(context, 'Open Our Wallet Diary')) {
    return;
  }
  if (!context.mounted) return;
  await showAppPopup(
    context,
    AppPopupShell(
      title: 'Our Wallet Diary',
      icon: Icons.account_balance_wallet_rounded,
      edgeToEdge: true,
      // Wide screens get two columns (totals | entries), not a phone strip.
      desktopMaxWidth: 1240,
      lead: _flyingLead(face),
      subtitle: _flyingName(face, groupTitle),
      builder: (context, isWide) => WalletGate(
        reason: 'Open Our Wallet Diary',
        // Locked again while open: "Not now" or a cancelled check closes it.
        onBack: () => Navigator.of(context).maybePop(),
        onCancel: () => Navigator.of(context).maybePop(),
        child: OurWalletView(
          kind: 'group',
          ref: cid,
          placeTitle: groupTitle,
          prefill: prefill,
          focusEntry: focusEntry,
        ),
      ),
    ),
  );
}

/// Opened from a chat: its header photo glides into the Diary's title, and
/// back home when it closes (null otherwise: the usual icon).
Widget? _flyingLead(Widget? face) {
  final from = PanelFlight.headerFace;
  if (face == null || from == null) return null;
  return AvatarFlight(
      start: from, child: SizedBox(width: 34, height: 34, child: face));
}

/// …and the chat's name under the title, the same way.
Widget? _flyingName(Widget? face, String? name) {
  final from = PanelFlight.headerName;
  if (face == null || name == null || name.isEmpty) return null;
  return Builder(builder: (context) {
    final text = Text(name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
            fontSize: 12.5,
            color: Theme.of(context).colorScheme.onSurfaceVariant));
    return from == null ? text : AvatarFlight(start: from, child: text);
  });
}

/// Our Wallet Diary for one group or Our Space bond: the state (off, out,
/// asking, in), the totals, what waits for me, and the entries. Kept apart
/// from chat; opening it here opens it for nobody else.
class OurWalletView extends StatefulWidget {
  final String kind; // group | space | pair
  final int ref; // conversation id | my Space id | friend id
  final String? placeTitle; // the group's name (already opened), for the header
  /// Our Space: me + partner, so an entry can be sealed before the Space's
  /// key is loaded here.
  final List<int>? spaceMembers;
  /// False inside a panel that scrolls already (Our Space's section).
  final bool scrollable;
  final Color? accent;

  /// Opens the entry sheet with this filled in once the wallet is loaded
  /// (a receipt or money message forwarded here).
  final WalletEntryPrefill? prefill;

  /// Land on this entry once loaded (an entry saved while offline went out:
  /// "check it, correct it or report it").
  final int? focusEntry;

  const OurWalletView({
    this.prefill,
    this.focusEntry,
    super.key,
    required this.kind,
    required this.ref,
    this.placeTitle,
    this.spaceMembers,
    this.scrollable = true,
    this.accent,
  });

  @override
  State<OurWalletView> createState() => _OurWalletViewState();
}

class _OurWalletViewState extends State<OurWalletView> {
  Map<String, dynamic>? _state;
  List<WalletEntry> _entries = const [];
  WalletTotals _totals = WalletTotals();
  int? _me;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  // Which entries show: all | in | out | wait (waiting for a ✓).
  String _filter = 'all';
  // Showing this device's last copy (no internet): when it was saved.
  DateTime? _offlineCopy;

  bool get _group => widget.kind == 'group';
  bool get _pair => widget.kind == 'pair';
  bool get _bonded => _state?['bonded'] == true;
  int? get _other => (_state?['other'] as num?)?.toInt();
  bool get _enabled => _state?['enabled'] == true;
  bool get _amIn => _state?['am_in'] == true;
  bool get _isAdmin => _state?['is_admin'] == true;

  @override
  void initState() {
    super.initState();
    ourWalletEvents.addListener(_onEvent);
    pochi.store.addListener(_onMyWallet);
    WalletOutbox.items.addListener(_onOutbox);
  }

  void _onOutbox() {
    if (mounted) setState(() {});
  }

  bool _started = false;
  bool _hidden = false;
  // Until this account's 👁 is known, amounts stay hidden (never a flash of
  // real figures for someone who hides them).
  bool _hideKnown = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final accent = Theme.of(context).colorScheme.primary.toARGB32();
    SealIngress.myUid().then((u) async {
      if (u == null) {
        if (mounted) setState(() => _hideKnown = true);
        return;
      }
      // The same money format and 👁 switch as My Wallet Diary: load this
      // account's (without disturbing an open Wallet Diary layer).
      try {
        await ensureMyWalletLoaded(u, accent);
      } catch (_) {}
      if (mounted) {
        setState(() {
          _me = u;
          _hidden = pochi.store.hideAmounts;
          _hideKnown = true;
        });
        _mirrorDebts();
      }
    });
    _load();
  }

  @override
  void dispose() {
    ourWalletEvents.removeListener(_onEvent);
    pochi.store.removeListener(_onMyWallet);
    WalletOutbox.items.removeListener(_onOutbox);
    super.dispose();
  }

  void _onMyWallet() {
    if (mounted && _hideKnown && pochi.store.hideAmounts != _hidden) {
      setState(() => _hidden = pochi.store.hideAmounts);
    }
  }

  /// An amount as My Wallet Diary writes it ("585,000", "+5,000"), hidden
  /// with its 👁.
  String _money(int cents, {bool sign = false}) =>
      _hidden || !_hideKnown ? pochi.hiddenAmount : pochi.money(cents, sign: sign);

  void _onEvent() {
    final e = ourWalletEvents.value;
    if (e == null || !mounted) return;
    // Someone I invited just updated (or any change worth a fresh look).
    if (e['refresh_all'] == true) {
      _eventLoad(() => _load(quiet: true));
      return;
    }
    // The same wallet can be open from Our Space and from the chat: match it
    // by its id too.
    final sameWallet = _state?['wallet_id'] != null &&
        '${e['wallet_id']}' == '${_state?['wallet_id']}';
    if (sameWallet ||
        (e['kind'] == widget.kind && '${e['ref']}' == '${widget.ref}')) {
      _eventLoad(() => _load(quiet: true));
    }
  }

  // A burst of live updates (several entries, ✓s) shares one reload.
  final OneAtATime _eventLoad = OneAtATime();

  // Several updates close together each reload; only the newest answer is
  // shown (an older, slower one never paints over it).
  int _loadSeq = 0;

  Future<void> _load({bool quiet = false}) async {
    final seq = ++_loadSeq;
    if (!quiet && !_loading) setState(() => _loading = true);
    try {
      final s = await OurWalletService.state(widget.kind, widget.ref);
      var entries = const <WalletEntry>[];
      if (s['am_in'] == true) {
        entries = await OurWalletService.entries(widget.kind, widget.ref);
      }
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _state = s;
        _entries = entries;
        _totals = WalletTotals.of(entries);
        _error = null;
        _offlineCopy = null;
        _loading = false;
      });
      _mirrorDebts();
      _offerPrefill();
      _landOnFocus();
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      // No internet: this device's last copy. New entries still save here
      // and go out by themselves when it's back.
      if (OurWalletService.isOffline(e)) {
        final c = await OurWalletService.cached(widget.kind, widget.ref);
        if (!mounted || seq != _loadSeq) return;
        if (c != null) {
          setState(() {
            _state = c.state;
            _entries = c.entries;
            _totals = WalletTotals.of(c.entries);
            _error = null;
            _offlineCopy = c.at;
            _loading = false;
          });
          _offerPrefill();
          return;
        }
      }
      setState(() {
        _error = e is WalletApiError && !OurWalletService.isOffline(e)
            ? e.message
            : "Couldn't load Our Wallet Diary — check your connection";
        _loading = false;
      });
    }
  }

  bool _focusDone = false;

  /// Opened from "back online — saved": straight to that entry, to check
  /// it, correct it, cancel it or report it.
  void _landOnFocus() {
    final id = widget.focusEntry;
    if (id == null || _focusDone) return;
    _focusDone = true;
    final e = _entries.where((x) => x.id == id).firstOrNull;
    if (e == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (e.opened && e.authorId == _me) {
        _entryActions(e);
      } else {
        _report(e: e);
      }
    });
  }

  // ── saved on this device, waiting for internet ────────────────────────

  String _sinceLabel(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    return _dateLabel(t);
  }

  List<Widget> _waitingSection(ColorScheme scheme) {
    final waiting = WalletOutbox.entriesFor(widget.kind, widget.ref);
    final offline = _offlineCopy;
    if (waiting.isEmpty && offline == null) return const [];
    return [
      if (offline != null)
        _notice(
            scheme,
            Icons.cloud_off_rounded,
            'No internet — showing this wallet as it was ${_sinceLabel(offline)}. '
            'You can still add entries: they’re saved here and go out by '
            'themselves when you’re back online.',
            action: ('Try again', () => _load())),
      if (waiting.isNotEmpty) ...[
        if (offline != null) const SizedBox(height: 10),
        _sectionTitle(scheme, 'Saved on this device'),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(Radii.lg),
            border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
          ),
          child: Column(children: [
            for (var i = 0; i < waiting.length; i++) ...[
              if (i > 0)
                Divider(height: 1, indent: 54, color: scheme.outlineVariant.withValues(alpha: 0.5)),
              _waitingRow(scheme, waiting[i]),
            ],
          ]),
        ),
      ],
      const SizedBox(height: 16),
    ];
  }

  Widget _waitingRow(ColorScheme scheme, Map<String, dynamic> w) {
    final p = WalletPurposeX.parse(w['p']);
    final amt = (w['amt'] as num?)?.toInt() ?? 0;
    final sign = p?.cashSign ?? 0;
    final err = w['error'] as String?;
    final who = p != null && p.hasMember && w['m'] != null
        ? _name((w['m'] as num).toInt())
        : null;
    final title = [
      w['void'] == true ? 'Cancel an entry' : (p?.label ?? 'Entry'),
      ?who,
    ].join(' · ');
    final color = err != null ? scheme.error : scheme.onSurfaceVariant;
    return InkWell(
      borderRadius: BorderRadius.circular(Radii.md),
      onTap: () => _waitingActions(w),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(Radii.md),
            ),
            child: Icon(
                err != null ? Icons.error_outline_rounded : Icons.schedule_send_rounded,
                color: color,
                size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
              if ('${w['note'] ?? ''}'.isNotEmpty)
                Text('${w['note']}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: scheme.onSurfaceVariant)),
              Text(err ?? 'Waiting for internet — goes out by itself',
                  style: TextStyle(color: color, fontSize: 12)),
            ]),
          ),
          const SizedBox(width: 8),
          if (w['void'] != true)
            Text(
              sign == 0 ? _money(amt) : _money(sign * amt, sign: true),
              style: TextStyle(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w700),
            ),
        ]),
      ),
    );
  }

  void _waitingActions(Map<String, dynamic> w) {
    final p = WalletPurposeX.parse(w['p']);
    final refused = w['error'] != null;
    showAdaptiveSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (p != null && w['void'] != true && w['corrects'] == null)
            ListTile(
              leading: const Icon(Icons.edit_rounded),
              title: const Text('Edit it'),
              subtitle: const Text('Opens it in the entry form; saving replaces this one'),
              onTap: () async {
                Navigator.pop(ctx);
                await WalletOutbox.drop('${w['id']}');
                if (!mounted) return;
                _addEntry(
                    prefill: WalletEntryPrefill(
                        purpose: p,
                        amountCents: (w['amt'] as num?)?.toInt() ?? 0,
                        note: '${w['note'] ?? ''}',
                        at: DateTime.tryParse('${w['at'] ?? ''}')?.toLocal()));
              },
            ),
          if (!refused)
            ListTile(
              leading: const Icon(Icons.sync_rounded),
              title: const Text('Try sending now'),
              onTap: () {
                Navigator.pop(ctx);
                WalletOutbox.flush();
              },
            ),
          ListTile(
            leading: const Icon(Icons.delete_outline_rounded),
            title: Text(refused ? 'Remove it' : 'Don’t send it'),
            subtitle: const Text('Only on this device — nobody has seen it'),
            onTap: () {
              Navigator.pop(ctx);
              WalletOutbox.drop('${w['id']}');
            },
          ),
          if (refused)
            ListTile(
              leading: const Icon(Icons.bug_report_outlined),
              title: const Text('Report a problem'),
              onTap: () {
                Navigator.pop(ctx);
                _report();
              },
            ),
        ]),
      ),
    );
  }

  bool _prefillDone = false;

  /// A forwarded receipt: once the wallet is on and I'm in, its entry sheet
  /// opens filled in (otherwise the page says why it can't take it yet).
  void _offerPrefill() {
    final p = widget.prefill;
    if (p == null || _prefillDone) return;
    _prefillDone = true;
    if (!_enabled || !_amIn) {
      showToast(context,
          'This wallet needs to be on, with you in it, before entries can be added',
          type: ToastType.info);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _addEntry(prefill: p);
    });
  }

  /// Run a server change; its answer is the new state.
  Future<void> _act(Future<Map<String, dynamic>> Function() call,
      {String? done}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await call();
      if (done != null && mounted) showToast(context, done, type: ToastType.success);
      await _load(quiet: true);
    } on WalletApiError catch (e) {
      if (mounted) showToast(context, e.message, type: ToastType.error);
    } catch (_) {
      if (mounted) {
        showToast(context, "Couldn't do that right now — try again",
            type: ToastType.error);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ── names ──────────────────────────────────────────────────────────────

  String _name(int? uid) {
    if (uid == null) return 'Someone';
    if (uid == _me) return 'You';
    for (final m in (_state?['members'] as List? ?? const [])) {
      if (m is Map && (m['user_id'] as num?)?.toInt() == uid) {
        final reg = (m['username'] ?? '').toString();
        return ContactNames.instance.displayName(userId: uid, registered: reg);
      }
    }
    for (final r in (_state?['requests'] as List? ?? const [])) {
      if (r is Map && (r['user_id'] as num?)?.toInt() == uid) {
        final reg = (r['username'] ?? '').toString();
        return ContactNames.instance.displayName(userId: uid, registered: reg);
      }
    }
    return 'A member';
  }

  List<int> get _membersIn => [
        for (final m in (_state?['members'] as List? ?? const []))
          if (m is Map && m['status'] == 'in') (m['user_id'] as num).toInt(),
      ];

  // ── build ──────────────────────────────────────────────────────────────

  Color _accent(ColorScheme s) => widget.accent ?? s.primary;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (widget.scrollable && _enabled && _amIn && _state != null) {
      return LayoutBuilder(builder: (context, box) {
        if (box.maxWidth < 860) return _oneColumn(scheme);
        // Wide: the pot and what to do on the left, the entries beside it,
        // each scrolling on its own.
        final parts = _inParts(scheme);
        final sideW = (box.maxWidth * 0.38).clamp(340.0, 460.0);
        return OzilyRefresh(
          onRefresh: () => _load(quiet: true),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              width: sideW,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 16, 10, 24),
                children: [...parts.side, const SizedBox(height: 8), _reportFooter(scheme)],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(10, 16, 20, 24),
                children: parts.main,
              ),
            ),
          ]),
        );
      });
    }
    return _oneColumn(scheme);
  }

  Widget _oneColumn(ColorScheme scheme) {
    final children = _content(scheme);
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
    if (!widget.scrollable) return column;
    return OzilyRefresh(
      onRefresh: () => _load(quiet: true),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
        children: children,
      ),
    );
  }

  /// What I owe this wallet's pot, and what it owes me — only what was
  /// agreed (a loan counts once its member gives the ✓) — kept in My
  /// Wallet Diary's Debts & loans, so it's there with everything else. It
  /// follows this wallet: a repayment recorded here lowers it, and at
  /// nothing it's settled. Not while some entries can't be opened on this
  /// device (the figure would be short).
  void _mirrorDebts() {
    final me = _me;
    if (me == null || _state?['am_in'] != true || _totals.locked > 0) return;
    final place = switch (widget.kind) {
      'space' => 'Our Space',
      _ => widget.placeTitle?.isNotEmpty == true ? widget.placeTitle! : 'Our Wallet',
    };
    final key = '${widget.kind}:${widget.ref}';
    pochi.store.syncSharedDebt(
        key: key, person: '$place (pot)', iOwe: true, outstanding: _totals.owesPot[me] ?? 0);
    pochi.store.syncSharedDebt(
        key: key, person: '$place (pot)', iOwe: false, outstanding: _totals.potOwes[me] ?? 0);
  }

  /// Where a "Report a problem" comes from — labels and ids only, never
  /// amounts or notes.
  String _where({WalletEntry? e}) {
    final place = switch (widget.kind) {
      'group' => 'group wallet · group #${widget.ref}',
      'space' => 'Our Space wallet',
      _ => _bonded ? 'chat wallet (Our Space)' : 'chat wallet',
    };
    final wid = (_state?['wallet_id'] as num?)?.toInt();
    final stage = _state == null
        ? (_error != null ? "didn't load" : 'loading')
        : !_enabled
            ? 'off'
            : !_amIn
                ? 'not in'
                : 'in';
    return [
      place,
      if (wid != null) 'wallet #$wid',
      stage,
      if (e != null) 'entry #${e.id}${e.opened ? '' : ' (locked)'}',
    ].join(' · ');
  }

  void _report({WalletEntry? e}) => showWalletReport(context, where: _where(e: e));

  Widget _reportFooter(ColorScheme scheme) => Padding(
        padding: const EdgeInsets.only(top: 18),
        child: Center(
          child: TextButton.icon(
            onPressed: () => _report(),
            icon: Icon(Icons.bug_report_outlined,
                size: 18, color: scheme.onSurfaceVariant),
            label: Text(
                _entries.isEmpty
                    ? 'Something not right? Report a problem'
                    : 'Something not right? Report a problem '
                        '(or hold an entry)',
                style: TextStyle(color: scheme.onSurfaceVariant)),
          ),
        ),
      );

  List<Widget> _content(ColorScheme scheme) =>
      _loading && _state == null
          ? _contentOf(scheme)
          : [..._contentOf(scheme), _reportFooter(scheme)];

  List<Widget> _contentOf(ColorScheme scheme) {
    if (_loading && _state == null) {
      return [
        const SizedBox(height: 80),
        const Center(child: CircularProgressIndicator()),
      ];
    }
    if (_error != null && _state == null) {
      return [
        _notice(scheme, Icons.cloud_off_rounded, _error!,
            action: ('Try again', () => _load())),
      ];
    }
    if (_pair && !_enabled) {
      return [
        if (_state?['other_can_use'] == false) _updateInviteCard(scheme, big: true)
        else _pairOffCard(scheme),
      ];
    }
    if (!_enabled) return [_offCard(scheme)];
    if (!_amIn) return [_outCard(scheme)];
    final parts = _inParts(scheme);
    return [...parts.side, const SizedBox(height: 16), ...parts.main];
  }

  /// The wallet when I'm in: [side] — what to know and do (notices, the
  /// pot, add, what waits for me, who owes) — and [main], the entries. On a
  /// wide screen they stand side by side; on a phone, one after the other.
  ({List<Widget> side, List<Widget> main}) _inParts(ColorScheme scheme) {
    // Only entries still in force (not corrected or cancelled since).
    final waitingForMe = [
      for (final e in WalletTotals.effective(_entries))
        if (e.confirm == 'waiting' && e.taggedUserId == _me && !e.isVoid) e,
    ];
    final myVotes = [
      for (final r in (_state?['requests'] as List? ?? const []))
        if (r is Map &&
            ((r['waiting_for'] as List?) ?? const [])
                .map((x) => (x as num).toInt())
                .contains(_me))
          Map<String, dynamic>.from(r),
    ];
    return (side: [
      if (_state?['other_can_use'] == false) ...[
        _updateInviteCard(scheme, big: false),
        const SizedBox(height: 12),
      ],
      if (_group && _behind.isNotEmpty) ...[
        _behindCard(scheme),
        const SizedBox(height: 12),
      ],
      _summary(scheme),
      const SizedBox(height: 12),
      _actionsRow(scheme),
      for (final r in myVotes) ...[
        const SizedBox(height: 12),
        _voteCard(scheme, r),
      ],
      for (final e in waitingForMe) ...[
        const SizedBox(height: 12),
        _confirmCard(scheme, e),
      ],
      if (_totals.potOwes.isNotEmpty || _totals.owesPot.isNotEmpty) ...[
        const SizedBox(height: 12),
        _balancesCard(scheme),
      ],
      if (_amIn && _enabled && _membersIn.length > 1 && _anyContribution) ...[
        const SizedBox(height: 12),
        _duesCard(scheme),
      ],
    ], main: [
      ..._entriesSection(scheme),
    ]);
  }

  /// The entries: a heading with how many and a filter, then day by day,
  /// newest first, each day in its own card.
  List<Widget> _entriesSection(ColorScheme scheme) => [
        ..._waitingSection(scheme),
        ..._entriesOnly(scheme),
      ];

  List<Widget> _entriesOnly(ColorScheme scheme) {
    final accent = _accent(scheme);
    if (_entries.isEmpty) {
      return [
        _sectionTitle(scheme, 'Entries'),
        const SizedBox(height: 8),
        _card(
          scheme,
          child: Column(children: [
            const SizedBox(height: 8),
            _heroIcon(accent, Icons.edit_note_rounded),
            const SizedBox(height: 12),
            const Text('Nothing recorded yet',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            const SizedBox(height: 4),
            Text('Add the first contribution or expense — everyone in this wallet sees it.',
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _busy ? null : _addEntry,
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add entry'),
            ),
            const SizedBox(height: 4),
          ]),
        ),
      ];
    }
    bool keep(WalletEntry e) {
      final sign = e.purpose?.cashSign ?? 0;
      return switch (_filter) {
        'in' => e.opened && sign > 0,
        'out' => e.opened && sign < 0,
        'wait' => e.confirm == 'waiting' && !e.isVoid,
        _ => true,
      };
    }

    final shown = [for (final e in _entries.reversed) if (keep(e)) e];
    // Day by day, newest first.
    final days = <DateTime, List<WalletEntry>>{};
    for (final e in shown) {
      final d = DateTime(e.occurredAt.year, e.occurredAt.month, e.occurredAt.day);
      days.putIfAbsent(d, () => []).add(e);
    }
    final waiting = _entries.where((e) => e.confirm == 'waiting' && !e.isVoid).length;
    final chips = <(String, String)>[
      ('all', 'All'),
      ('in', 'Money in'),
      ('out', 'Money out'),
      if (waiting > 0) ('wait', 'Waiting ✓ · $waiting'),
    ];
    return [
      Row(children: [
        _sectionTitle(scheme, 'Entries'),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text('${_entries.length}',
              style: TextStyle(color: accent, fontWeight: FontWeight.w800, fontSize: 12)),
        ),
      ]),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 6, children: [
        for (final (id, label) in chips)
          ChoiceChip(
            label: Text(label),
            selected: _filter == id,
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
            onSelected: (_) => setState(() => _filter = id),
          ),
      ]),
      const SizedBox(height: 10),
      if (shown.isEmpty)
        _notice(scheme, Icons.filter_alt_off_rounded, 'Nothing here with this filter.',
            action: ('Show all', () => setState(() => _filter = 'all')))
      else
        for (final day in days.entries) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
            child: Text(_dateLabel(day.key),
                style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                    fontSize: 12.5)),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(Radii.lg),
              border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
            ),
            child: Column(children: [
              for (var i = 0; i < day.value.length; i++) ...[
                if (i > 0) Divider(height: 1, indent: 54, color: scheme.outlineVariant.withValues(alpha: 0.5)),
                _entryRow(scheme, day.value[i], showDate: false),
              ],
            ]),
          ),
          const SizedBox(height: 6),
        ],
    ];
  }

  // ── states before you're in ────────────────────────────────────────────

  Widget _offCard(ColorScheme scheme) {
    final accent = _accent(scheme);
    final title = widget.placeTitle;
    return _card(
      scheme,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _heroIcon(accent, Icons.account_balance_wallet_outlined),
        const SizedBox(height: 12),
        Text(
            _isAdmin
                ? 'Turn on Our Wallet Diary${title == null ? '' : ' for $title'}'
                : 'Our Wallet Diary is off',
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
        const SizedBox(height: 6),
        Text(
          _isAdmin
              ? 'A shared money record for this group, kept apart from the chat. '
                  'Everyone in the group starts in it; anyone can leave. '
                  'Amounts and notes are locked so only members can read them.'
              : 'A group admin can turn it on — a shared money record for this '
                  'group, kept apart from the chat.',
          style: TextStyle(color: scheme.onSurfaceVariant, height: 1.35),
        ),
        if (_isAdmin) ...[
          if (_behind.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              '${_behind.length} ${_behind.length == 1 ? 'member is' : 'members are'} on '
              'an older Ozily that can\'t show it — turning it on invites '
              '${_behind.length == 1 ? 'them' : 'them all'} to update, saying why.',
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _busy ? null : _turnOn,
            icon: const Icon(Icons.power_settings_new_rounded),
            label: const Text('Turn on'),
          ),
        ],
      ]),
    );
  }

  /// Their Aluta is too old to show Our Wallet Diary: invite them to update —
  /// their app (however old) shows it as an update card saying exactly why.
  /// [big]: the whole page (a friend's chat wallet); else a banner above an
  /// Our Space wallet they can't see yet.
  Widget _updateInviteCard(ColorScheme scheme, {required bool big}) {
    final accent = _accent(scheme);
    final who = _name(_other);
    final invited = _state?['invited'] == true;
    final button = invited
        ? OutlinedButton.icon(
            onPressed: null,
            icon: const Icon(Icons.check_rounded),
            label: Text('Invited — waiting for $who to update'),
          )
        : FilledButton.icon(
            onPressed: _busy || _other == null
                ? null
                : () => _act(() => OurWalletService.pairInviteUpdate(_other!),
                    done: '$who will see why — Our Wallet Diary is waiting'),
            icon: const Icon(Icons.system_update_rounded),
            label: Text('Invite $who to update'),
          );
    if (!big) {
      return _card(
        scheme,
        tint: accent,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.system_update_rounded, color: accent),
            const SizedBox(width: 10),
            Expanded(
              child: Text("$who's Ozily can't show Our Wallet Diary yet",
                  style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
          ]),
          const SizedBox(height: 6),
          Text('What you add here waits for them — they see it all once they update.',
              style: TextStyle(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 10),
          button,
        ]),
      );
    }
    return _card(
      scheme,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _heroIcon(accent, Icons.system_update_rounded),
        const SizedBox(height: 12),
        Text("$who's Ozily needs an update for this",
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
        const SizedBox(height: 6),
        Text(
          'Our Wallet Diary — a shared money record for the two of you, locked so '
          'only you two can read it — came in a newer Ozily. Invite $who: they '
          'get an update card saying you want to start it together, and once they '
          'update, your request is already waiting for them.',
          style: TextStyle(color: scheme.onSurfaceVariant, height: 1.35),
        ),
        const SizedBox(height: 16),
        button,
      ]),
    );
  }

  /// Two friends (not bonded): nothing yet, my proposal waiting, or theirs
  /// waiting for my answer. It starts only when both agree.
  Widget _pairOffCard(ColorScheme scheme) {
    final accent = _accent(scheme);
    final who = _name(_other);
    final by = (_state?['proposal_by'] as num?)?.toInt();
    final mine = by != null && by == _me;
    final theirs = by != null && by == _other;
    return _card(
      scheme,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _heroIcon(theirs ? accent : scheme.onSurface.withValues(alpha: 0.38),
            theirs ? Icons.mark_email_unread_rounded : Icons.handshake_outlined),
        const SizedBox(height: 12),
        Text(
          theirs
              ? '$who wants to start Our Wallet Diary with you'
              : mine
                  ? 'Waiting for $who to agree'
                  : 'A shared wallet with $who',
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
        ),
        const SizedBox(height: 6),
        Text(
          'A shared money record for the two of you, kept apart from your chat: '
          'contributions, expenses, who paid, loans and repayments. It starts only '
          'when you both agree, and either of you can turn it off. Amounts and '
          'notes are locked so only the two of you can read them.',
          style: TextStyle(color: scheme.onSurfaceVariant, height: 1.35),
        ),
        const SizedBox(height: 16),
        if (theirs)
          Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: _busy
                    ? null
                    : () => _act(() => OurWalletService.pairAnswer(widget.ref, false),
                        done: 'You said not now'),
                child: const Text('Not now'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton(
                onPressed: _busy
                    ? null
                    : () => _act(() => OurWalletService.pairAnswer(widget.ref, true),
                        done: 'Our Wallet Diary is on for the two of you'),
                child: const Text('Agree'),
              ),
            ),
          ])
        else if (mine)
          OutlinedButton.icon(
            onPressed: _busy
                ? null
                : () => _act(() => OurWalletService.pairWithdraw(widget.ref),
                    done: 'Proposal withdrawn'),
            icon: const Icon(Icons.undo_rounded),
            label: const Text('Withdraw'),
          )
        else
          FilledButton.icon(
            onPressed: _busy
                ? null
                : () => _act(() => OurWalletService.pairPropose(widget.ref),
                    done: 'Asked — it starts when $who agrees'),
            icon: const Icon(Icons.handshake_rounded),
            label: Text('Ask $who to start it'),
          ),
      ]),
    );
  }

  /// Greyed out: left, removed, or joined the group after it was turned on.
  Widget _outCard(ColorScheme scheme) {
    final req = (_state?['my_request'] as Map?)?.cast<String, dynamic>();
    final greyed = scheme.onSurface.withValues(alpha: 0.38);
    return _card(
      scheme,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _heroIcon(greyed, Icons.lock_outline_rounded),
        const SizedBox(height: 12),
        const Text("You're not in this group's wallet",
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
        const SizedBox(height: 6),
        Text(
          req == null
              ? 'You get no wallet news and can\'t see its entries. To join, ask '
                  'the members — everyone who is in must say yes.'
              : 'Your request is with the members. ${req['yes']} of '
                  '${req['needed']} said yes so far — it needs everyone.',
          style: TextStyle(color: scheme.onSurfaceVariant, height: 1.35),
        ),
        if (req != null) ...[
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              minHeight: 6,
              value: ((req['needed'] as num?) ?? 0) == 0
                  ? 0
                  : ((req['yes'] as num?) ?? 0) / (req['needed'] as num),
            ),
          ),
        ],
        if (_isAdmin && ((_state?['requests'] as List?)?.isNotEmpty ?? false)) ...[
          const SizedBox(height: 10),
          Text(
            'As an admin you see the requests waiting, but only members who are '
            'in vote on them.',
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
          ),
        ],
        const SizedBox(height: 16),
        if (req == null)
          FilledButton.icon(
            onPressed: _busy
                ? null
                : () => _act(() => OurWalletService.askToJoin(widget.ref),
                    done: 'Asked — the members will vote'),
            icon: const Icon(Icons.how_to_vote_rounded),
            label: const Text('Ask to join'),
          )
        else
          OutlinedButton.icon(
            onPressed: _busy
                ? null
                : () => _act(
                    () => OurWalletService.withdraw((req['id'] as num).toInt()),
                    done: 'Request withdrawn'),
            icon: const Icon(Icons.undo_rounded),
            label: const Text('Withdraw request'),
          ),
        // An admin keeps the group's switch even after leaving the wallet.
        if (_isAdmin) ...[
          const SizedBox(height: 4),
          TextButton.icon(
            onPressed: _busy ? null : _confirmOff,
            icon: const Icon(Icons.power_settings_new_rounded, size: 18),
            label: const Text('Turn off for the group'),
          ),
        ],
      ]),
    );
  }

  // ── when you're in ─────────────────────────────────────────────────────

  Widget _summary(ColorScheme scheme) {
    final accent = _accent(scheme);
    final fg = readableOn(accent);
    final t = _totals;
    Widget stat(String label, int cents) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: TextStyle(color: fg.withValues(alpha: 0.8), fontSize: 12)),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(_money(cents),
                  style: TextStyle(
                      color: fg, fontWeight: FontWeight.w700, fontSize: 15)),
            ),
          ]),
        );
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.xl),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(accent, Colors.white, 0.08)!,
            Color.lerp(accent, Colors.black, 0.28)!,
          ],
        ),
        boxShadow: [
          BoxShadow(
              color: accent.withValues(alpha: 0.30),
              blurRadius: 14,
              offset: const Offset(0, 6)),
        ],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.account_balance_wallet_rounded, color: fg, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              widget.placeTitle?.isNotEmpty == true
                  ? 'In the pot · ${widget.placeTitle}'
                  : 'In the pot',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: fg.withValues(alpha: 0.9), fontWeight: FontWeight.w600),
            ),
          ),
          // My Wallet Diary's 👁: one switch hides amounts in both.
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: _hidden ? 'Show amounts' : 'Hide amounts',
            onPressed: _hideKnown ? () => pochi.store.toggleHideAmounts() : null,
            icon: Icon(
                _hidden ? Icons.visibility_off_rounded : Icons.visibility_rounded,
                color: fg.withValues(alpha: 0.85),
                size: 20),
          ),
        ]),
        const SizedBox(height: 6),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(_money(t.cash),
              style: TextStyle(
                  color: fg, fontWeight: FontWeight.w800, fontSize: 30, height: 1.1)),
        ),
        const SizedBox(height: 12),
        Row(children: [stat('Collected', t.collected), stat('Spent', t.spent)]),
        const SizedBox(height: 8),
        Row(children: [
          Icon(Icons.lock_rounded, color: fg.withValues(alpha: 0.7), size: 12),
          const SizedBox(width: 6),
          Expanded(
            child: Text('Locked to the members — not even Ozily can read it',
                style: TextStyle(color: fg.withValues(alpha: 0.75), fontSize: 11.5)),
          ),
        ]),
        if (t.locked > 0) ...[
          const SizedBox(height: 10),
          Text(
            '${t.locked} ${t.locked == 1 ? 'entry is' : 'entries are'} still locked '
            'on this device — waiting for the key',
            style: TextStyle(color: fg.withValues(alpha: 0.85), fontSize: 12),
          ),
        ],
      ]),
    );
  }

  Widget _actionsRow(ColorScheme scheme) {
    final inCount = _membersIn.length;
    return Row(children: [
      Expanded(
        child: FilledButton.icon(
          onPressed: _busy ? null : _addEntry,
          icon: Icon(_hasDraft ? Icons.edit_note_rounded : Icons.add_rounded),
          // A half-typed entry is waiting: pick up where you left off.
          label: Text(_hasDraft ? 'Continue entry' : 'Add entry'),
        ),
      ),
      const SizedBox(width: 10),
      OutlinedButton.icon(
        onPressed: _showMembers,
        icon: const Icon(Icons.group_rounded, size: 18),
        label: Text('$inCount', semanticsLabel: '$inCount members'),
      ),
      if (_pair && !_bonded) ...[
        const SizedBox(width: 4),
        // Aluta's own menu (grows out of the button, like every menu).
        GenieMenuButton(
          tooltip: 'More',
          entries: () => [
            GenieMenuEntry(
                icon: Icons.power_settings_new_rounded,
                label: 'Turn off for both of us',
                destructive: true,
                onTap: _confirmPairStop),
            GenieMenuEntry(
                icon: Icons.bug_report_outlined,
                label: 'Report a problem',
                onTap: _report),
          ],
        ),
      ],
      if (_group) ...[
        const SizedBox(width: 4),
        GenieMenuButton(
          tooltip: 'More',
          entries: () => [
            GenieMenuEntry(
                icon: Icons.logout_rounded,
                label: 'Leave this wallet',
                destructive: true,
                onTap: _confirmLeave),
            if (_isAdmin)
              GenieMenuEntry(
                  icon: Icons.power_settings_new_rounded,
                  label: 'Turn off for the group',
                  destructive: true,
                  onTap: _confirmOff),
            const GenieMenuEntry.divider(),
            GenieMenuEntry(
                icon: Icons.bug_report_outlined,
                label: 'Report a problem',
                onTap: _report),
          ],
        ),
      ],
    ]);
  }

  Widget _voteCard(ColorScheme scheme, Map<String, dynamic> r) {
    final who = _name((r['user_id'] as num).toInt());
    final rid = (r['id'] as num).toInt();
    return _card(
      scheme,
      tint: _accent(scheme),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.how_to_vote_rounded, color: _accent(scheme)),
          const SizedBox(width: 10),
          Expanded(
            child: Text('$who asks to join',
                style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        ]),
        const SizedBox(height: 6),
        Text(
          'Everyone who is in must say yes — ${r['yes']} of ${r['needed']} so far. '
          'One no declines it.',
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: OutlinedButton(
              onPressed: _busy
                  ? null
                  : () => _act(() => OurWalletService.vote(rid, false),
                      done: 'You said no'),
              child: const Text('No'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: FilledButton(
              onPressed: _busy
                  ? null
                  : () => _act(() => OurWalletService.vote(rid, true),
                      done: 'You said yes'),
              child: const Text('Yes'),
            ),
          ),
        ]),
      ]),
    );
  }

  Widget _confirmCard(ColorScheme scheme, WalletEntry e) {
    final what = e.opened
        ? '${e.purpose?.label ?? 'Entry'} · ${_money(e.amountCents)}'
        : 'A locked entry';
    return _card(
      scheme,
      tint: Colors.amber,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.verified_outlined, color: Colors.amber),
          const SizedBox(width: 10),
          Expanded(
            child: Text('${_name(e.authorId)} needs your ✓',
                style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        ]),
        const SizedBox(height: 6),
        Text(
            '$what${e.note.isEmpty ? '' : ' — ${e.note}'}\n'
            "It says you owe the pot. It doesn't count until you agree.",
            style: TextStyle(color: scheme.onSurfaceVariant, height: 1.35)),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: OutlinedButton(
              onPressed: _busy ? null : () => _confirm(e, false),
              child: const Text("I don't agree"),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: FilledButton(
              onPressed: _busy ? null : () => _confirm(e, true),
              child: const Text('Confirm'),
            ),
          ),
        ]),
      ]),
    );
  }

  Future<void> _confirm(WalletEntry e, bool ok) async {
    if (WalletOutbox.items.value
        .any((w) => w['t'] == 'confirm' && w['entry'] == e.id)) {
      showToast(context, 'Already saved — it’s sent when you’re back online',
          type: ToastType.info);
      return;
    }
    var queued = false;
    var fine = false;
    await _act(() async {
      try {
        await OurWalletService.confirm(e.id, ok);
      } catch (err) {
        if (!OurWalletService.isOffline(err)) rethrow;
        // No internet: kept here, sent by itself when it's back.
        await WalletOutbox.addConfirm(widget.kind, widget.ref, e.id, ok);
        queued = true;
      }
      fine = true;
      return const <String, dynamic>{};
    });
    if (!mounted || !fine) return;
    showToast(
        context,
        queued
            ? 'Saved — it’s sent when you’re back online'
            : ok
                ? 'Confirmed'
                : 'Marked as not agreed',
        type: queued ? ToastType.info : ToastType.success);
  }

  Widget _balancesCard(ColorScheme scheme) {
    final rows = <Widget>[
      for (final e in _totals.potOwes.entries)
        _balanceLine(scheme, Icons.call_received_rounded,
            'The pot owes ${_name(e.key) == 'You' ? 'you' : _name(e.key)}', e.value),
      for (final e in _totals.owesPot.entries)
        _balanceLine(scheme, Icons.call_made_rounded,
            '${_name(e.key)} ${_name(e.key) == 'You' ? 'owe' : 'owes'} the pot', e.value),
    ];
    return _card(
      scheme,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _sectionTitle(scheme, 'Who owes what'),
        const SizedBox(height: 6),
        ...rows,
      ]),
    );
  }

  bool get _anyContribution => _entries.any((e) =>
      e.counts && e.purpose == WalletPurpose.contribution);

  /// This month's contributions, member by member (worked out here from the
  /// entries this device can read), with a gentle reminder for who hasn't.
  Widget _duesCard(ColorScheme scheme) {
    final now = DateTime.now();
    final paid = <int, int>{};
    for (final e in WalletTotals.effective(_entries)) {
      if (!e.counts || e.purpose != WalletPurpose.contribution) continue;
      if (e.occurredAt.year != now.year || e.occurredAt.month != now.month) continue;
      final m = e.member ?? e.authorId;
      if (m != null) paid[m] = (paid[m] ?? 0) + e.amountCents;
    }
    final notYet = [for (final m in _membersIn) if (!paid.containsKey(m)) m];
    final others = [for (final m in notYet) if (m != _me) m];
    return _card(
      scheme,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: _sectionTitle(scheme, 'This month')),
          TextButton.icon(
            onPressed: _statement,
            icon: const Icon(Icons.receipt_long_rounded, size: 18),
            label: const Text('Statement'),
          ),
        ]),
        Text('${paid.length} of ${_membersIn.length} have contributed',
            style: TextStyle(color: scheme.onSurfaceVariant)),
        const SizedBox(height: 6),
        for (final m in _membersIn)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(children: [
              Icon(paid.containsKey(m) ? Icons.check_circle_rounded : Icons.schedule_rounded,
                  size: 18,
                  color: paid.containsKey(m) ? _accent(scheme) : scheme.onSurfaceVariant),
              const SizedBox(width: 10),
              Expanded(child: Text(_name(m), overflow: TextOverflow.ellipsis)),
              Text(paid.containsKey(m) ? _money(paid[m]!) : 'Not yet',
                  style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: paid.containsKey(m) ? null : scheme.onSurfaceVariant)),
            ]),
          ),
        if (others.isNotEmpty) ...[
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _remind(others),
            icon: const Icon(Icons.notifications_active_outlined, size: 18),
            label: Text(others.length == 1
                ? 'Remind ${_name(others.first)}'
                : 'Remind ${others.length} members'),
          ),
        ],
      ]),
    );
  }

  Future<void> _remind(List<int> who) async {
    setState(() => _busy = true);
    try {
      final n = await OurWalletService.remind(widget.kind, widget.ref, who);
      if (mounted) {
        showToast(
            context,
            n == 0
                ? 'Already reminded recently — try again later'
                : 'Reminded $n — only a gentle note, no amounts',
            type: n == 0 ? ToastType.info : ToastType.success);
      }
    } on WalletApiError catch (e) {
      if (mounted) showToast(context, e.message, type: ToastType.error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// A month's statement: what the pot held at the start, what came in and
  /// went out (by kind and line by line), and what it held at the end —
  /// copied as text to share in the group or keep.
  /// [real]: the figures themselves (what is copied); otherwise as the
  /// screen shows them (hidden with the 👁).
  String _statementText(DateTime month, {bool real = false}) {
    final from = DateTime(month.year, month.month);
    final to = DateTime(month.year, month.month + 1);
    var opening = 0;
    final inMonth = <WalletEntry>[];
    for (final e in WalletTotals.effective(_entries)) {
      if (!e.counts || e.purpose == null) continue;
      if (e.occurredAt.isBefore(from)) {
        opening += e.purpose!.cashSign * e.amountCents;
      } else if (e.occurredAt.isBefore(to)) {
        inMonth.add(e);
      }
    }
    inMonth.sort((a, b) => a.occurredAt.compareTo(b.occurredAt));
    final byKind = <WalletPurpose, int>{};
    var closing = opening;
    for (final e in inMonth) {
      byKind[e.purpose!] = (byKind[e.purpose!] ?? 0) + e.amountCents;
      closing += e.purpose!.cashSign * e.amountCents;
    }
    const months = ['January', 'February', 'March', 'April', 'May', 'June', 'July',
      'August', 'September', 'October', 'November', 'December'];
    String d(DateTime t) => '${t.day.toString().padLeft(2, '0')}/${t.month.toString().padLeft(2, '0')}';
    // pochi.money hides with the 👁 too: the copy uses the plain format.
    String m(int c) => real ? formatCents(c) : _money(c);
    final b = StringBuffer()
      ..writeln('${widget.placeTitle ?? 'Our Wallet'} — ${months[month.month - 1]} ${month.year}')
      ..writeln('Opening: ${m(opening)}');
    for (final p in WalletPurpose.values) {
      if (byKind[p] != null) b.writeln('${p.label}: ${m(byKind[p]!)}');
    }
    b
      ..writeln('Closing: ${m(closing)}')
      ..writeln();
    for (final e in inMonth) {
      final who = e.purpose!.hasMember ? ' · ${_name(e.member ?? e.authorId)}' : '';
      final note = e.note.trim().isEmpty ? '' : ' · ${e.note.trim()}';
      b.writeln('${d(e.occurredAt)} ${e.purpose!.label}$who — '
          '${e.purpose!.cashSign < 0 ? '−' : ''}${m(e.amountCents)}$note');
    }
    if (inMonth.isEmpty) b.writeln('No entries this month.');
    return b.toString().trimRight();
  }

  void _statement() {
    final now = DateTime.now();
    final months = [for (var i = 0; i < 6; i++) DateTime(now.year, now.month - i)];
    var pick = months.first;
    showAdaptiveSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) {
          final text = _statementText(pick);
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Monthly statement',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
                const SizedBox(height: 10),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final mo in months)
                    ChoiceChip(
                      label: Text('${mo.month}/${mo.year}'),
                      selected: mo == pick,
                      onSelected: (_) => set(() => pick = mo),
                    ),
                ]),
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.45),
                  child: SingleChildScrollView(
                    child: SelectableText(text,
                        style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: _statementText(pick, real: true)));
                      Navigator.pop(ctx);
                      showToast(context, 'Statement copied — paste it in the group',
                          type: ToastType.success);
                    },
                    icon: const Icon(Icons.copy_rounded),
                    label: const Text('Copy statement'),
                  ),
                ),
              ]),
            ),
          );
        },
      ),
    );
  }

  Widget _balanceLine(ColorScheme scheme, IconData icon, String text, int cents) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          Icon(icon, size: 18, color: _accent(scheme)),
          const SizedBox(width: 10),
          Expanded(child: Text(text)),
          Text(_money(cents), style: const TextStyle(fontWeight: FontWeight.w700)),
        ]),
      );

  Widget _entryRow(ColorScheme scheme, WalletEntry e, {bool showDate = true}) {
    final replaced = _entries.any((x) => x.corrects == e.id);
    final p = e.purpose;
    final sign = p?.cashSign ?? 0;
    final color = !e.opened
        ? scheme.outline
        : sign > 0
            ? const Color(0xFF16A34A)
            : sign < 0
                ? const Color(0xFFDC2626)
                : scheme.onSurfaceVariant;
    final faded = replaced || e.isVoid || e.confirm == 'no';
    final status = replaced
        ? 'Corrected'
        : e.isVoid
            ? 'Cancelled'
            : e.confirm == 'waiting'
                ? 'Waiting for ${_name(e.taggedUserId) == 'You' ? 'your' : "${_name(e.taggedUserId)}'s"} ✓'
                : e.confirm == 'no'
                    ? '${_name(e.taggedUserId)} didn\'t agree'
                    : e.corrects != null
                        ? 'Correction'
                        : null;
    final who = p != null && p.hasMember && e.member != null ? _name(e.member) : null;
    final title = !e.opened
        ? 'Locked entry'
        : [p?.label ?? 'Entry', ?who].join(' · ');
    return Opacity(
      opacity: faded ? 0.5 : 1,
      child: InkWell(
        borderRadius: BorderRadius.circular(Radii.md),
        // Only who wrote it can correct or cancel it (the server agrees).
        onTap: e.opened && e.authorId == _me ? () => _entryActions(e) : null,
        // Anyone can flag an entry that looks wrong to the team.
        onLongPress: () => _report(e: e),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(Radii.md),
              ),
              child: Icon(_iconFor(p, e.opened), color: color, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title,
                    style: TextStyle(
                        fontWeight: FontWeight.w600,
                        decoration: replaced ? TextDecoration.lineThrough : null)),
                if (e.note.isNotEmpty)
                  Text(e.note,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: scheme.onSurfaceVariant)),
                Text(
                  [
                    if (showDate) _dateLabel(e.occurredAt) else ?_timeLabel(e.occurredAt),
                    'by ${_name(e.authorId)}',
                    ?status,
                  ].join(' · '),
                  style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
                ),
              ]),
            ),
            const SizedBox(width: 8),
            if (e.opened)
              Text(
                sign == 0 ? _money(e.amountCents) : _money(sign * e.amountCents, sign: true),
                style: TextStyle(
                    color: color,
                    fontWeight: FontWeight.w700,
                    decoration: replaced ? TextDecoration.lineThrough : null),
              ),
          ]),
        ),
      ),
    );
  }

  IconData _iconFor(WalletPurpose? p, bool opened) => !opened
      ? Icons.lock_outline_rounded
      : switch (p) {
          WalletPurpose.contribution => Icons.savings_rounded,
          WalletPurpose.income => Icons.south_west_rounded,
          WalletPurpose.expense => Icons.shopping_bag_rounded,
          WalletPurpose.advance => Icons.account_balance_wallet_outlined,
          WalletPurpose.refund => Icons.replay_rounded,
          WalletPurpose.loan => Icons.handshake_rounded,
          WalletPurpose.repayment => Icons.task_alt_rounded,
          null => Icons.receipt_long_rounded,
        };

  // ── add / correct ──────────────────────────────────────────────────────

  /// Unsaved typing in the entry sheet, per wallet (and per entry being
  /// corrected): kept 14 days in this account's Wallet Diary drafts.
  String _draftKey(WalletEntry? correcting, [WalletEntryPrefill? prefill]) =>
      'ow:${widget.kind}:${widget.ref}:${correcting?.id ?? (prefill != null ? 'r${prefill.amountCents}_${prefill.at?.millisecondsSinceEpoch ?? 0}' : 'new')}';

  bool get _hasDraft {
    final k = _draftKey(null);
    return pochi.drafts.get('$k:amount') != null ||
        pochi.drafts.get('$k:note') != null;
  }

  Future<void> _addEntry({WalletEntry? correcting, WalletEntryPrefill? prefill}) async {
    // Drafts live with this account's Wallet Diary: make sure it's loaded.
    final me = _me;
    if (me != null) {
      try {
        await ensureMyWalletLoaded(
            me, Theme.of(context).colorScheme.primary.toARGB32());
      } catch (_) {}
    }
    if (!mounted) return;
    final done = await showAdaptiveSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _EntrySheet(
        kind: widget.kind,
        ref: widget.ref,
        me: _me,
        members: _membersIn,
        nameOf: _name,
        alreadyIn: _alreadyIn,
        spaceMembers: widget.spaceMembers,
        correcting: correcting,
        prefill: correcting == null ? prefill : null,
        accent: _accent(Theme.of(context).colorScheme),
        draftKey: _draftKey(correcting, prefill),
      ),
    );
    if (mounted) setState(() {}); // "Continue entry" shows a draft is kept
    if (done == true) {
      if (mounted) {
        showToast(context, correcting == null ? 'Added — the members see it' : 'Corrected',
            type: ToastType.success);
      }
      _load(quiet: true);
    }
  }

  void _entryActions(WalletEntry e) {
    if (_entries.any((x) => x.corrects == e.id) || e.isVoid) return;
    showAdaptiveSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.edit_rounded),
            title: const Text('Correct this entry'),
            subtitle: const Text('Nothing is deleted — a correction replaces it'),
            onTap: () {
              Navigator.pop(ctx);
              _addEntry(correcting: e);
            },
          ),
          ListTile(
            leading: const Icon(Icons.block_rounded),
            title: const Text('Cancel this entry'),
            subtitle: const Text('It stays in the history, crossed out'),
            onTap: () async {
              Navigator.pop(ctx);
              final p = e.purpose;
              if (p == null) return;
              var queued = false;
              var fine = false;
              await _act(() async {
                try {
                  await OurWalletService.add(widget.kind, widget.ref,
                      purpose: p,
                      amountCents: e.amountCents,
                      member: e.member,
                      note: e.note,
                      at: e.occurredAt,
                      corrects: e.id,
                      voided: true,
                      spaceMembers: widget.spaceMembers);
                } catch (err) {
                  if (!OurWalletService.isOffline(err)) rethrow;
                  // No internet: the cancel waits here and goes out later.
                  await WalletOutbox.addEntry(widget.kind, widget.ref,
                      purpose: p,
                      amountCents: e.amountCents,
                      member: e.member,
                      note: e.note,
                      at: e.occurredAt,
                      corrects: e.id,
                      voided: true,
                      spaceMembers: widget.spaceMembers);
                  queued = true;
                }
                fine = true;
                return const <String, dynamic>{};
              });
              if (!mounted || !fine) return;
              showToast(
                  context,
                  queued
                      ? 'Saved — the cancel goes out when you’re back online'
                      : 'Entry cancelled',
                  type: queued ? ToastType.info : ToastType.success);
            },
          ),
          ListTile(
            leading: const Icon(Icons.bug_report_outlined),
            title: const Text('Report a problem with this entry'),
            subtitle: const Text('Something looks wrong? The team will sort it out'),
            onTap: () {
              Navigator.pop(ctx);
              _report(e: e);
            },
          ),
        ]),
      ),
    );
  }

  // ── members, leaving, switching off ────────────────────────────────────

  void _showMembers() {
    final all = (_state?['members'] as List? ?? const [])
        .whereType<Map>()
        .map((m) => m.cast<String, dynamic>())
        .toList()
      ..sort((a, b) => (a['status'] == 'in' ? 0 : 1).compareTo(b['status'] == 'in' ? 0 : 1));
    showAdaptiveSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.7),
          child: ListView(shrinkWrap: true, children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('In this wallet',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            ),
            for (final m in all)
              ListTile(
                leading: Icon(
                    m['status'] == 'in'
                        ? Icons.check_circle_rounded
                        : Icons.remove_circle_outline_rounded,
                    color: m['status'] == 'in'
                        ? Colors.green
                        : Theme.of(ctx).colorScheme.outline),
                title: Text(_name((m['user_id'] as num).toInt())),
                subtitle: Text(m['status'] == 'in' ? 'In' : 'Out'),
                trailing: _group &&
                        _isAdmin &&
                        m['status'] == 'in' &&
                        (m['user_id'] as num).toInt() != _me
                    ? TextButton(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _confirmRemove((m['user_id'] as num).toInt());
                        },
                        child: const Text('Remove'),
                      )
                    : null,
              ),
          ]),
        ),
      ),
    );
  }

  Future<bool> _ask(String title, String body, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(yes)),
          ],
        ),
      ) ==
      true;

  Future<void> _confirmLeave() async {
    if (!await _ask(
        'Leave this wallet?',
        "You won't see its entries or get its news. To come back, everyone "
            'who is in must say yes.',
        'Leave')) {
      return;
    }
    await _act(() => OurWalletService.leave(widget.ref), done: 'You left the wallet');
  }

  Future<void> _confirmRemove(int uid) async {
    final who = _name(uid);
    if (!await _ask('Take $who out?',
        '$who won\'t see the wallet any more. To come back, everyone who is in must say yes.',
        'Take out')) {
      return;
    }
    await _act(() => OurWalletService.remove(widget.ref, uid), done: '$who was taken out');
  }

  Future<void> _confirmPairStop() async {
    final who = _name(_other);
    if (!await _ask(
        'Turn off Our Wallet Diary?',
        'It turns off for you and $who. Nothing recorded is lost — it comes back '
            'when you both agree again.',
        'Turn off')) {
      return;
    }
    await _act(() => OurWalletService.pairStop(widget.ref),
        done: 'Turned off — everything is kept');
  }

  /// Members of this group whose Aluta can't show the wallet yet.
  List<Map<String, dynamic>> get _behind => [
        for (final b in (_state?['behind'] as List? ?? const []))
          if (b is Map) b.cast<String, dynamic>(),
      ];

  Future<void> _turnOn() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final s = await OurWalletService.setEnabled(widget.ref, true);
      final n = (s['invited_now'] as num?)?.toInt() ?? 0;
      if (mounted) {
        showToast(
            context,
            n == 0
                ? 'Our Wallet Diary is on'
                : 'Our Wallet Diary is on — invited $n '
                    '${n == 1 ? 'member' : 'members'} on an older Ozily to update',
            type: ToastType.success);
      }
      await _load(quiet: true);
    } on WalletApiError catch (e) {
      if (mounted) showToast(context, e.message, type: ToastType.error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Who in the group can't see it yet (older Aluta), and an invitation to
  /// update for those not invited — so nobody is left not knowing it exists.
  Widget _behindCard(ColorScheme scheme) {
    final accent = _accent(scheme);
    final behind = _behind;
    final waiting = behind.where((b) => b['invited'] != true).length;
    return _card(
      scheme,
      tint: accent,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.system_update_rounded, color: accent),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
                "${behind.length} ${behind.length == 1 ? "member's" : "members'"} Ozily "
                "can't show Our Wallet Diary yet",
                style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        ]),
        const SizedBox(height: 8),
        for (final b in behind)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(children: [
              Icon(
                  b['invited'] == true
                      ? Icons.mark_email_read_rounded
                      : Icons.mail_outline_rounded,
                  size: 16,
                  color: scheme.onSurfaceVariant),
              const SizedBox(width: 8),
              Expanded(child: Text(_name((b['user_id'] as num).toInt()))),
              Text(b['invited'] == true ? 'Invited to update' : 'Not invited yet',
                  style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
            ]),
          ),
        const SizedBox(height: 6),
        Text('What the group adds waits for them — they see it all once they update.',
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13)),
        if (waiting > 0) ...[
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: _busy
                ? null
                : () => _act(() => OurWalletService.groupInviteUpdates(widget.ref),
                    done: 'Invited — they\'ll see why'),
            icon: const Icon(Icons.system_update_rounded),
            label: Text(waiting == 1 ? 'Invite them to update' : 'Invite all $waiting to update'),
          ),
        ],
      ]),
    );
  }

  Future<void> _confirmOff() async {
    if (!await _ask(
        'Turn off Our Wallet Diary?',
        'It disappears for everyone in the group. Nothing is lost — turn it on '
            'again and it is all still there, with the same people in and out.',
        'Turn off')) {
      return;
    }
    await _act(() => OurWalletService.setEnabled(widget.ref, false),
        done: 'Our Wallet Diary is off');
  }

  // ── small pieces ───────────────────────────────────────────────────────

  Widget _card(ColorScheme scheme, {required Widget child, Color? tint}) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: tint == null
              ? scheme.surfaceContainerLow
              : Color.alphaBlend(tint.withValues(alpha: 0.10), scheme.surfaceContainerLow),
          borderRadius: BorderRadius.circular(Radii.lg),
          border: Border.all(
              color: (tint ?? scheme.outlineVariant).withValues(alpha: tint == null ? 0.6 : 0.45)),
        ),
        child: child,
      );

  Widget _heroIcon(Color c, IconData icon) => Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: c.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(Radii.md),
        ),
        child: Icon(icon, color: c),
      );

  Widget _notice(ColorScheme scheme, IconData icon, String text,
          {(String, VoidCallback)? action}) =>
      _card(
        scheme,
        child: Row(children: [
          Icon(icon, color: scheme.onSurfaceVariant),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: TextStyle(color: scheme.onSurfaceVariant))),
          if (action != null) TextButton(onPressed: action.$2, child: Text(action.$1)),
        ]),
      );

  Widget _sectionTitle(ColorScheme scheme, String t) => Text(t.toUpperCase(),
      style: TextStyle(
          color: _accent(scheme),
          fontWeight: FontWeight.w800,
          fontSize: 12,
          letterSpacing: 1.1));

  static const _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  /// A receipt already recorded here: its reference is in an entry still
  /// in force (or the same amount on the same day, when it has none).
  /// The day it was recorded, or null.
  String? _alreadyIn(WalletEntryPrefill p) {
    for (final e in WalletTotals.effective(_entries)) {
      if (!e.opened || e.isVoid) continue;
      final sameRef = p.ref.isNotEmpty &&
          e.note.toLowerCase().contains(p.ref.toLowerCase());
      final at = p.at;
      final sameDay = at != null &&
          e.amountCents == p.amountCents &&
          e.occurredAt.year == at.year &&
          e.occurredAt.month == at.month &&
          e.occurredAt.day == at.day;
      if (sameRef || (p.ref.isEmpty && sameDay)) return _dateLabel(e.occurredAt);
    }
    return null;
  }

  /// The time of day, or null for an entry dated to the day only.
  String? _timeLabel(DateTime d) => d.hour == 0 && d.minute == 0
      ? null
      : '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  String _dateLabel(DateTime d) {
    final now = DateTime.now();
    final day = DateTime(d.year, d.month, d.day);
    final today = DateTime(now.year, now.month, now.day);
    if (day == today) return 'Today';
    if (day == today.subtract(const Duration(days: 1))) return 'Yesterday';
    return '${d.day} ${_months[d.month - 1]}${d.year == now.year ? '' : ' ${d.year}'}';
  }
}

/// Add (or correct) an entry: what it was for, how much, who, a note, when.
class _EntrySheet extends StatefulWidget {
  final String kind;
  final int ref;
  final int? me;
  final List<int> members;
  final String Function(int?) nameOf;
  final String? Function(WalletEntryPrefill p) alreadyIn;
  final List<int>? spaceMembers;
  final WalletEntry? correcting;
  final WalletEntryPrefill? prefill;
  final Color accent;
  final String draftKey;

  const _EntrySheet({
    required this.draftKey,
    required this.alreadyIn,
    this.prefill,
    required this.kind,
    required this.ref,
    required this.me,
    required this.members,
    required this.nameOf,
    required this.spaceMembers,
    required this.correcting,
    required this.accent,
  });

  @override
  State<_EntrySheet> createState() => _EntrySheetState();
}

class _EntrySheetState extends State<_EntrySheet> {
  // Everything typed or picked is a draft until saved (this account's
  // Wallet Diary drafts: 14 days, locked away with it at sign-out), so
  // closing the sheet or the app never loses the work.
  String get _k => widget.draftKey;
  late final WalletPurpose _purpose0 = widget.correcting?.purpose ??
      widget.prefill?.purpose ??
      WalletPurpose.contribution;
  late final int? _member0 = widget.correcting?.member ??
      _memberNamed(widget.prefill?.who) ??
      widget.me;

  /// "Recorded on …": this receipt looks already in the wallet.
  late String? _dupOn =
      widget.prefill == null ? null : widget.alreadyIn(widget.prefill!);

  /// The member a receipt names ("From JOHN M DOE" → John Doe), when exactly
  /// one member's name matches.
  int? _memberNamed(String? who) {
    if (who == null || who.trim().isEmpty) return null;
    Set<String> words(String s) => {
          for (final w in s.toLowerCase().split(RegExp(r'[^a-z0-9]+')))
            if (w.length >= 3) w,
        };
    final said = words(who);
    if (said.isEmpty) return null;
    int? best;
    var bestScore = 0, ties = 0;
    for (final m in widget.members) {
      final score = words(widget.nameOf(m)).intersection(said).length;
      if (score > bestScore) {
        best = m;
        bestScore = score;
        ties = 0;
      } else if (score == bestScore && score > 0) {
        ties++;
      }
    }
    return bestScore > 0 && ties == 0 ? best : null;
  }
  late final DateTime _at0 =
      widget.correcting?.occurredAt ?? widget.prefill?.at ?? DateTime.now();

  late WalletPurpose _purpose =
      pochi.drafts.chosenEnum('$_k:purpose', WalletPurpose.values, _purpose0);
  late final _amount = pochi.DraftController('$_k:amount',
      text: widget.correcting != null
          ? _group((widget.correcting!.amountCents / 100).round().toString())
          : widget.prefill != null && widget.prefill!.amountCents > 0
              ? _group((widget.prefill!.amountCents / 100).round().toString())
              : '');
  late final _note = pochi.DraftController('$_k:note',
      text: widget.correcting?.note ?? widget.prefill?.note ?? '');
  late int? _member = _restoredMember();
  late DateTime _at = pochi.drafts.chosenDate('$_k:at', _at0) ?? _at0;
  bool _saving = false;
  String? _error;

  int? _restoredMember() {
    final v = pochi.drafts.chosen('$_k:member', _member0?.toString());
    return v == null ? null : int.tryParse(v) ?? _member0;
  }

  bool get _restored =>
      _amount.restored ||
      _note.restored ||
      _purpose != _purpose0 ||
      _member != _member0 ||
      _at != _at0;

  void _pickPurpose(WalletPurpose p) {
    pochi.drafts.choose('$_k:purpose', p.name, _purpose0.name);
    setState(() => _purpose = p);
  }

  void _pickMember(int? v) {
    pochi.drafts.choose('$_k:member', v?.toString(), _member0?.toString());
    setState(() => _member = v);
  }

  void _pickDate(DateTime d) {
    pochi.drafts.choose('$_k:at', d.toIso8601String(), _at0.toIso8601String());
    setState(() => _at = d);
  }

  bool _reading = false;

  /// A paper receipt (camera, on a phone) or a receipt file: read here and
  /// filled in — amount, who / reference, date, and paid vs received.
  Future<void> _fillFromReceipt() async {
    if (_reading) return;
    ParsedMessage? money;
    if (kIsWeb) {
      // The web: Aluta's camera, read in this browser.
      final x = await capturePhoto(context);
      if (x == null || !mounted) return;
      setState(() => _reading = true);
      try {
        final text = await pochi.readReceiptBytes(
            await x.readAsBytes(), x.name.isEmpty ? 'receipt.jpg' : x.name);
        if (text != null) money = await WalletForward.moneyFrom(text: text);
      } catch (_) {}
    } else {
      final f = await chooseOneReceipt();
      if (f == null || !mounted) return;
      setState(() => _reading = true);
      try {
        money = await WalletForward.moneyFrom(file: f);
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() => _reading = false);
    if (money == null) {
      setState(() => _error = "Couldn't find an amount on it — fill it in by hand");
      return;
    }
    _apply(WalletEntryPrefill.fromParsed(money));
  }

  /// Fill the sheet from a receipt / SMS: what it was for, amount, who /
  /// reference, date, and the member it names; warn if it's already in.
  void _apply(WalletEntryPrefill p) {
    _pickPurpose(p.purpose);
    if (p.amountCents > 0) {
      _amount.text = _group((p.amountCents / 100).round().toString());
    }
    if (p.note.isNotEmpty) _note.text = p.note;
    if (p.at != null) _pickDate(p.at!);
    final m = _memberNamed(p.who);
    if (m != null && p.purpose.hasMember) _pickMember(m);
    setState(() {
      _error = null;
      _dupOn = widget.alreadyIn(p);
    });
  }

  /// An M-Pesa / bank SMS copied from the Messages app: filled in.
  Future<void> _fillFromCopied() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (!mounted) return;
    if (text.isEmpty) {
      setState(() => _error = 'Nothing copied yet — copy the SMS first');
      return;
    }
    ParsedMessage? money;
    try {
      money = await WalletForward.moneyFrom(text: text);
    } catch (_) {}
    if (!mounted) return;
    if (money == null) {
      setState(() => _error = "That isn't a money message — fill it in by hand");
      return;
    }
    _apply(WalletEntryPrefill.fromParsed(money));
  }

  void _startOver() {
    pochi.drafts.clear(_k);
    setState(() {
      _purpose = _purpose0;
      _member = _member0;
      _at = _at0;
      _amount.text = _amount.original;
      _note.text = _note.original;
    });
  }

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  static String _group(String digits) {
    final b = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) b.write(',');
      b.write(digits[i]);
    }
    return b.toString();
  }

  int? get _cents {
    final d = _amount.text.replaceAll(RegExp(r'[^0-9]'), '');
    final v = int.tryParse(d);
    return v == null || v <= 0 ? null : v * 100;
  }

  Future<void> _save() async {
    final cents = _cents;
    if (cents == null) {
      setState(() => _error = 'Enter the amount');
      return;
    }
    if (_purpose.hasMember && _member == null) {
      setState(() => _error = 'Choose the member');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await OurWalletService.add(widget.kind, widget.ref,
          purpose: _purpose,
          amountCents: cents,
          member: _purpose.hasMember ? _member : null,
          note: _note.text,
          at: _at,
          corrects: widget.correcting?.id,
          spaceMembers: widget.spaceMembers);
      pochi.drafts.clear(_k); // saved: nothing left to keep
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (OurWalletService.isOffline(e)) {
        // No internet: saved on this device; it goes out by itself when
        // the connection is back (and says so, with a tap to check it).
        await WalletOutbox.addEntry(widget.kind, widget.ref,
            purpose: _purpose,
            amountCents: cents,
            member: _purpose.hasMember ? _member : null,
            note: _note.text,
            at: _at,
            corrects: widget.correcting?.id,
            spaceMembers: widget.spaceMembers);
        pochi.drafts.clear(_k);
        if (mounted) {
          showToast(context,
              'Saved on this device — it’s added for everyone when you’re back online',
              type: ToastType.info);
          Navigator.pop(context, false);
        }
        return;
      }
      if (mounted) {
        setState(() => _error =
            e is WalletApiError ? e.message : "Couldn't save — try again");
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String get _memberLabel => switch (_purpose) {
        WalletPurpose.contribution => 'Who put it in',
        WalletPurpose.advance => 'Who paid',
        WalletPurpose.refund => 'Refunded to',
        WalletPurpose.loan => 'Lent to',
        WalletPurpose.repayment => 'Who repaid',
        _ => 'Member',
      };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final willAsk = _purpose.needsTheirOk && _member != null && _member != widget.me;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.correcting == null ? 'Add to Our Wallet Diary' : 'Correct entry',
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
            // A paper receipt in hand: photograph it (or pick the file) and
            // the entry fills itself in.
            Wrap(spacing: 4, children: [
            if (receiptReaderAvailable || kIsWeb)
              TextButton.icon(
                  onPressed: _reading || _saving ? null : _fillFromReceipt,
                  icon: _reading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : Icon(receiptCameraAvailable || kIsWeb
                          ? Icons.photo_camera_outlined
                          : Icons.receipt_long_outlined),
                  label: Text(_reading ? 'Reading the receipt…' : 'Scan a receipt'),
                ),
              // A money SMS that was copied: one tap.
              TextButton.icon(
                onPressed: _reading || _saving ? null : _fillFromCopied,
                icon: const Icon(Icons.content_paste_rounded),
                label: const Text('Paste SMS'),
              ),
            ]),
            if (_dupOn != null)
              Container(
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFB300).withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(Radii.md),
                ),
                child: Row(children: [
                  const Icon(Icons.content_copy_rounded, size: 18, color: Color(0xFFB26A00)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                        'This receipt looks already recorded ($_dupOn) — check before saving it again',
                        style: const TextStyle(fontSize: 13)),
                  ),
                ]),
              ),
            if (widget.prefill != null && !_restored)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('Filled in from the receipt — check it, then save',
                    style: TextStyle(color: scheme.primary, fontSize: 13)),
              ),
            if (_restored)
              Row(children: [
                Icon(Icons.history_rounded, size: 16, color: scheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text('Your unsaved entry is back, as you left it',
                      style: TextStyle(color: scheme.primary, fontSize: 13)),
                ),
                TextButton(onPressed: _startOver, child: const Text('Start over')),
              ]),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final p in WalletPurpose.values)
                ChoiceChip(
                  label: Text(p.label),
                  selected: _purpose == p,
                  selectedColor: widget.accent.withValues(alpha: 0.2),
                  onSelected: (_) => _pickPurpose(p),
                ),
            ]),
            const SizedBox(height: 14),
            TextField(
              controller: _amount,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9,]')),
                TextInputFormatter.withFunction((old, v) {
                  final digits = v.text.replaceAll(',', '');
                  if (digits.isEmpty) return v.copyWith(text: '');
                  final t = _group(digits);
                  return TextEditingValue(
                      text: t, selection: TextSelection.collapsed(offset: t.length));
                }),
              ],
              decoration: const InputDecoration(
                  labelText: 'Amount', suffixText: 'TZS', border: OutlineInputBorder()),
            ),
            if (_purpose.hasMember) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                initialValue: widget.members.contains(_member) ? _member : null,
                decoration: InputDecoration(
                    labelText: _memberLabel, border: const OutlineInputBorder()),
                items: [
                  for (final m in widget.members)
                    DropdownMenuItem(value: m, child: Text(widget.nameOf(m))),
                ],
                onChanged: _pickMember,
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _note,
              maxLength: 200,
              decoration: const InputDecoration(
                  labelText: 'Note (what it was for)', border: OutlineInputBorder()),
            ),
            OutlinedButton.icon(
              onPressed: () async {
                final d = await showDatePicker(
                  context: context,
                  initialDate: _at,
                  firstDate: DateTime(2020),
                  lastDate: DateTime.now().add(const Duration(days: 1)),
                );
                if (d != null) _pickDate(DateTime(d.year, d.month, d.day, 12));
              },
              icon: const Icon(Icons.event_rounded),
              label: Text('${_at.day}/${_at.month}/${_at.year}'),
            ),
            if (willAsk) ...[
              const SizedBox(height: 10),
              Text(
                '${widget.nameOf(_member)} will be asked to confirm — it counts once they agree.',
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
              ),
            ],
            const SizedBox(height: 8),
            Row(children: [
              Icon(Icons.lock_rounded, size: 14, color: scheme.outline),
              const SizedBox(width: 6),
              Expanded(
                child: Text('Locked before it leaves your phone — only members can read it.',
                    style: TextStyle(color: scheme.outline, fontSize: 12)),
              ),
            ]),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: TextStyle(color: scheme.error)),
            ],
            const SizedBox(height: 14),
            FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(widget.correcting == null ? 'Save entry' : 'Save correction'),
            ),
          ],
        ),
      ),
    );
  }
}
