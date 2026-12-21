import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:file_picker/file_picker.dart';
import '../services/prefs_guard.dart';
import '../services/space_copy_store.dart';
import '../services/wallpapers_service.dart';
import '../services/chat_cache_store.dart';
import '../widgets/wallpaper_gallery.dart';
import '../utils/quiet_save.dart';
import '../utils/net_image.dart';
import 'package:intl_phone_field/intl_phone_field.dart';
import 'package:phone_numbers_parser/phone_numbers_parser.dart';
import 'api_service.dart';
import 'token_helper.dart' show mediaAuthHeaders;
import 'auth_page.dart';
import 'two_factor_setup_screen.dart';
import 'link_ozilane_screen.dart';
import '../services/biometric_service.dart';
import '../services/wallet_lock.dart';
import '../services/wallet_vault.dart';
import '../services/account_vault.dart';
import '../services/receipt_reader.dart';
import 'package:pochi/pochi.dart' as pochi;
import '../utils/toast_helper.dart';
import '../utils/popup_shell.dart';
import '../utils/app_config.dart';
import '../utils/emoji_field.dart';
import '../utils/readable.dart';
import '../widgets/avatar_flight.dart';
import '../widgets/photo_viewer.dart';
import '../widgets/recent_photo_picker.dart';
import '../utils/prefs_now.dart';
import 'stories/camera_capture.dart' show capturePhoto;
import '../utils/radii.dart';
import '../widgets/skeleton.dart';
import '../widgets/membership_card.dart';
import '../e2ee/seal_ingress.dart';
import '../services/personal_days.dart';

