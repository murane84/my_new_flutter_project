import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';

import 'biometric_service.dart';
import 'heart_lock.dart';
import 'password_check.dart';

/// The second lock on Aluta's private places: the Wallet Diary
/// ([instance]: My Wallet Diary, a chat's or group's Our Wallet Diary) and
/// Our Space ([space]). A phone picked up while Aluta is open can't slip
/// into someone's money or a couple's space.
///
/// * With quick unlock on (the app's fingerprint sign-in) it's the device
///   check (fingerprint / face / phone PIN / Windows Hello), with the
///   password one tap away. Without it — no phone lock, quick unlock off,
///   or the web app — it's the Aluta password ([PasswordCheck]: the
///   server, or this device's own check when offline).
/// * One unlock covers every wallet while one stays on screen, and for
///   [grace] after (hopping to a chat and back doesn't ask again).
/// * On a phone it locks again the moment Aluta goes to the background;
///   on the web and computers when away longer than [grace] (a tab switch
///   or a minimise is everyday there). Locking closes any form a wallet
///   had open on top of it (its draft is kept).
/// * Our Wallet Diary inside Our Space isn't asked again: opening the Space
///   already asked.
class WalletLock with WidgetsBindingObserver {
  WalletLock._(this.name);
  final String name;

  static final WalletLock instance = WalletLock._('wallet');
  static final WalletLock space = WalletLock._('space');

  /// Watches the app's navigator: which sheets / dialogs a wallet opened
  /// (closed when it locks). Set on MaterialApp.navigatorObservers.
  static final NavigatorObserver observer = _WalletRoutes();

  static const Duration grace = Duration(minutes: 2);

  /// Bumped on every unlock / relock; the covers listen.
  final ValueNotifier<int> epoch = ValueNotifier<int>(0);

  bool _open = false;
  DateTime? _openUntil;
  int _visible = 0;
  bool _observing = false;
  Future<bool>? _asking;

  /// The last answer to "fingerprint / PIN (true) or password (false)?",
  /// null until first asked, so a cover can draw its first frame and say
  /// the right thing without waiting.
  static bool? usesDeviceCached;

  void _observe() {
    // An old password (changed elsewhere) opened it while offline-checked:
    // the server said no, so both locks shut again.
    PasswordCheck.onRevoked ??= () {
      instance.relock();
      space.relock();
    };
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

  /// Fingerprint / face / phone PIN (quick unlock on, a device that can),
  /// or else the account password.
  static Future<bool> usesDevice() async {
    final r = await BiometricService.instance.isEnabled() &&
        await BiometricService.instance.isAvailable();
    usesDeviceCached = r;
    return r;
  }

  /// True when it may open: already open, or the person just passed the
  /// check. One prompt at a time. [password]: the password even where the
  /// device check is on ("Use password"). [passwordAfterDevice]: a
  /// cancelled / failed device check goes on to the password box (Our
  /// Space, which has no locked page with its own "Use password").
  Future<bool> ensureUnlocked(BuildContext context, String reason,
      {bool password = false, bool passwordAfterDevice = false}) async {
    _observe();
    if (isOpen) return true;
    final device = !password && await usesDevice();
    if (!context.mounted) return false;
    final ask = _asking ??= (device
            ? _deviceThenMaybePassword(context, reason, passwordAfterDevice)
            : _askPassword(context, reason))
        .whenComplete(() => _asking = null);
    final ok = await ask;
    if (ok) {
      _open = true;
      _openUntil = DateTime.now().add(grace);
      epoch.value++;
      _opened();
    }
    return ok;
  }

  static Future<bool> _deviceThenMaybePassword(
      BuildContext context, String reason, bool thenPassword) async {
    if (await BiometricService.instance.authenticate(reason)) return true;
    if (!thenPassword || !context.mounted) return false;
    return _askPassword(context, reason);
  }

  static Future<bool> _askPassword(BuildContext context, String reason) async {
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _PasswordCheckDialog(reason: reason),
    );
    return ok == true;
  }

  final List<VoidCallback> _whenOpen = [];

  /// Run [f] now if it's open, else right after the next unlock: a receipt
  /// or money text handed to the Wallet Diary is read only once it's open
  /// (a Diary kept, hidden, under the lock would otherwise start reading it
  /// on top of the locked page).
  void whenOpen(VoidCallback f) {
    if (isOpen) {
      f();
    } else {
      _whenOpen.add(f);
    }
  }

  void _opened() {
    if (_whenOpen.isEmpty) return;
    final run = List<VoidCallback>.of(_whenOpen);
    _whenOpen.clear();
    for (final f in run) {
      try {
        f();
      } catch (_) {}
    }
  }

