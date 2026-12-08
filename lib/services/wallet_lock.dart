import 'package:flutter/material.dart';

import 'biometric_service.dart';

/// A second lock on the Wallet Diary: fingerprint / face / device PIN /
/// Windows Hello before My Wallet Diary, or a chat's or group's Our Wallet
/// Diary, shows anything, the same check that opens Our Space. A phone
/// picked up while Aluta is open can't slip into someone's money.
///
/// * On only while quick unlock (the app's fingerprint sign-in) is on, like
///   Our Space, so nobody without a device lock is ever locked out.
/// * One unlock covers every wallet while one stays on screen, and for
///   [grace] after leaving it (hopping to a chat and back doesn't ask again).
/// * Everything locks again the moment Aluta goes to the background.
/// * Our Wallet Diary inside Our Space isn't asked again: opening the Space
///   already asked.
class WalletLock with WidgetsBindingObserver {
  WalletLock._();
  static final WalletLock instance = WalletLock._();

  static const Duration grace = Duration(minutes: 2);

  /// Bumped on every unlock / relock; the covers listen.
  final ValueNotifier<int> epoch = ValueNotifier<int>(0);

  bool _open = false;
  DateTime? _openUntil;
  int _visible = 0;
  bool _observing = false;
  Future<bool>? _asking;

  /// The last answer to "is the lock on?" (null until first asked), so a
  /// cover can draw its first frame without waiting.
  bool? requiredCached;

  void _observe() {
    if (_observing) return;
    _observing = true;
    try {
      WidgetsBinding.instance.addObserver(this);
    } catch (_) {}
  }

  bool get isOpen =>
      _open &&
      (_visible > 0 ||
          (_openUntil != null && DateTime.now().isBefore(_openUntil!)));

  Future<bool> isRequired() async {
    _observe();
    final r = await BiometricService.instance.isEnabled();
    requiredCached = r;
    return r;
  }

  /// True when the wallet may show: the lock is off, already open, or the
  /// person just passed the check. One prompt at a time.
  Future<bool> ensureUnlocked([String reason = 'Open Wallet Diary']) async {
    if (!await isRequired() || isOpen) return true;
    final ask = _asking ??= BiometricService.instance
        .authenticate(reason)
        .whenComplete(() => _asking = null);
    final ok = await ask;
    if (ok) {
      _open = true;
      _openUntil = DateTime.now().add(grace);
      epoch.value++;
    }
    return ok;
  }

  /// The launch lock just passed: a wallet opened straight away (a receipt
  /// shared into Aluta while it was closed) doesn't ask twice.
  void noteAppUnlocked() {
    _observe();
    _open = true;
    _openUntil = DateTime.now().add(const Duration(seconds: 30));
    epoch.value++;
  }

  void enter() {
    // An unlock whose grace ran out stays out: a wallet coming on screen
    // later doesn't bring it back.
    if (!isOpen) _open = false;
    _visible++;
  }

  void leave() {
    if (_visible > 0) _visible--;
    if (_visible == 0 && _open) _openUntil = DateTime.now().add(grace);
  }

  void relock() {
    if (!_open && _openUntil == null) return;
    _open = false;
    _openUntil = null;
    epoch.value++;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // `inactive` also fires for the fingerprint sheet itself; only a real
    // trip to the background locks.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      relock();
    }
  }
}

/// Shows [child] only while [WalletLock] is open; otherwise a calm locked
/// page with Unlock. With [prompt] it asks by itself when it comes on screen
/// and when Aluta comes back from the background (off for the page drawn
/// under a swiping finger).
class WalletGate extends StatefulWidget {
  final Widget child;
  final bool prompt;
  final String reason;
  final VoidCallback? onBack;
  const WalletGate({
    super.key,
    required this.child,
    this.prompt = true,
    this.reason = 'Open Wallet Diary',
    this.onBack,
  });

  @override
  State<WalletGate> createState() => _WalletGateState();
}

class _WalletGateState extends State<WalletGate> with WidgetsBindingObserver {
  final _lock = WalletLock.instance;
  bool? _required = WalletLock.instance.requiredCached;
  bool _wasAway = false;
  bool _shown = false;

  @override
  void initState() {
    super.initState();
    _lock.enter();
    _lock.epoch.addListener(_changed);
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _check() async {
    final r = await _lock.isRequired();
    if (!mounted) return;
    if (r != _required) setState(() => _required = r);
    if (r && !_lock.isOpen && widget.prompt) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ask());
    }
  }

  Future<void> _ask() async {
    if (!mounted || _lock.isOpen) return;
    if (ModalRoute.of(context)?.isCurrent == false) return; // something's over it
    await _lock.ensureUnlocked(widget.reason);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _wasAway = true;
    } else if (state == AppLifecycleState.resumed && _wasAway) {
      // Back from the background (not from the fingerprint sheet itself,
      // which only passes through `inactive`).
      _wasAway = false;
      if (widget.prompt && _required == true) _ask();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _lock.epoch.removeListener(_changed);
    _lock.leave();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = _required;
    if (r == null) return const SizedBox.expand();
    final locked = r && !_lock.isOpen;
    if (!locked) _shown = true;
    // Never shown yet: not even built, so nothing in it (a shared receipt
    // waiting to be read) starts before the unlock. Shown before and locked
    // again (Aluta went to the background): kept, hidden, so a half-typed
    // entry or the place in the list is still there after the unlock.
    if (!_shown) return _cover(context);
    return Stack(children: [
      Offstage(
        offstage: locked,
        child: TickerMode(enabled: !locked, child: widget.child),
      ),
      if (locked) _cover(context),
    ]);
  }

  Widget _cover(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      type: MaterialType.transparency,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: scheme.primary.withAlpha(28),
                ),
                child: Icon(Icons.lock_rounded, size: 34, color: scheme.primary),
              ),
              const SizedBox(height: 18),
              Text('Your Wallet Diary is locked',
                  textAlign: TextAlign.center,
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text('Your fingerprint, face or phone PIN opens it.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.onSurfaceVariant)),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _ask,
                icon: const Icon(Icons.fingerprint_rounded),
                label: const Text('Unlock'),
              ),
              if (widget.onBack != null) ...[
                const SizedBox(height: 6),
                TextButton(onPressed: widget.onBack, child: const Text('Not now')),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
