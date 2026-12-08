import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';

import '../screens/api_service.dart';
import 'biometric_service.dart';

/// A second lock on the Wallet Diary: fingerprint / face / device PIN /
/// Windows Hello before My Wallet Diary, or a chat's or group's Our Wallet
/// Diary, shows anything, the same check that opens Our Space. A phone
/// picked up while Aluta is open can't slip into someone's money.
///
/// * With quick unlock on (the app's fingerprint sign-in) it's the device
///   check; without it — no phone lock, quick unlock off, or the web app —
///   it's the Aluta account password, checked by the server.
/// * One unlock covers every wallet while one stays on screen, and for
///   [grace] after leaving it (hopping to a chat and back doesn't ask again).
/// * On a phone everything locks again the moment Aluta goes to the
///   background. On the web and the computer apps, a tab switch or a
///   minimise is everyday: it locks when away longer than [grace].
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

  /// The last answer to "fingerprint / PIN (true) or password (false)?",
  /// null until first asked, so a cover can draw its first frame and say
  /// the right thing without waiting.
  bool? usesDeviceCached;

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

  /// Fingerprint / face / phone PIN (quick unlock on, a device that can),
  /// or else the account password.
  Future<bool> usesDevice() async {
    _observe();
    final r = await BiometricService.instance.isEnabled() &&
        await BiometricService.instance.isAvailable();
    usesDeviceCached = r;
    return r;
  }

  /// True when the wallet may show: already open, or the person just passed
  /// the check. One prompt at a time. [context] shows the password box.
  Future<bool> ensureUnlocked(BuildContext context,
      [String reason = 'Open Wallet Diary']) async {
    if (isOpen) return true;
    final device = await usesDevice();
    if (!context.mounted) return false;
    final ask = _asking ??= (device
            ? BiometricService.instance.authenticate(reason)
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

  final List<VoidCallback> _whenOpen = [];

  /// Run [f] now if the wallet is open, else right after the next unlock:
  /// a receipt or money text handed to the Wallet Diary is read only once
  /// it's open (a Diary kept, hidden, under the lock would otherwise start
  /// reading it on top of the locked page).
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

  /// The launch lock just passed: a wallet opened straight away (a receipt
  /// shared into Aluta while it was closed) doesn't ask twice.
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

  static Future<bool> _askPassword(BuildContext context, String reason) async {
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _PasswordCheck(reason: reason),
    );
    return ok == true;
  }

  /// Signing out: locked, and nothing waiting to be read.
  void forget() {
    _whenOpen.clear();
    relock();
  }

  void relock() {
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
  bool? _device = WalletLock.instance.usesDeviceCached;
  bool _checked = false;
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

  @override
  void didUpdateWidget(WalletGate old) {
    super.didUpdateWidget(old);
    // The page that was drawn under a swiping finger became the page.
    if (!old.prompt && widget.prompt && _checked && !_lock.isOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ask());
    }
  }

  Future<void> _check() async {
    final d = await _lock.usesDevice();
    if (!mounted) return;
    setState(() {
      _device = d;
      _checked = true;
    });
    if (!_lock.isOpen && widget.prompt) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ask());
    }
  }

  Future<void> _ask() async {
    if (!mounted || _lock.isOpen) return;
    if (ModalRoute.of(context)?.isCurrent == false) return; // something's over it
    await _lock.ensureUnlocked(context, widget.reason);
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

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _lock.epoch.removeListener(_changed);
    _lock.leave();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final locked = !_lock.isOpen;
    // Not open and not yet sure which check: nothing for a moment.
    if (locked && !_checked && _device == null) return const SizedBox.expand();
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
              Text(
                  _device == true
                      ? 'Your fingerprint, face or phone PIN opens it.'
                      : 'Your Aluta password opens it.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.onSurfaceVariant)),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _ask,
                icon: Icon(_device == true
                    ? Icons.fingerprint_rounded
                    : Icons.password_rounded),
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

/// The password box for the wallet lock: checked by the server, wrong
/// tries say so here (and are limited there).
class _PasswordCheck extends StatefulWidget {
  final String reason;
  const _PasswordCheck({required this.reason});

  @override
  State<_PasswordCheck> createState() => _PasswordCheckState();
}

class _PasswordCheckState extends State<_PasswordCheck> {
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
    final r = await ApiService().confirmPassword(pw);
    if (!mounted) return;
    if (r['success'] == true) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _busy = false;
      _error = '${r['message'] ?? "That password isn't right."}';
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
            const Text(kIsWeb
                ? 'Enter your Aluta password.'
                : 'Enter your Aluta password. (Turn on quick unlock in '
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