/// Profile popup: edit username / phone / password (email is fixed), or
/// permanently delete the account and wipe all data from the server. Rendered
/// as a top-anchored popup UNDER the Aluta header (never covering it), and it
/// lays fields out in columns on desktop so it fits without scrolling.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _formKey = GlobalKey<FormState>();
  final _username = TextEditingController();
  final _phone = TextEditingController();
  final _currentPw = TextEditingController();
  final _newPw = TextEditingController();
  final _confirmPw = TextEditingController();

  String _email = '';
  String _origUsername = '';
  String _origPhone = '';
  String _avatarUrl = ''; // relative (/attachments/<id>) or empty
  String _origAvatar = '';
  String _apiBase = '';
  bool _uploadingAvatar = false;
  bool _loading = true;
  bool _saving = false;
  bool _obscureCur = true;
  bool _obscureNew = true;
  bool _obscureConf = true;
  bool _bioAvailable = false;
  bool _bioOn = false;
  bool _twoFAOn = false;
  bool _mustChangePw = false;

  @override
  void initState() {
    super.initState();
    // Rebuild on any edit so the live match indicator and the Save button's
    // enabled state (only when something actually changed) stay in sync.
    for (final c in [_username, _phone, _currentPw, _newPw, _confirmPw]) {
      c.addListener(_rebuild);
    }
    AppConfig.baseUrl.then((b) {
      if (mounted) setState(() => _apiBase = b);
    });
    // Paint the saved profile + switches before the first frame (opens
    // complete), then refresh quietly.
    if (!_paintCachedSync()) _loadCached();
    _load();
    _loadBio();
    _load2fa();
    _loadClaims();
  }

  // Someone says this account's number is theirs now (a recycled SIM):
  // answered here (server routers/phone_claims.py).
  List<Map<String, dynamic>> _claims = const [];
  bool _answering = false;

  Future<void> _loadClaims() async {
    final c = await ApiService().myPhoneClaims();
    if (mounted) setState(() => _claims = c);
  }

  Future<void> _answerClaim(Map<String, dynamic> c, {required bool stillMine}) async {
    if (!stillMine) {
      final yes = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('Let the number go?'),
          content: Text('${c['phone']} leaves your account now and goes to its new '
              'owner. Everything else stays — add your current number below.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('It’s not mine any more')),
          ],
        ),
      );
      if (yes != true) return;
    }
    setState(() => _answering = true);
    final ok = await ApiService().answerPhoneClaim((c['id'] as num).toInt(), stillMine: stillMine);
    if (!mounted) return;
    setState(() => _answering = false);
    if (!ok) {
      showToast(context, 'Couldn’t send your answer. Please try again.', type: ToastType.error);
      return;
    }
    showToast(
        context,
        stillMine
            ? 'Thanks — the number stays yours while our team looks into it.'
            : 'Done — the number has moved. Add your current one below.',
        type: ToastType.success);
    if (!stillMine) _load(); // the number field is empty now
    _loadClaims();
  }

  Widget _claimCard(ColorScheme scheme) {
    final c = _claims.first;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: scheme.tertiaryContainer.withAlpha(140),
          borderRadius: BorderRadius.circular(Radii.lg),
          border: Border.all(color: scheme.tertiary.withAlpha(90)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.sim_card_alert_rounded, color: scheme.tertiary, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Text('Is ${c['phone']} still your number?',
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5)),
            ),
          ]),
          const SizedBox(height: 6),
          Text(
            'Someone signing up says it’s their number now — networks give old '
            'numbers to new people. If you still use it, say so and it stays yours.',
            style: TextStyle(fontSize: 12.5, height: 1.4, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton(
              onPressed: _answering ? null : () => _answerClaim(c, stillMine: true),
              child: const Text('Yes, it’s still mine'),
            ),
            OutlinedButton(
              onPressed: _answering ? null : () => _answerClaim(c, stillMine: false),
              child: const Text('No, not any more'),
            ),
          ]),
        ]),
      ),
    );
  }

  static const String _k2fa = 'profile_2fa_v1';
  static const String _kBioAvail = 'profile_bio_avail_v1';
  static const String _kBioOn = 'profile_bio_on_v1';

  /// Same as [_loadCached] but synchronous (prefs already in memory), so the
  /// photo, name, phone and the 2FA / quick-unlock switches are there on the
  /// very first frame instead of flicking in.
  bool _paintCachedSync() {
    final p = prefsNow;
    if (p == null) return false;
    try {
      _twoFAOn = p.getBool(_k2fa) ?? _twoFAOn;
      _bioAvailable = p.getBool(_kBioAvail) ?? _bioAvailable;
      _bioOn = p.getBool(_kBioOn) ?? _bioOn;
      final email = p.getString(_kEmail);
      final uname = p.getString(_kUsername);
      if (email == null && uname == null) return true;
      _email = email ?? _email;
      _origUsername = uname ?? _origUsername;
      _origPhone = p.getString(_kPhone) ?? _origPhone;
      _origAvatar = p.getString(_kAvatar) ?? _origAvatar;
      _avatarUrl = _origAvatar;
      if (_username.text.isEmpty) _username.text = _origUsername;
      if (_phone.text.isEmpty) _phone.text = _origPhone;
      _loading = false;
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _load2fa() async {
    final on = await ApiService().twoFactorStatus();
    if (!mounted) return;
    if (on != _twoFAOn) setState(() => _twoFAOn = on);
    prefsNow?.setBool(_k2fa, on);
  }

  Future<void> _loadBio() async {
    final avail = await BiometricService.instance.isAvailable();
    final on = await BiometricService.instance.isEnabled();
    if (mounted && (avail != _bioAvailable || on != _bioOn)) {
      setState(() {
        _bioAvailable = avail;
        _bioOn = on;
      });
    }
    prefsNow?.setBool(_kBioAvail, avail);
    prefsNow?.setBool(_kBioOn, on);
  }

  Future<void> _toggleBio(bool want) async {
    // Require a successful biometric / device-credential check to change the
    // setting either way — so a passer-by can't silently turn the lock off.
    final ok = await BiometricService.instance.authenticate(
      want
          ? 'Confirm to enable quick unlock'
          : 'Confirm to turn off quick unlock',
    );
    if (!ok) {
      if (mounted) {
        showToast(context, 'Authentication failed', type: ToastType.error);
      }
      return;
    }
    if (want) {
      await BiometricService.instance.enable(_email);
    } else {
      await BiometricService.instance.disable();
    }
    if (!mounted) return;
    setState(() => _bioOn = want);
    showToast(
      context,
      want ? 'Quick unlock enabled' : 'Quick unlock turned off',
      type: ToastType.success,
    );
  }

  String? get _fullAvatar {
    if (_avatarUrl.isEmpty) return null;
    return _avatarUrl.startsWith('http') ? _avatarUrl : '$_apiBase$_avatarUrl';
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  // True only when the user has actually changed something worth saving.
  bool get _hasChanges =>
      _username.text.trim() != _origUsername ||
      _phone.text.trim() != _origPhone ||
      _avatarUrl != _origAvatar ||
      _currentPw.text.isNotEmpty ||
      _newPw.text.isNotEmpty ||
      _confirmPw.text.isNotEmpty;

  static const String _kEmail = 'profile_email_v1';
  static const String _kUsername = 'profile_username_v1';
  static const String _kPhone = 'profile_phone_v1';
  static const String _kAvatar = 'profile_avatar_v1';

  /// Paint the last-known profile from the device instantly, so opening the
  /// page never waits on the server. [_load] then refreshes in the background.
  Future<void> _loadCached() async {
    try {
      final p = await SharedPreferences.getInstance();
      final email = p.getString(_kEmail);
      final uname = p.getString(_kUsername);
      if (email == null && uname == null) return; // nothing cached yet
      if (!mounted) return;
      setState(() {
        _email = email ?? _email;
        _origUsername = uname ?? _origUsername;
        _origPhone = p.getString(_kPhone) ?? _origPhone;
        _origAvatar = p.getString(_kAvatar) ?? _origAvatar;
        _avatarUrl = _origAvatar;
        if (_username.text.isEmpty) _username.text = _origUsername;
        if (_phone.text.isEmpty) _phone.text = _origPhone;
        _loading = false; // show the cached profile immediately
      });
    } catch (_) {}
  }

  Future<void> _load() async {
    final data = await ApiService().getUserData();
    if (!mounted) return;
    // Offline / failed fetch → keep whatever the cache already painted.
    final hasData = (data['username'] ?? data['email']) != null;
    if (!hasData) {
      if (_loading) setState(() => _loading = false);
      return;
    }
    // Only refresh a field the user hasn't started editing (cache paint may
    // have filled it), so a slow network can't clobber an in-progress edit.
    final unameUntouched = _username.text == _origUsername;
    final phoneUntouched = _phone.text == _origPhone;
    setState(() {
      _email = data['email']?.toString() ?? _email;
      _origUsername = data['username']?.toString() ?? '';
      _origPhone = data['phone']?.toString() ?? '';
      _origAvatar = data['avatar_url']?.toString() ?? '';
      _avatarUrl = _origAvatar;
      _mustChangePw = data['must_change_password'] == true;
      if (unameUntouched) _username.text = _origUsername;
      if (phoneUntouched) _phone.text = _origPhone;
      _loading = false;
    });
    // Persist for an instant paint next time (no server round-trip on open).
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_kEmail, _email);
      await p.setString(_kUsername, _origUsername);
      await p.setString(_kPhone, _origPhone);
      await p.setString(_kAvatar, _origAvatar);
    } catch (_) {}
  }

  /// Let the user pick a profile photo from the phone gallery OR browse their
  /// device storage (files) — the same two-way choice the wallpaper picker
  /// offers, so the flow feels consistent across the app.
  Future<void> _chooseAvatarSource() async {
    // Telegram-style: a sheet of my recent photos (camera first), plus
    // Aluta pictures / files / view chips.
    final pick = await showRecentPhotoPicker(context,
        title: 'Choose photo', canView: _fullAvatar != null);
    if (!mounted || pick == null) return;
    if (pick.bytes != null) {
      await _uploadAvatarBytes(
          pick.bytes!, pick.name ?? 'photo.jpg', _mimeFor(pick.name));
      return;
    }
    switch (pick.action) {
      case 'view':
        final full = _fullAvatar;
        if (full != null) {
          await showPhotoViewer(
              context, authNetworkImageProvider(full, mediaAuthHeaders(full)));
        }
      case 'aluta':
        await _pickFromGallery();
      case 'files':
        await _pickFromFiles();
      case 'camera':
        await _takeAvatarPhoto();
    }
  }

  String _mimeFor(String? name) {
    final n = (name ?? '').toLowerCase();
    if (n.endsWith('.png')) return 'image/png';
    if (n.endsWith('.webp')) return 'image/webp';
    if (n.endsWith('.gif')) return 'image/gif';
    return 'image/jpeg';
  }

  Future<void> _takeAvatarPhoto() async {
    try {
      // Aluta's own camera: works on phones, the desktop app and the web
      // (the system picker has no camera on Windows).
      final shot = await capturePhoto(context);
      if (shot == null) return;
      final bytes = await shot.readAsBytes();
      if (bytes.isEmpty || !mounted) return;
      await _uploadAvatarBytes(bytes, shot.name, _mimeFor(shot.name));
    } catch (_) {
      if (mounted) {
        showToast(context, "Couldn't open the camera", type: ToastType.error);
      }
    }
  }

  /// The "gallery" now means Aluta's own saved wallpaper pictures — a signed-in
  /// user can adopt one as their profile photo. Set as a preset url, it renders
  /// at full clarity (avatars never carry the wallpaper veil), so the clarity
  /// slider does not touch the profile picture.
  Future<void> _pickFromGallery() async {
    final base = await AppConfig.baseUrl;
    final presets = await WallpapersService.instance.load();
    if (!mounted) return;
    final scheme = Theme.of(context).colorScheme;
    final sel = _avatarUrl.startsWith('/wallpapers/')
        ? (_avatarUrl.startsWith('http') ? _avatarUrl : '$base$_avatarUrl')
        : null;
    final picked = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: scheme.surface,
          appBar: AppBar(
            backgroundColor: scheme.surface,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            titleSpacing: 0,
            title: Text('Choose a picture',
                style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 18,
                    color: scheme.onSurface)),
          ),
          body: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
            child: WallpaperGalleryGrid(
              presets: presets,
              apiBase: base,
              accent: scheme.primary,
              selectedFullUrl: sel,
              onPick: (pp) => Navigator.pop(context, pp.url),
            ),
          ),
        ),
      ),
    );
    if (!mounted || picked == null) return;
    setState(() => _avatarUrl = picked);
  }

  Future<void> _pickFromFiles() async {
    try {
      final res = await FilePicker.pickFiles(type: FileType.image);
      if (res == null || res.files.isEmpty) return;
      final f = res.files.single;
      final bytes = await f.readAsBytes();
      if (bytes.isEmpty) return;
      final ext = (f.extension ?? 'jpg').toLowerCase();
      final mime = ext == 'png'
          ? 'image/png'
          : ext == 'webp'
              ? 'image/webp'
              : ext == 'gif'
                  ? 'image/gif'
                  : 'image/jpeg';
      await _uploadAvatarBytes(bytes, f.name, mime);
    } catch (_) {
      if (mounted) {
        setState(() => _uploadingAvatar = false);
        showToast(context, 'Could not pick photo', type: ToastType.error);
      }
    }
  }

  Future<void> _uploadAvatarBytes(
      List<int> bytes, String filename, String mime) async {
    setState(() => _uploadingAvatar = true);
    final res = await ApiService()
        .uploadMedia(bytes: bytes, filename: filename, mime: mime);
    if (!mounted) return;
    setState(() => _uploadingAvatar = false);
    if (res != null && res['url'] != null) {
      setState(() => _avatarUrl = res['url'].toString());
    } else {
      showToast(context, 'Could not upload photo', type: ToastType.error);
    }
  }

  @override
  void dispose() {
    for (final c in [_username, _phone, _currentPw, _newPw, _confirmPw]) {
      c.removeListener(_rebuild);
    }
    _username.dispose();
    _phone.dispose();
    _currentPw.dispose();
    _newPw.dispose();
    _confirmPw.dispose();
    super.dispose();
  }

  bool _isPwStrong(String p) =>
      p.length >= 8 &&
      RegExp(r'[A-Z]').hasMatch(p) &&
      RegExp(r'[a-z]').hasMatch(p) &&
      RegExp(r'[0-9]').hasMatch(p);

  // Phone validity is enforced by the IntlPhoneField (per country); the full
  // E.164 value is written into _phone as the user types.

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final wantsPwChange =
        _newPw.text.isNotEmpty || _currentPw.text.isNotEmpty;
    if (wantsPwChange) {
      if (_currentPw.text.isEmpty) {
        showToast(context, 'Enter your current password to change it',
            type: ToastType.error);
        return;
      }
      if (!_isPwStrong(_newPw.text)) {
        showToast(context,
            'New password needs 8+ chars with upper, lower & number',
            type: ToastType.error);
        return;
      }
      if (_newPw.text != _confirmPw.text) {
        showToast(context, 'New passwords do not match',
            type: ToastType.error);
        return;
      }
    }

    setState(() => _saving = true);
    final res = await ApiService().updateProfile(
      username: _username.text.trim(),
      phone: _phone.text.trim(),
      avatarUrl: _avatarUrl,
      currentPassword: wantsPwChange ? _currentPw.text : null,
      // (Without spaces at the ends, as sign-up and sign-in take it — else it
      // could never be typed right again.)
      newPassword: wantsPwChange ? _newPw.text.trim() : null,
    );
    if (!mounted) return;
    setState(() => _saving = false);

    if (res['success'] == true) {
      _currentPw.clear();
      _newPw.clear();
      _confirmPw.clear();
      if (wantsPwChange && mounted) setState(() => _mustChangePw = false);
      _origUsername = _username.text.trim();
      _origPhone = _phone.text.trim();
      _origAvatar = _avatarUrl;
      // Keep the local profile cache fresh so the next open paints the new
      // values instantly (no server round-trip).
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('username', _origUsername);
        await prefs.setString(_kEmail, _email);
        await prefs.setString(_kUsername, _origUsername);
        await prefs.setString(_kPhone, _origPhone);
        await prefs.setString(_kAvatar, _origAvatar);
      } catch (_) {}
      if (!mounted) return;
      showToast(context, 'Profile updated', type: ToastType.success);
      Navigator.pop(context, true);
    } else {
      showToast(context, res['message'] ?? 'Could not update profile',
          type: ToastType.error);
    }
  }

  Future<void> _confirmDelete() async {
    final scheme = Theme.of(context).colorScheme;
    final confirmCtrl = TextEditingController();
    // A typed confirmation ("DELETE") gates the destructive action so a stray
    // tap can never wipe the account.
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final matches = confirmCtrl.text.trim().toUpperCase() == 'DELETE';
          return AlertDialog(
            icon: Icon(Icons.warning_amber_rounded,
                color: scheme.error, size: 34),
            title: const Text('Delete account?'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'This permanently deletes your account and wipes all your '
                  'messages, media and profile from the server. This cannot be '
                  'undone.',
                ),
                const SizedBox(height: 18),
                Text('Type DELETE to confirm',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurfaceVariant)),
                const SizedBox(height: 8),
                TextField(
                  controller: confirmCtrl,
                  autofocus: true,
                  textCapitalization: TextCapitalization.characters,
                  onChanged: (_) => setLocal(() {}),
                  decoration: InputDecoration(
                    hintText: 'DELETE',
                    isDense: true,
                    border: const OutlineInputBorder(),
                    focusedBorder: OutlineInputBorder(
                      borderSide: BorderSide(color: scheme.error, width: 1.5),
                    ),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              FilledButton.icon(
                icon: const Icon(Icons.delete_forever_rounded, size: 18),
                label: const Text('Delete forever'),
                style: FilledButton.styleFrom(
                  backgroundColor: scheme.error,
                  disabledBackgroundColor: scheme.error.withAlpha(60),
                ),
                onPressed: matches ? () => Navigator.pop(ctx, true) : null,
              ),
            ],
          );
        },
      ),
    );
    // (Not disposed: the dialog's field is still on screen while it fades out.)
    if (ok != true) return;

    if (!mounted) return;
    setState(() => _saving = true);
    final res = await ApiService().deleteAccount();
    if (!mounted) return;
    if (res['success'] == true) {
      // 🔒 The account is gone: its end-to-end keys, sessions, Our Space
      // keys and unlocked texts go from this device too (they live in
      // secure storage, which clearing the settings doesn't touch).
      // Another account's locked Wallet Diary on this phone stays; this
      // account's money goes with it.
      await WalletLock.forgetAll();
      final others = await WalletVault.beforeClear(lockMine: false);
      // This account's kept chats go too; another account's stay.
      final otherChats = await AccountVault.beforeClear(lockMine: false);
      try {
        await SealIngress.signOut();
      } catch (_) {}
      // Nothing of this account's money or waiting receipts stays in memory.
      pochi.Pochi.close();
      forgetSharedReceipts();
      try {
        final prefs = await SharedPreferences.getInstance();
        QuietSave.dropAll(); // nothing waiting lands after the clear
        await prefs.clear();
      } catch (_) {}
      QuietSave.dropAll();
      await ChatCacheStore.clearAll(); // this account's chats on this phone
      await SpaceCopyStore.clearAll(); // …and its Our Space copies
      // 👛 The leaving account's Wallet Diary (its file / settings copy)
      // goes too; its locked copy was taken above.
      await WalletVault.dropLeaving();
      await WalletVault.putBack(others);
      await AccountVault.putBack(otherChats);
      await PrefsGuard.renew(); // the computer's safety copy too
      await BiometricService.instance.disable();
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const AuthPage()),
        (route) => false,
      );
    } else {
      setState(() => _saving = false);
      showToast(context, res['message'] ?? 'Could not delete account',
          type: ToastType.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppPopupShell(
      title: 'Profile',
      icon: Icons.person_rounded,
      desktopMaxWidth: 1080,
      edgeToEdge: true,
      builder: (context, isWide) => _body(context, isWide),
    );
  }

  Widget _body(BuildContext context, bool isWide) {
    final scheme = Theme.of(context).colorScheme;
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(8),
        child: SkeletonProfile(),
      );
    }
    final pwMatch = _newPw.text.isNotEmpty && _newPw.text == _confirmPw.text;

    final username = _textField(
      _username,
      'Username',
      Icons.person_outline,
      validator: (v) =>
          (v == null || v.trim().isEmpty) ? 'Enter a username' : null,
      // Tap to add emojis to your display name.
      suffixIcon: emojiSuffixButton(context, _username),
    );
    final phone = _phoneField(scheme);
    final curPw = _pwField(_currentPw, 'Current password', _obscureCur,
        () => setState(() => _obscureCur = !_obscureCur), Icons.lock_outline);
    final newPw = _pwField(_newPw, 'New password', _obscureNew,
        () => setState(() => _obscureNew = !_obscureNew),
        Icons.lock_reset_outlined);
    final confPw = _pwField(_confirmPw, 'Confirm new password', _obscureConf,
        () => setState(() => _obscureConf = !_obscureConf),
        Icons.lock_reset_outlined);

    final emailTile = _ReadonlyTile(
      icon: Icons.email_outlined,
      label: 'Email (cannot be changed)',
      value: _email,
    );

    final banner = _mustChangePw
        ? Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: scheme.primary.withAlpha(22),
                borderRadius: BorderRadius.circular(Radii.lg),
                border: Border.all(color: scheme.primary.withAlpha(70)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.lock_reset_rounded,
                      color: accentInk(scheme), size: 22),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Your password was reset by an administrator. Please '
                      'set your own password below to finish securing your '
                      'account.',
                      style: TextStyle(
                          fontSize: 12.5,
                          height: 1.4,
                          color: scheme.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
          )
        : const SizedBox.shrink();

    final matchRow = _confirmPw.text.isNotEmpty
        ? Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  pwMatch ? Icons.check_circle_rounded : Icons.cancel_rounded,
                  size: 14,
                  color: pwMatch ? Colors.green : Colors.redAccent,
                ),
                const SizedBox(width: 5),
                Text(
                  pwMatch ? 'Passwords match' : 'Passwords do not match',
                  style: TextStyle(
                    fontSize: 11,
                    color: pwMatch ? Colors.green : Colors.redAccent,
                  ),
                ),
              ],
            ),
          )
        : const SizedBox.shrink();

    final saveButton = FilledButton(
      onPressed: (_saving || !_hasChanges) ? null : _save,
      style: FilledButton.styleFrom(
        backgroundColor: scheme.primary,
        disabledBackgroundColor: scheme.primary.withAlpha(60),
        padding: const EdgeInsets.symmetric(vertical: 14),
      ),
      child: _saving
          ? SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                  strokeWidth: 2.5, color: readableOn(scheme.primary)),
            )
          : const Text('Save changes'),
    );

    // The editable identity + password column (left pane on wide screens).
    List<Widget> editBlocks() => [
          if (_claims.isNotEmpty) _claimCard(scheme),
          const MembershipCard(),
          emailTile,
          const SizedBox(height: 22),
          _heading('Your details', scheme),
          const SizedBox(height: 12),
          username,
          const SizedBox(height: 14),
          phone,
          const SizedBox(height: 14),
          _birthdayTile(scheme),
          const SizedBox(height: 26),
          banner,
          _heading('Change password', scheme),
          const SizedBox(height: 4),
          Text('Leave blank to keep your current password',
              style:
                  TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          const SizedBox(height: 12),
          curPw,
          const SizedBox(height: 14),
          newPw,
          const SizedBox(height: 14),
          confPw,
          matchRow,
          const SizedBox(height: 22),
          saveButton,
        ];

    // Security + account-management column (right pane on wide screens).
    List<Widget> securityBlocks() => [
          _heading('Security', scheme),
          const SizedBox(height: 12),
          _twoFactorSection(scheme),
          const SizedBox(height: 12),
          _ozilaneSection(scheme),
          if (_bioAvailable) ...[
            const SizedBox(height: 12),
            _securitySection(scheme),
          ],
          const SizedBox(height: 26),
          _dangerZone(scheme),
        ];

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _avatarPicker(scheme),
        const SizedBox(height: 20),
        if (isWide)
          // Two columns: fill the desktop width instead of a lone narrow
          // strip — edit panel on the left, security/account on the right.
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: editBlocks(),
                ),
              ),
              const SizedBox(width: 36),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: securityBlocks(),
                ),
              ),
            ],
          )
        else ...[
          ...editBlocks(),
          const SizedBox(height: 22),
          ...securityBlocks(),
        ],
      ],
    );

    return Stack(
      children: [
        // Faint, centred logo watermark behind the profile form. Decorative
        // only — IgnorePointer so it never blocks taps, low opacity so it reads
        // as a watermark under the fields.
        Positioned.fill(
          child: IgnorePointer(
            child: Center(
              child: Opacity(
                opacity: 0.05,
                child: Image.asset(
                  'assets/images/logo.png',
                  width: MediaQuery.of(context).size.width * 0.45,
                  fit: BoxFit.contain,
                ),
              ),
            ),
          ),
        ),
        AbsorbPointer(
          absorbing: _saving,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
            child: Form(
              key: _formKey,
              child: content,
            ),
          ),
        ),
      ],
    );
  }

  Widget _avatarPicker(ColorScheme scheme) {
    final full = _fullAvatar;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          GestureDetector(
            onTap: _uploadingAvatar ? null : _chooseAvatarSource,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                // Flies in from the tapped profile pill (Telegram-style).
                AvatarFlight(
                  child: CircleAvatar(
                  radius: 42,
                  backgroundColor: scheme.primaryContainer,
                  // Web-safe + desktop-safe loader (raw CachedNetworkImage fails
                  // on Windows — no sqflite — and can't send auth on web).
                  backgroundImage: full != null
                      ? authNetworkImageProvider(full, mediaAuthHeaders(full), cacheSize: 360)
                      : null,
                  child: full == null
                      ? Text(
                          _origUsername.isNotEmpty
                              ? _origUsername[0].toUpperCase()
                              : '?',
                          style: TextStyle(
                            fontSize: 32,
                            fontWeight: FontWeight.bold,
                            color: scheme.onPrimaryContainer,
                          ),
                        )
                      : null,
                ),
                ),
                if (_uploadingAvatar)
                  Positioned.fill(
                    child: Container(
                      decoration: const BoxDecoration(
                        color: Colors.black45,
                        shape: BoxShape.circle,
                      ),
                      child: const Padding(
                        padding: EdgeInsets.all(28),
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      ),
                    ),
                  ),
                Positioned(
                  right: -2,
                  bottom: -2,
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: scheme.primary,
                      shape: BoxShape.circle,
                      border: Border.all(color: scheme.surface, width: 2),
                    ),
                    child: Icon(Icons.camera_alt_rounded,
                        size: 15, color: readableOn(scheme.primary)),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text('Tap to change photo',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
        ],
      ),
    );
  }

  static const _months = [
    'January', 'February', 'March', 'April', 'May', 'June', 'July',
    'August', 'September', 'October', 'November', 'December',
  ];

  /// Your birthday, day and month only. It stays on your account and is
  /// never shown to anyone: on the day, Ozily's opening wishes you well.
  Widget _birthdayTile(ColorScheme scheme) {
    return ValueListenableBuilder<String?>(
      valueListenable: PersonalDays.birthday,
      builder: (context, _, _) {
        final md = PersonalDays.birthdayMonthDay;
        final value = md == null ? 'Add your birthday' : '${md.$2} ${_months[md.$1 - 1]}';
        return Material(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(Radii.md),
          child: InkWell(
            borderRadius: BorderRadius.circular(Radii.md),
            onTap: () async {
              final now = DateTime.now();
              final picked = await showDatePicker(
                context: context,
                helpText: 'Your birthday (only the day and month are kept)',
                initialDate: md == null
                    ? DateTime(2000, now.month, now.day)
                    : DateTime(2000, md.$1, md.$2),
                firstDate: DateTime(1900),
                lastDate: DateTime(now.year, 12, 31),
              );
              if (picked == null) return;
              await PersonalDays.setBirthday(picked.month, picked.day);
            },
            child: Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Icon(Icons.cake_outlined,
                      size: 20, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Birthday · only you see it',
                            style: TextStyle(
                                fontSize: 11,
                                color: scheme.onSurfaceVariant)),
                        const SizedBox(height: 2),
                        Text(value,
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: md == null
                                    ? FontWeight.w500
                                    : FontWeight.w600,
                                color: md == null
                                    ? scheme.onSurfaceVariant
                                    : scheme.onSurface)),
                      ],
                    ),
                  ),
                  if (md != null)
                    IconButton(
                      tooltip: 'Remove',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.close_rounded,
                          size: 18, color: scheme.onSurfaceVariant),
                      onPressed: () => PersonalDays.setBirthday(null, null),
                    )
                  else
                    Icon(Icons.chevron_right_rounded,
                        size: 20, color: scheme.onSurfaceVariant),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _heading(String t, ColorScheme scheme) => Text(
        t,
        style: TextStyle(fontWeight: FontWeight.w700, color: scheme.onSurface),
      );

  // International phone field (country picker → E.164). Pre-filled from the
  // saved number; writes the full E.164 value into [_phone] on change.
  Widget _phoneField(ColorScheme scheme) {
    String country = 'TZ';
    String nsn = '';
    final orig = _origPhone.trim();
    if (orig.isNotEmpty) {
      try {
        final p = PhoneNumber.parse(orig);
        country = p.isoCode.name;
        nsn = p.nsn;
      } catch (_) {
        nsn = orig.replaceAll('+', '');
      }
    }
    return IntlPhoneField(
      initialCountryCode: country,
      initialValue: nsn,
      disableLengthCheck: false,
      decoration: InputDecoration(
        labelText: 'Phone number',
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(Radii.md)),
      ),
      onChanged: (phone) => _phone.text = phone.completeNumber,
      invalidNumberMessage: 'Enter a valid phone number',
    );
  }

  Widget _textField(
    TextEditingController c,
    String label,
    IconData icon, {
    TextInputType? keyboardType,
    String? Function(String?)? validator,
    Widget? suffixIcon,
  }) {
    return TextFormField(
      controller: c,
      keyboardType: keyboardType,
      validator: validator,
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon),
        border: const OutlineInputBorder(),
        suffixIcon: suffixIcon,
      ),
    );
  }

  Widget _pwField(TextEditingController c, String label, bool obscure,
      VoidCallback toggle, IconData icon) {
    return TextFormField(
      controller: c,
      obscureText: obscure,
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon),
        border: const OutlineInputBorder(),
        suffixIcon: IconButton(
          icon: Icon(obscure ? Icons.visibility_off : Icons.visibility),
          onPressed: toggle,
        ),
      ),
    );
  }

  /// Link an Ozilane Key phone for passwordless sign-in and lockout-proof
  /// password recovery — approve on the phone, no email or SMS needed.
  Widget _ozilaneSection(ColorScheme scheme) {
    return InkWell(
      borderRadius: BorderRadius.circular(Radii.lg),
      onTap: _saving
          ? null
          : () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const LinkOzilaneScreen()),
              ),
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withAlpha(90),
          borderRadius: BorderRadius.circular(Radii.lg),
          border: Border.all(color: scheme.primary.withAlpha(60)),
        ),
        child: Row(
          children: [
            Icon(Icons.phonelink_lock_rounded, color: accentInk(scheme)),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Ozilane Key',
                      style: TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 14)),
                  const SizedBox(height: 2),
                  Text(
                    'Link your phone to sign in or reset your password by '
                    'approving on it — no email or SMS.',
                    style: TextStyle(
                        fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  /// Authenticator-based 2FA + password recovery. Tapping opens the setup
  /// screen (QR enrollment / turn off). Always shown, since it's the recovery
  /// path for a forgotten password.
  Widget _twoFactorSection(ColorScheme scheme) {
    return InkWell(
      borderRadius: BorderRadius.circular(Radii.lg),
      onTap: _saving
          ? null
          : () async {
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const TwoFactorSetupScreen(),
                ),
              );
              // Refresh the on/off badge after returning.
              _load2fa();
            },
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withAlpha(90),
          borderRadius: BorderRadius.circular(Radii.lg),
          border: Border.all(color: scheme.primary.withAlpha(60)),
        ),
        child: Row(
          children: [
            Icon(Icons.shield_outlined, color: accentInk(scheme)),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Two-factor & password recovery',
                      style: TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 14)),
                  const SizedBox(height: 2),
                  Text(
                    _twoFAOn
                        ? 'On — you can reset a forgotten password with your '
                            'authenticator code.'
                        : 'Set up an authenticator app so you can recover your '
                            'account if you forget your password.',
                    style: TextStyle(
                        fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: _twoFAOn
                    ? Colors.green.withAlpha(40)
                    : scheme.primary.withAlpha(28),
                borderRadius: BorderRadius.circular(Radii.xl),
              ),
              child: Text(
                _twoFAOn ? 'On' : 'Set up',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: _twoFAOn ? Colors.green.shade700 : scheme.primary,
                ),
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.chevron_right_rounded,
                color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  Widget _securitySection(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 4, 6, 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withAlpha(90),
        borderRadius: BorderRadius.circular(Radii.lg),
        border: Border.all(color: scheme.primary.withAlpha(60)),
      ),
      child: Row(
        children: [
          Icon(Icons.fingerprint_rounded, color: accentInk(scheme)),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Fingerprint / Face unlock',
                    style:
                        TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                const SizedBox(height: 2),
                Text(
                  'Lock Ozily and sign in with biometrics or your device PIN. '
                  'Your password is never stored on this device.',
                  style:
                      TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          Switch(
            value: _bioOn,
            onChanged: _saving ? null : (v) => _toggleBio(v),
          ),
        ],
      ),
    );
  }

  Widget _dangerZone(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withAlpha(60),
        borderRadius: BorderRadius.circular(Radii.lg),
        border: Border.all(color: scheme.error.withAlpha(90)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Danger zone',
              style: TextStyle(
                  fontWeight: FontWeight.w700, color: scheme.error)),
          const SizedBox(height: 6),
          Text(
            'Deleting your account removes your profile, messages and media '
            'from the server permanently.',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: FilledButton.tonalIcon(
              onPressed: _saving ? null : _confirmDelete,
              icon: const Icon(Icons.delete_forever_rounded, size: 20),
              label: const Text('Delete account'),
              style: FilledButton.styleFrom(
                backgroundColor: scheme.error.withAlpha(28),
                foregroundColor: scheme.error,
                padding: const EdgeInsets.symmetric(vertical: 13),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(Radii.md),
                  side: BorderSide(color: scheme.error.withAlpha(120)),
                ),
                textStyle: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ReadonlyTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  const _ReadonlyTile(
      {required this.icon, required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(Radii.md),
      ),
      child: Row(
        children: [
          Icon(icon, size: 20, color: scheme.onSurfaceVariant),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: TextStyle(
                        fontSize: 11, color: scheme.onSurfaceVariant)),
                const SizedBox(height: 2),
                Text(value.isEmpty ? '—' : value,
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface)),
              ],
            ),
          ),
          Icon(Icons.lock_outline, size: 15, color: scheme.onSurfaceVariant),
        ],
      ),
    );
  }
}