  /// The launch lock just passed: a wallet or Our Space opened straight
  /// away (a receipt shared in, a notification) doesn't ask twice — for 30
  /// seconds only.
  void noteAppUnlocked() {
    _observe();
    _open = true;
    _openUntil = DateTime.now().add(const Duration(seconds: 30));
    epoch.value++;
    _opened();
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

  /// Signing out / deleting the account: both locks shut, nothing waiting,
  /// no offline password check left on the device.
  static Future<void> forgetAll() async {
    instance._whenOpen.clear();
    instance.relock();
    space.relock();
    await PasswordCheck.forget();
  }

  void relock() {
    if (this == instance) _WalletRoutes.closeWalletForms();
    if (!_open && _openUntil == null) return;
    _open = false;
    _openUntil = null;
    epoch.value++;
  }

  DateTime? _awayAt;

  static bool get _phone =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // `inactive` also fires for the fingerprint sheet itself; only a real
    // trip to the background counts.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      if (_phone) {
        relock();
      } else {
        _awayAt ??= DateTime.now();
      }
    } else if (state == AppLifecycleState.resumed) {
      final away = _awayAt;
      _awayAt = null;
      if (away != null && DateTime.now().difference(away) > grace) relock();
    }
  }
}

/// Which routes on the app's navigator belong to an open wallet: the pages
/// its gates sit on, and the sheets / dialogs pushed straight on top of
/// those (and on top of those). When the wallet locks, those sheets close —
/// an entry form isn't left showing over the locked page. Anything else
/// (a chat, Profile) is never touched.
class _WalletRoutes extends NavigatorObserver {
  static final Map<Route<dynamic>, int> _gateRoutes = {};
  static final List<Route<dynamic>> _forms = [];

  static void addGate(Route<dynamic> r) =>
      _gateRoutes[r] = (_gateRoutes[r] ?? 0) + 1;

  static void removeGate(Route<dynamic> r) {
    final n = (_gateRoutes[r] ?? 1) - 1;
    if (n <= 0) {
      _gateRoutes.remove(r);
    } else {
      _gateRoutes[r] = n;
    }
  }

  static void closeWalletForms() {
    for (final r in _forms.reversed.toList()) {
      try {
        if (r.isActive) r.navigator?.removeRoute(r);
      } catch (_) {}
    }
    _forms.clear();
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PopupRoute &&
        previousRoute != null &&
        (_gateRoutes.containsKey(previousRoute) ||
            _forms.contains(previousRoute))) {
      _forms.add(route);
    }
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _forms.remove(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _forms.remove(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute != null && _forms.remove(oldRoute) && newRoute != null) {
      _forms.add(newRoute);
    }
  }
}

/// Shows [child] only while the wallet lock is open; otherwise a calm locked
/// page with Unlock (and "Use password" where the fingerprint is used).
/// With [prompt] it asks by itself when it comes on screen and when Aluta
/// comes back from the background (off for the page drawn under a swiping
/// finger). While it shows, Android keeps the screen out of screenshots and
/// the recent-apps preview.
class WalletGate extends StatefulWidget {
  final Widget child;
  final bool prompt;
  final String reason;
  final String title;
  final VoidCallback? onBack;
  /// [WalletLock.instance], or [WalletLock.space] for Our Space's own
  /// wallet: open while the Space is (no second ask), asked again only
  /// after the Space locked (Aluta went to the background).
  final WalletLock? lock;
  /// Keep the screen out of screenshots while it shows (wallets: yes; Our
  /// Space as a whole: no — couples keep their moments).
  final bool secure;
  /// The locked page paints its own background (a whole page, like Our
  /// Space, rather than a panel inside one).
  final bool opaque;
  /// Asks only while this is true (the Wallet Diary section is the one in
  /// view): a gate kept, or redrawn during a move to another section, never
  /// pops its prompt over Glow or Harmony.
  final bool Function()? askWhile;
  /// The prompt was cancelled (or failed): go back where you were, instead
  /// of staying on the locked page.
  final VoidCallback? onCancel;
  const WalletGate({
    super.key,
    required this.child,
    this.prompt = true,
    this.reason = 'Open Wallet Diary',
    this.title = 'Your Wallet Diary is locked',
    this.onBack,
    this.lock,
    this.secure = true,
    this.opaque = false,
    this.askWhile,
    this.onCancel,
  });

  @override
  State<WalletGate> createState() => _WalletGateState();
}

class _WalletGateState extends State<WalletGate> with WidgetsBindingObserver {
  late final WalletLock _lock = widget.lock ?? WalletLock.instance;
  bool? _device = WalletLock.usesDeviceCached;
  bool _checked = false;
  bool _wasAway = false;
  bool _shown = false;
  bool _secure = false;
  Route<dynamic>? _route;

  @override
  void initState() {
    super.initState();
    _lock.enter();
    _lock.epoch.addListener(_changed);
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Only the Wallet Diary's own gates mark their page: Our Space's wallet
    // section sits on the Space's page, whose other sheets (the diary, a
    // letter) aren't wallet forms.
    final r = _lock == WalletLock.instance ? ModalRoute.of(context) : null;
    if (r != _route) {
      if (_route != null) _WalletRoutes.removeGate(_route!);
      _route = r;
      if (r != null) _WalletRoutes.addGate(r);
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(WalletGate old) {
    super.didUpdateWidget(old);
    // The page that was drawn under a swiping finger became the page.
    if (!old.prompt && widget.prompt && _checked && !_lock.isOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ask());
    }
  }

  Future<void> _check() async {
    final d = await WalletLock.usesDevice();
    if (!mounted) return;
    setState(() {
      _device = d;
      _checked = true;
    });
    if (!_lock.isOpen && widget.prompt) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ask());
    }
  }

  Future<void> _ask({bool password = false}) async {
    if (!mounted || _lock.isOpen) return;
    if (widget.askWhile?.call() == false) return; // not the section in view
    if (ModalRoute.of(context)?.isCurrent == false) return; // something's over it
    final ok =
        await _lock.ensureUnlocked(context, widget.reason, password: password);
    if (ok || !mounted || _lock.isOpen) return;
    if (widget.askWhile?.call() == false) return; // already moved away
    widget.onCancel?.call();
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
      // After WalletLock has decided whether this trip locked it.
      if (widget.prompt) Future.microtask(_ask);
    }
  }

  /// Android: no screenshots / recent-apps preview while a wallet shows
  /// (counted with the secret hearts' own, so neither turns the other off).
  void _setSecure(bool on) {
    if (on == _secure) return;
    _secure = on;
    if (on) {
      HeartLock.instance.noteOpened();
    } else {
      HeartLock.instance.noteClosed();
    }
  }

  @override
  void dispose() {
    _setSecure(false);
    if (_route != null) _WalletRoutes.removeGate(_route!);
    WidgetsBinding.instance.removeObserver(this);
    _lock.epoch.removeListener(_changed);
    _lock.leave();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final locked = !_lock.isOpen;
    // Any wallet on screen, even the one under a swiping finger.
    _setSecure(widget.secure && !locked);
    // Not open and not yet sure which check: nothing for a moment.
    if (locked && !_checked && _device == null) return const SizedBox.expand();
    if (!locked) _shown = true;
    // Never shown yet: not even built, so nothing in it (a shared receipt
    // waiting to be read) starts before the unlock. Shown before and locked
    // again (Aluta went to the background): kept, hidden, so the place in
    // the list is still there after the unlock.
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
    final device = _device == true;
    return Material(
      type: widget.opaque ? MaterialType.canvas : MaterialType.transparency,
      color: widget.opaque ? scheme.surface : null,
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
              Text(widget.title,
                  textAlign: TextAlign.center,
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text(
                  device
                      ? 'Your fingerprint, face or phone PIN opens it.'
                      : 'Your Ozily password opens it.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.onSurfaceVariant)),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _ask,
                icon: Icon(
                    device ? Icons.fingerprint_rounded : Icons.password_rounded),
                label: const Text('Unlock'),
              ),
              if (device) ...[
                const SizedBox(height: 6),
                TextButton(
                    onPressed: () => _ask(password: true),
                    child: const Text('Use password')),
              ],
              if (widget.onBack != null) ...[
                const SizedBox(height: 2),
                TextButton(onPressed: widget.onBack, child: const Text('Not now')),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The password box: checked by the server (or this device's own check
/// offline); wrong tries say so here and are limited.
class _PasswordCheckDialog extends StatefulWidget {
  final String reason;
  const _PasswordCheckDialog({required this.reason});

  @override
  State<_PasswordCheckDialog> createState() => _PasswordCheckDialogState();
}

class _PasswordCheckDialogState extends State<_PasswordCheckDialog> {
  final _ctrl = TextEditingController();
  bool _busy = false;
  bool _hide = true;
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final pw = _ctrl.text;
    if (pw.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final why = await PasswordCheck.verify(pw);
    if (!mounted) return;
    if (why == null) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _busy = false;
      _error = why;
      _ctrl.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      icon: const Icon(Icons.lock_rounded),
      title: Text(widget.reason),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(kIsWeb || WalletLock.usesDeviceCached == true
                ? 'Enter your Ozily password.'
                : 'Enter your Ozily password. (Turn on quick unlock in '
                    'Profile to use your fingerprint or phone PIN instead.)'),
            const SizedBox(height: 14),
            TextField(
              controller: _ctrl,
              autofocus: true,
              obscureText: _hide,
              enabled: !_busy,
              autofillHints: const [AutofillHints.password],
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: 'Password',
                errorText: _error,
                errorMaxLines: 3,
                suffixIcon: IconButton(
                  tooltip: _hide ? 'Show' : 'Hide',
                  icon: Icon(_hide
                      ? Icons.visibility_rounded
                      : Icons.visibility_off_rounded),
                  onPressed: () => setState(() => _hide = !_hide),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Unlock'),
        ),
      ],
    );
  }
}
