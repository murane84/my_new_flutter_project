part of '../chat_page.dart';

// Split out of chat_page.dart (pure code movement, no behaviour change):
// helper methods of _ChatPageState that don't call setState, moved into a
// private extension. A library `part`, so it shares the page's imports
// and reaches every private field and method.

extension _ChatPageHelpers2 on _ChatPageState {
  /// Derive a clean display title from a file path (basename without extension).
  // As the playlist names it ("Title — Artist", tidied, your edits first).
  String _titleFromPath(String path) => displayLabelForPath(path);

  /// Ask whether to call over the internet (Aluta) or via the device dialer.
  /// Open a group member's profile card (tapped from their message header).
  /// "Message" on it goes straight to my DM with them: the group as a
  /// back door, no trip through the Circle list or a bubble to reply to.
  void _openMemberProfile(
      String name, String phone, String avatarRel, int? userId) {
    final me = int.tryParse(_myId ?? '');
    showUserProfile(
      context,
      username: name,
      userId: userId,
      phone: phone,
      avatarUrl: avatarRel.isNotEmpty ? fullMediaUrl(avatarRel) : null,
      onMessage: (userId == null || userId == me)
          ? null
          : () => _openDmWith(userId, name, phone, avatarRel),
    );
  }

  /// My one-on-one chat with [userId], titled by the name I saved for them
  /// (else their username) — the same as Reply privately, minus the quote.
  void _openDmWith(int userId, String name, String phone, String avatarRel,
      {Map<String, dynamic>? replyTo}) {
    // Same as tapping them in the Circle list: the chat panel (beside the
    // music on desktop), not a separate full-screen page.
    final openDm = HomePage.openDm;
    if (openDm != null) {
      openDm({
        'id': userId,
        'username': name,
        'phone': phone,
        'avatar_url': avatarRel,
      }, replyTo: replyTo);
      return;
    }
    final saved =
        phone.isNotEmpty ? ContactNames.instance.nameFor(phone) : null;
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ChatPage(
        friendId: userId,
        friendName: (saved != null && saved.isNotEmpty) ? saved : name,
        friendAvatar: avatarRel,
        textColor: Theme.of(context).colorScheme.onSurface,
        initialReplyTo: replyTo,
      ),
    ));
  }

  /// Start an in-app WebRTC voice call. If we're offline, fall back to the
  /// device dialer, honouring "out of service → normal call".
  Future<void> _startAlutaCall() async {
    if (!ConnectionStatus.instance.isOnline) {
      if (mounted) {
        showToast(context, 'No internet — starting a phone call instead',
            type: ToastType.info);
      }
      _callFriend();
      return;
    }
    final myId = int.tryParse(_myId ?? '');
    if (myId == null) {
      if (mounted) {
        showToast(context, 'Please wait — still signing you in…',
            type: ToastType.error);
      }
      return;
    }
    final ok = await CallService.instance.startCall(
      peerId: widget.friendId,
      peerName: widget.friendName,
      peerAvatar: _friendAvatar,
      myName: _myName.isNotEmpty ? _myName : 'Ozily user',
      myAvatar: _myAvatar,
      fallbackPhone: _friendPhone,
    );
    if (!ok && mounted) {
      showToast(context, 'You’re already in a call', type: ToastType.info);
    }
  }

  // Direct call to the friend's saved phone number (tel: dialer).
  Future<void> _callFriend() async {
    final phone = _friendPhone.trim();
    if (phone.isEmpty) {
      if (mounted) {
        showToast(context, '${widget.friendName} has no phone number saved',
            type: ToastType.info);
      }
      return;
    }
    try {
      await launchUrl(Uri(scheme: 'tel', path: phone));
    } catch (_) {
      if (mounted) {
        showToast(context, 'Could not start the call', type: ToastType.error);
      }
    }
  }

  // ── Forward a message to another contact ──────────────────────────────────
  Future<void> _showForwardPicker(Map<String, dynamic> msg) async {
    List<Map<String, dynamic>> friends;
    try {
      friends = await ApiService().getFriends();
    } catch (_) {
      if (mounted) {
        showToast(context, 'Could not load contacts', type: ToastType.error);
      }
      return;
    }
    // Don't offer to forward to yourself.
    friends =
        friends.where((f) => f['id'].toString() != _myId).toList();
    if (!mounted) return;
    if (friends.isEmpty) {
      showToast(context, 'No contacts to forward to', type: ToastType.info);
      return;
    }
    final scheme = Theme.of(context).colorScheme;
    // Pick one or several people, then send once.
    final picked = await showModalBottomSheet<List<Map<String, dynamic>>>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) {
        final chosen = <String>{};
        return StatefulBuilder(builder: (ctx, setSheet) {
          return Container(
            margin: const EdgeInsets.all(10),
            constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.7),
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(Radii.xl),
            ),
            child: SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    margin: const EdgeInsets.symmetric(vertical: 10),
                    width: 36,
                    height: 3,
                    decoration: BoxDecoration(
                      color: scheme.outlineVariant,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text('Forward to',
                              style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onSurface)),
                        ),
                        Text(
                          chosen.isEmpty
                              ? 'Tap one or more'
                              : '${chosen.length} selected',
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: friends.length,
                      itemBuilder: (_, i) {
                        final f = friends[i];
                        final key = f['id'].toString();
                        final on = chosen.contains(key);
                        final name = ContactNames.instance.displayName(
                            of: f,
                            registered:
                                (f['username'] ?? 'Friend').toString());
                        final rawA = f['avatar_url'] as String?;
                        final avatarUrl = (rawA != null && rawA.isNotEmpty)
                            ? fullMediaUrl(rawA)
                            : null;
                        return ListTile(
                          leading: CircleAvatar(
                            radius: 20,
                            backgroundColor: scheme.primary.withAlpha(38),
                            backgroundImage: avatarUrl != null
                                ? authNetworkImageProvider(
                                    avatarUrl, mediaAuthHeaders(avatarUrl), cacheSize: 120)
                                : null,
                            child: avatarUrl == null
                                ? Text(
                                    name.isNotEmpty
                                        ? name[0].toUpperCase()
                                        : '?',
                                    style: TextStyle(color: accentInk(scheme)))
                                : null,
                          ),
                          title: Text(name),
                          trailing: Icon(
                            on
                                ? Icons.check_circle_rounded
                                : Icons.radio_button_unchecked_rounded,
                            color: on ? scheme.primary : scheme.outline,
                          ),
                          onTap: () => setSheet(() {
                            if (!chosen.remove(key)) chosen.add(key);
                          }),
                        );
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: chosen.isEmpty
                            ? null
                            : () => Navigator.pop(
                                ctx,
                                friends
                                    .where((f) =>
                                        chosen.contains(f['id'].toString()))
                                    .toList()),
                        icon: const Icon(Icons.send_rounded, size: 18),
                        label: Text(chosen.length <= 1
                            ? 'Send'
                            : 'Send to ${chosen.length}'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        });
      },
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    // An album goes as a whole, and stays an album for them (a fresh id).
    final album = _albumOf(msg);
    if (picked.length == 1 && album == null) {
      await _forwardTo(msg, picked.first);
      return;
    }
    var ok = 0;
    for (final f in picked) {
      if (!mounted) return;
      if (album == null) {
        if (await _forwardTo(msg, f, quiet: true)) ok++;
        continue;
      }
      final id = 'a${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
          '${math.Random().nextInt(1 << 20).toRadixString(36)}';
      var all = true;
      for (var i = 0; i < album.length; i++) {
        if (!mounted) return;
        final m = album[i];
        if (m['__pending'] == true) continue; // not sent yet itself
        final meta = jsonEncode({
          'album': {'id': id, 'i': i, 'n': album.length}
        });
        if (!await _forwardTo(m, f, quiet: true, meta: meta)) all = false;
      }
      if (all) ok++;
    }
    if (!mounted) return;
    final one = picked.length == 1;
    showToast(
        context,
        ok == picked.length
            ? (one
                ? 'Forwarded to ${ContactNames.instance.displayName(of: picked.first, registered: (picked.first['username'] ?? 'contact').toString())}'
                : 'Forwarded to ${picked.length} people')
            : (one
                ? 'Some photos weren\u2019t forwarded — check your connection'
                : 'Forwarded to $ok of ${picked.length} — check your connection'),
        type: ok == picked.length ? ToastType.success : ToastType.error);
  }

  /// A genuine tap on the thread reveals the quick stars for a few seconds,
  /// then they fade away on their own (idle).
  void _pokeStars() {
    _quickStarsOn.value = true;
    _starTimer?.cancel();
    _starTimer = Timer(const Duration(milliseconds: 2600), () {
      _quickStarsOn.value = false;
    });
  }

  // Word-doc-style lists: pressing Enter after a "- ", "* ", "• " or
  // a numbered line continues the list with the next marker; pressing Enter
  // on an empty item ends the list. Triggered on the newline insertion (mobile
  // Enter, or desktop Shift+Enter — plain desktop Enter sends).
  void _maybeContinueList() {
    final text = _ctrl.text;
    final old = _lastComposerText;
    if (text.length != old.length + 1) return; // only a single-char insert
    final sel = _ctrl.selection;
    if (!sel.isValid || !sel.isCollapsed) return;
    final caret = sel.baseOffset;
    if (caret <= 0 || caret > text.length || text[caret - 1] != '\n') return;
    final before = text.substring(0, caret - 1);
    final lineStart = before.lastIndexOf('\n') + 1;
    final line = before.substring(lineStart);

    final bullet = RegExp(r'^(\s*)([-*•])\s+(.*)$').firstMatch(line);
    final number = RegExp(r'^(\s*)(\d+)([.)])\s+(.*)$').firstMatch(line);

    String nextMarker;
    bool emptyItem;
    if (bullet != null) {
      emptyItem = bullet.group(3)!.trim().isEmpty;
      nextMarker = '${bullet.group(1)}${bullet.group(2)} ';
    } else if (number != null) {
      emptyItem = number.group(4)!.trim().isEmpty;
      final n = int.tryParse(number.group(2)!) ?? 0;
      nextMarker = '${number.group(1)}${n + 1}${number.group(3)} ';
    } else {
      return;
    }

    if (emptyItem) {
      // End the list: drop the empty marker line and the newline.
      final newText = text.substring(0, lineStart) + text.substring(caret);
      _applyComposerEdit(newText, lineStart);
    } else {
      final newText =
          text.substring(0, caret) + nextMarker + text.substring(caret);
      _applyComposerEdit(newText, caret + nextMarker.length);
    }
  }

  void _applyComposerEdit(String newText, int caret) {
    _applyingListEdit = true;
    _ctrl.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: caret),
    );
    _applyingListEdit = false;
    _lastComposerText = newText;
  }

  // Desktop keyboards can't long-press a key for ½, so auto-convert a typed
  // "1/2" (etc.) to its glyph the moment a boundary char (space/punctuation,
  // not a digit or '/') is typed after it. Enter is left to the list handler.
  static final RegExp _fractionTrail = RegExp(r'(\d{1,3})/(\d{1,3})$');
  void _maybeFractionReplace() {
    final text = _ctrl.text;
    if (text.length != _lastComposerText.length + 1) return; // single insert
    final sel = _ctrl.selection;
    if (!sel.isValid || !sel.isCollapsed) return;
    final caret = sel.baseOffset;
    if (caret <= 0 || caret > text.length) return;
    final boundary = text[caret - 1];
    if (boundary == '\n' || RegExp(r'[0-9/]').hasMatch(boundary)) return;
    final before = text.substring(0, caret - 1);
    final m = _fractionTrail.firstMatch(before);
    if (m == null) return;
    final glyph = fractionGlyph(m.group(0)!);
    if (glyph == null) return;
    // Don't convert if a digit sits right before the fraction (e.g. 51/2).
    if (m.start > 0 && RegExp(r'\d').hasMatch(before[m.start - 1])) return;
    final newText =
        text.substring(0, m.start) + glyph + text.substring(caret - 1);
    _applyComposerEdit(newText, m.start + glyph.length + 1);
  }

  void _showErrorSnack(String msg) =>
      showToast(context, msg, type: ToastType.error);

  // ── Optimistic send ───────────────────────────────────────────────────────
  // A message shows in the thread the instant it's sent, with a spinner in the
  // tick slot, while its upload/send runs in the background. This keeps the
  // composer free (the user can fire off more while one is still in flight) and
  // moves the "working" feedback onto the bubble itself.
  String _newTempId() => 'tmp-${DateTime.now().microsecondsSinceEpoch}';

  Map<String, dynamic> _optimisticMsg(String tempId, String type, String content) {
    return {
      'id': tempId,
      'sender_id': _myId ?? '',
      'content': content,
      'message_type': type,
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'status': 'sending',
      'delivered': false,
      'is_read': false,
      '__pending': true,
    };
  }

  // Shared presenter for the chat's floating popups (attach sheet, message
  // menu): a frosted-blur backdrop with a spring scale + slide-up, all wrapped
  // in a Material so text/ink render properly (no raw-overlay default style).
  // A menu that genies out of a screen anchor (the composer's "+" button):
  // it scales up from the button on open and collapses back into it on
  // dismiss, with a tail pointing down to it. A full-screen tap layer closes
  // it reliably on every platform — desktop/web included — not just by swipe.
  // A menu that genies out of a screen anchor (the composer's "+" button).
  // The anchor is read LIVE from [anchorKey] on every build, and the build
  // depends on MediaQuery, so as the keyboard retracts and the composer slides
  // down the menu follows the button to its real resting place — no timing
  // guesswork. It collapses back into the button on dismiss, with a tail
  // pointing at it; a full-screen tap layer closes it on every platform.
  Future<void> _showGeniePanel({
    required GlobalKey anchorKey,
    required Widget Function(BuildContext, Rect) builder,
    String label = 'Menu',
  }) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: label,
      barrierColor: Colors.transparent,
      transitionDuration: Motion.standard,
      pageBuilder: (ctx, a1, a2) {
        return Material(
          type: MaterialType.transparency,
          child: AnimatedBuilder(
            animation: a1,
            builder: (context, _) {
              // Read screen + "+" position EACH build. Touching viewInsets
              // registers a keyboard dependency so this rebuilds (and re-reads
              // the button) throughout the keyboard animation.
              final mq = MediaQuery.of(context);
              final screen = mq.size;
              // ignore: unused_local_variable
              final kbTick = mq.viewInsets.bottom;
              Rect anchor;
              final ro = anchorKey.currentContext?.findRenderObject();
              if (ro is RenderBox && ro.attached && ro.hasSize) {
                anchor = ro.localToGlobal(Offset.zero) & ro.size;
              } else {
                anchor = Rect.fromLTWH(
                    screen.width - 60, screen.height - 120, 44, 44);
              }

              const margin = 8.0;
              const radius = 20.0;
              const tailW = 20.0;
              const tailH = 10.0;
              // Phone: centred + capped so it never reaches the edges. Wide:
              // hug the "+". Either way the tail aims at the "+".
              final narrow = screen.width < 520;
              final cardW =
                  narrow ? (screen.width - 48).clamp(240.0, 320.0) : 340.0;
              final double cardRight;
              if (narrow) {
                final left = (screen.width - cardW) / 2;
                cardRight = screen.width - left;
              } else {
                cardRight =
                    (anchor.right + 8).clamp(120.0, screen.width - margin);
              }
              final rightInset = screen.width - cardRight;
              final bottomInset = screen.height - anchor.top + 6;
              final tailFromRight = (cardRight - anchor.center.dx)
                  .clamp(radius + tailW / 2, cardW - radius - tailW / 2);
              final cardColor = isDark
                  ? Color.alphaBlend(
                      Colors.white.withValues(alpha: 0.09), scheme.surface)
                  : scheme.surface;

              final v = a1.value.clamp(0.0, 1.0);
              final t = Curves.easeOutCubic.transform(v);
              final tb = Curves.easeOutBack.transform(v);
              return Stack(
                children: [
                  // Tap anywhere outside the card to dismiss (works on desktop
                  // and web too). A faint scrim, no blur.
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => Navigator.of(ctx).pop(),
                      child: Container(
                        color: Colors.black.withValues(
                            alpha: (isDark ? 0.28 : 0.12) * t),
                      ),
                    ),
                  ),
                  Positioned(
                    right: rightInset,
                    bottom: bottomInset,
                    child: Opacity(
                      opacity: t,
                      child: Transform.scale(
                        alignment: Alignment.bottomRight,
                        scale: 0.16 + 0.84 * tb,
                        child: Material(
                          color: cardColor,
                          elevation: Depth.high,
                          shadowColor: Colors.black
                              .withValues(alpha: isDark ? 0.6 : 0.22),
                          shape: _MenuBubbleBorder(
                            radius: radius,
                            tailWidth: tailW,
                            tailHeight: tailH,
                            tailFromRight: tailFromRight,
                          ),
                          child: SizedBox(
                              width: cardW, child: builder(context, anchor)),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        );
      },
      transitionBuilder: (ctx, anim, sec, child) => child,
    );
  }

  /// When a chosen contact has several numbers, ask which one to share.
  Future<String?> _chooseNumber(String name, List<String> phones) {
    return showAdaptiveSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Text('$name — choose a number',
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 15)),
            ),
            ...phones.map((p) => ListTile(
                  leading: const Icon(Icons.phone_rounded),
                  title: Text(p),
                  onTap: () => Navigator.pop(ctx, p),
                )),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _pickImage(ImageSource source) async {
    try {
      // The camera opens the shared in-app camera, which can return a PHOTO or
      // a recorded VIDEO (Photo/Video toggle, plus hold-to-record on mobile).
      // A recorded clip is routed through the same compress+send path as a
      // gallery video; a still goes to the image preview. The in-app camera
      // also gives accurate, cause-specific messages (https-needed,
      // allow-permission, in-use, or truly no camera).
      if (source == ImageSource.camera) {
        // Keep shooting: several photos go out together as one album.
        final r = await captureMedia(context, multiShot: true);
        if (r == null) return;
        if (r.isVideo) {
          await _processAndSendVideo(r.file);
        } else if (r.photos.length > 1) {
          await _sendPhotoBatch([
            for (final x in r.photos)
              (load: x.readAsBytes, name: x.name, mime: 'image/jpeg'),
          ]);
        } else {
          final bytes = await r.file.readAsBytes();
          await _previewAndSendImage(bytes, r.file.name, 'image/jpeg');
        }
        return;
      }
      // Pick at high quality; the compress-on-upload step (or the HD toggle in
      // the preview) decides final size, so HD can send near-original quality.
      final x = await ImagePicker()
          .pickImage(source: source, imageQuality: 92, maxWidth: 2560);
      if (x == null) return;
      final bytes = await x.readAsBytes();
      await _previewAndSendImage(bytes, x.name, 'image/jpeg');
    } catch (_) {
      if (mounted) showToast(context, 'Could not pick image', type: ToastType.error);
    }
  }

  /// The photo editor laid over exactly this chat pane (wide screens). It
  /// lives in the chat page's own tree, so it never covers the Circle list or
  /// the music player beside it, routes and dialogs still layer above it,
  /// Escape cancels, and leaving the chat closes it unsent.
  Future<Map<String, dynamic>?> _openPhotoEditorInPane(Uint8List bytes,
      {int index = 0, int total = 0}) async {
    // One at a time: a photo that arrives while one is being edited (a paste,
    // a dropped file, a share into Aluta) waits its turn — it never throws
    // away the edits in progress.
    while (_photoEditorDone != null) {
      await _photoEditorDone!.future;
      if (!mounted) return null;
    }
    final done = Completer<Map<String, dynamic>?>();
    _photoEditorDone = done;
    // Where the keyboard was (usually the message box): it goes back there
    // when the editor closes. A pushed route does that by itself; this pane
    // doesn't, and focus left on the page stopped Ctrl+V reaching the chat.
    _focusBeforeEditor = FocusManager.instance.primaryFocus;
    setState(() {
      _photoEditor = CallbackShortcuts(
        key: ValueKey(done), // a fresh editor per photo
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              _closePhotoEditor(null),
        },
        // System back (wide Android tablets) closes the editor, not the chat.
        child: PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _closePhotoEditor(null);
          },
          child: Focus(
            autofocus: true,
            child: Material(
              color: Colors.black,
              child: PhotoEditorScreen(
                imageBytes: bytes,
                friendName: widget.friendName,
                index: index,
                total: total,
                onDone: _closePhotoEditor,
              ),
            ),
          ),
        ),
      );
    });
    return done.future;
  }

  void _closePhotoEditor(Map<String, dynamic>? result,
      {bool rebuild = true}) {
    final done = _photoEditorDone;
    _photoEditorDone = null;
    if (_photoEditor != null) {
      _photoEditor = null;
      if (rebuild && mounted) {
        setState(() {});
        final back = _focusBeforeEditor;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (back != null && back.context != null && back.canRequestFocus) {
            back.requestFocus();
          } else {
            _composerFocus.requestFocus();
          }
        });
      }
    }
    _focusBeforeEditor = null;
    if (done != null && !done.isCompleted) done.complete(result);
  }

  /// The chat page with the pane photo editor on top while it's open. Always
  /// a Stack, so opening/closing never rebuilds the conversation beneath.
  Widget _withPhotoEditor(Widget page) => Stack(
        children: [
          page,
          if (_photoEditor != null) Positioned.fill(child: _photoEditor!),
        ],
      );

  /// What a photo's real type is, from its first bytes — callers often only
  /// know "a picture" (pickers re-encode, shares and pastes guess).
  String _sniffImageMime(List<int> b, String fallback) {
    if (b.length >= 12) {
      if (b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) {
        return 'image/png';
      }
      if (b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) return 'image/gif';
      if (b[0] == 0xFF && b[1] == 0xD8) return 'image/jpeg';
      if (b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 &&
          b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50) {
        return 'image/webp';
      }
    }
    return fallback;
  }

  /// Several photos, one after another ("Photo i of N"): Skip moves on, ✕
  /// stops the rest — and says how many weren't sent. Every multi-photo path
  /// (gallery, paste, drop, share) goes through here.
  /// Each photo's bytes are read only when its turn comes (30 picked photos
  /// never sit in memory at once).
  Future<void> _sendPhotoBatch(
      List<({Future<Uint8List> Function() load, String name, String mime})>
          photos) async {
    final many = photos.length > 1;
    if (many) {
      await _composeAlbum(photos);
      return;
    }
    // Picked together → one album: each photo carries the same id, and the
    // chat shows them as one grid (older apps show them one by one).
    final albumId = many
        ? 'a${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
            '${math.Random().nextInt(1 << 20).toRadixString(36)}'
        : null;
    var sentInAlbum = 0;
    for (var i = 0; i < photos.length; i++) {
      if (!mounted) return;
      final p = photos[i];
      Uint8List bytes;
      try {
        bytes = await p.load();
      } catch (_) {
        bytes = Uint8List(0);
      }
      if (!mounted) return;
      if (bytes.isEmpty) {
        showToast(context, 'Could not read ${p.name}', type: ToastType.error);
        continue;
      }
      final r = await _previewAndSendImage(bytes, p.name, p.mime,
          index: many ? i + 1 : 0,
          total: many ? photos.length : 0,
          albumId: albumId,
          albumIndex: sentInAlbum,
          albumTotal: photos.length);
      if (r == _PhotoOutcome.sent) sentInAlbum++;
      if (r == _PhotoOutcome.stopped) {
        final left = photos.length - i - 1;
        if (left > 0 && mounted) {
          showToast(
              context,
              left == 1
                  ? "1 more photo wasn't sent"
                  : "$left more photos weren't sent");
        }
        return;
      }
    }
  }

  /// Show a full-screen preview of the picked image with a caption box, so the
  /// user can add a message and send image + text as ONE bubble. Returns
  /// without sending if the user backs out of the preview.
  Future<_PhotoOutcome> _previewAndSendImage(
      Uint8List bytes, String filename, String mime,
      {int index = 0,
      int total = 0,
      String? albumId,
      int albumIndex = 0,
      int albumTotal = 0}) async {
    if (!mounted) return _PhotoOutcome.stopped;
    mime = _sniffImageMime(bytes, mime);
    // Wide screens: over this chat pane only — the Circle list and the music
    // player stay usable beside it. Phones: the full-screen editor.
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final result = wide
        ? await _openPhotoEditorInPane(bytes, index: index, total: total)
        : await Navigator.of(context).push<Map<String, dynamic>?>(
            MaterialPageRoute(
              fullscreenDialog: true,
              builder: (_) => PhotoEditorScreen(
                imageBytes: bytes,
                friendName: widget.friendName,
                index: index,
                total: total,
              ),
            ),
          );
    // null → the user cancelled/backed out. Otherwise the map carries the
    // (possibly annotated) bytes, its mime, and the caption.
    if (result == null || !mounted) return _PhotoOutcome.stopped;
    if (result['skip'] == true) return _PhotoOutcome.skipped;
    await _sendImageOut(
      bytes: (result['bytes'] as Uint8List?) ?? bytes,
      filename: filename,
      mime: (result['mime'] as String?) ?? mime,
      caption: ((result['caption'] as String?) ?? '').trim(),
      hd: (result['hd'] as bool?) ?? false,
      albumId: albumId,
      albumIndex: albumIndex,
      albumTotal: albumTotal,
    );
    return _PhotoOutcome.sent;
  }

  /// Several photos picked at once: one screen for all of them (swipe, a
  /// thumbnail strip, a caption each, ✏ to draw, HD, one Send), then they go
  /// out in order as one album.
  Future<void> _composeAlbum(
      List<({Future<Uint8List> Function() load, String name, String mime})>
          photos) async {
    // An album holds up to 100 photos (what the server keeps together).
    if (photos.length > 100) {
      showToast(context, 'Up to 100 photos at a time — sending the first 100');
      photos = photos.sublist(0, 100);
    }
    // Read them all at once, not one after another.
    final loaded = await Future.wait([
      for (final p in photos)
        p.load().then((b) => b, onError: (_) => Uint8List(0)),
    ]);
    if (!mounted) return;
    final items = <AlbumItem>[];
    for (var i = 0; i < photos.length; i++) {
      final p = photos[i];
      final bytes = loaded[i];
      if (bytes.isEmpty) {
        showToast(context, 'Could not read ${p.name}', type: ToastType.error);
        continue;
      }
      items.add(AlbumItem(
          bytes: bytes, name: p.name, mime: _sniffImageMime(bytes, p.mime)));
    }
    if (items.isEmpty || !mounted) return;
    if (items.length == 1) {
      // Only one could be read: the normal single-photo preview.
      final only = items.first;
      await _previewAndSendImage(only.bytes, only.name, only.mime);
      return;
    }
    final r = await Navigator.of(context).push<AlbumComposerResult?>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) =>
            AlbumComposer(items: items, friendName: widget.friendName),
      ),
    );
    if (r == null || r.items.isEmpty || !mounted) return;
    final n = r.items.length;
    final albumId = n > 1
        ? 'a${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
            '${math.Random().nextInt(1 << 20).toRadixString(36)}'
        : null;
    // Three at a time, in order; each joins the grid as it's added. (All of
    // them at once — up to 100 — locked every photo on the phone together
    // and split the connection 100 ways: the chat stuttered and every bar
    // crawled.)
    var next = 0;
    Future<void> lane() async {
      while (mounted && next < n) {
        final i = next++;
        await _sendImageOut(
          bytes: r.items[i].bytes,
          filename: r.items[i].name,
          mime: r.items[i].mime,
          caption: r.items[i].caption,
          hd: r.hd,
          albumId: albumId,
          albumIndex: i,
          albumTotal: n,
        );
      }
    }

    await Future.wait([for (var k = 0; k < math.min(3, n); k++) lane()]);
  }

  /// Sends one finished photo: the file name's extension made to match what
  /// is sent, and (in an album) the album tag joined to its other extras.
  Future<void> _sendImageOut({
    required Uint8List bytes,
    required String filename,
    required String mime,
    String caption = '',
    bool hd = false,
    String? albumId,
    int albumIndex = 0,
    int albumTotal = 0,
  }) async {
    final outBytes = bytes;
    final outMime = mime;
    // The filename's extension matches what's actually sent (a flattened
    // edit is PNG; a GIF/WebP/PNG stays itself).
    var outName = filename;
    const extFor = {
      'image/png': 'png',
      'image/gif': 'gif',
      'image/webp': 'webp',
      'image/jpeg': 'jpg',
    };
    final want = extFor[outMime];
    final lower = outName.toLowerCase();
    final hasRight = want != null &&
        (lower.endsWith('.$want') ||
            (want == 'jpg' && lower.endsWith('.jpeg')));
    if (want != null && !hasRight) {
      final dot = outName.lastIndexOf('.');
      outName = '${dot > 0 ? outName.substring(0, dot) : outName}.$want';
    }
    // Part of an album: its id joins the message's other extras.
    String? meta;
    if (albumId != null) {
      final m = _metaOf({'meta': _metaFor()}) ?? <String, dynamic>{};
      m['album'] = {
        'id': albumId,
        'i': albumIndex,
        if (albumTotal >= 2) 'n': albumTotal,
      };
      meta = jsonEncode(m);
    }
    await _uploadAndSend(
      bytes: outBytes,
      filename: outName,
      mime: outMime,
      type: 'image',
      caption: caption,
      hd: hd,
      meta: meta,
      waitForUpload: albumId != null, // the album sends three at a time
    );
  }

  // Gallery supports selecting several photos at once. A single pick keeps the
  // normal preview; multiple are previewed + sent one after another ("Photo i
  // of N"), and backing out of a preview stops the remaining ones.
  Future<void> _pickGalleryImages() async {
    try {
      final files = await ImagePicker()
          .pickMultiImage(imageQuality: 92, maxWidth: 2560);
      if (files.isEmpty) return;
      await _sendPhotoBatch([
        for (final x in files)
          (load: x.readAsBytes, name: x.name, mime: 'image/jpeg'),
      ]);
    } catch (_) {
      if (mounted) {
        showToast(context, 'Could not pick images', type: ToastType.error);
      }
    }
  }

  String _mimeForExt(String ext) {
    switch (ext) {
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'png':
        return 'image/png';
      case 'gif':
        return 'image/gif';
      case 'webp':
        return 'image/webp';
      case 'pdf':
        return 'application/pdf';
      case 'mp3':
        return 'audio/mpeg';
      case 'm4a':
      case 'aac':
        return 'audio/mp4';
      case 'wav':
        return 'audio/wav';
      case 'mp4':
        return 'video/mp4';
      case 'apk':
        return 'application/vnd.android.package-archive';
      case 'xlsx':
        return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
      case 'xls':
        return 'application/vnd.ms-excel';
      case 'docx':
        return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      case 'pptx':
        return 'application/vnd.openxmlformats-officedocument.presentationml.presentation';
      case 'zip':
        return 'application/zip';
      default:
        return 'application/octet-stream';
    }
  }

  Future<void> _uploadAndSend({
    required List<int> bytes,
    required String filename,
    required String mime,
    required String type,
    int? durationMs,
    String caption = '',
    bool hd = false,
    bool ephemeral = false,
    String? meta, // e.g. a song bed under a voice note
    // An album paces its photos: wait until this one has gone out.
    bool waitForUpload = false,
  }) async {
    // Show the bubble immediately with a spinner in the tick slot; the upload +
    // send run in the background so the composer never blocks. The original
    // (uncompressed) bytes/mime/name are captured for the attempt so a retry
    // starts clean.
    // Photos, videos and files sent at night go quiet too, like messages.
    meta ??= _metaFor();
    final tempId = _newTempId();
    final convKey = _activeConvKey;
    final optimistic = _optimisticMsg(tempId, type, caption);
    optimistic['media_name'] = filename;
    optimistic['media_mime'] = mime;
    optimistic['media_size'] = bytes.length;
    optimistic['media_duration'] = durationMs;
    if (meta != null) optimistic['meta'] = meta;
    optimistic['__upProgress'] = 0.0;
    if (type == 'image') {
      // A local preview so the sent photo shows while it uploads.
      optimistic['__localBytes'] = Uint8List.fromList(bytes);
    }
    _insertOptimistic(optimistic);

    final origBytes = bytes;
    final origMime = mime;
    final origName = filename;

    Future<void> attempt() async {
      var sendBytes = origBytes;
      var sendMime = origMime;
      var sendName = origName;
      try {
        // Compress images before upload to keep server storage + bandwidth
        // down. Skipped when HD is on (send the original) — but still forced if
        // the original exceeds the 15 MB upload cap. GIFs and small images pass
        // through untouched.
        final tooBigForRaw = sendBytes.length > 15 * 1024 * 1024;
        if (type == 'image' &&
            sendMime != 'image/gif' &&
            (!hd || tooBigForRaw) &&
            sendBytes.length > kPhotoCompressOver) {
          try {
            final compressed = await compute(
                _compressChatImage, Uint8List.fromList(sendBytes));
            if (compressed.isNotEmpty && compressed.length < sendBytes.length) {
              sendBytes = compressed;
              // JPEG, or PNG when it kept see-through parts.
              sendMime = compressedPhotoMime(compressed);
              final png = sendMime == 'image/png';
              final dot = sendName.lastIndexOf('.');
              sendName =
                  '${dot > 0 ? sendName.substring(0, dot) : sendName}.${png ? 'png' : 'jpg'}';
              if (hd && tooBigForRaw && mounted) {
                showToast(context, 'Original too large — sent compressed',
                    type: ToastType.info);
              }
            }
          } catch (_) {/* keep the original bytes on any failure */}
        }
        // 🔒 Photos, videos, voice notes, files and songs are locked on
        // this phone before they leave it, when every device that gets
        // them can open them. The key travels sealed in the message; the
        // server only ever stores locked bytes.
        final sealedUp = await ApiService().sealForChat(
            receiverId: widget.friendId,
            conversationId: widget.conversationId,
            type: type,
            bytes: sendBytes);
        final sealKey = sealedUp.key;
        // Phones and computers: the bar counts the bytes as they really leave
        // for the server (0..90%; the server's answer and the message carry
        // it to 100%). The web can't see that, so there it follows this
        // device's learned upload speed instead (UploadPace).
        Future<Map<String, dynamic>?> send({bool real = false}) =>
            appBusy.run(() => ApiService().uploadMedia(
                  bytes: sealedUp.bytes,
                  filePath: sealedUp.path,
                  filename: sealKey != null ? 'sealed' : sendName,
                  mime: sealKey != null ? SealMedia.uploadMime : sendMime,
                  sealedKind: sealKey != null ? type : null,
                  ephemeral: ephemeral,
                  onProgress: real
                      ? (sent, total) => UploadManager.instance.progress(
                          convKey,
                          tempId,
                          total > 0
                              ? (sent / total * 0.90).clamp(0.0, 0.90)
                              : null)
                      : null,
                ));
        final up = realUploadProgress
            ? await send(real: true)
            : await UploadPace.track(
                sealedUp.bytes.isNotEmpty
                    ? sealedUp.bytes.length
                    : sendBytes.length,
                (p) => UploadManager.instance.progress(convKey, tempId, p),
                send);
        if (up == null || up['url'] == null) {
          UploadManager.instance.finish(convKey, tempId, null);
          if (mounted) {
            showToast(context, 'Upload failed — tap the ! to retry',
                type: ToastType.error);
          }
          return;
        }
        // A song we send plays from our own bubble even after the server
        // purges it: seed our cache from the bytes we already hold.
        if (type == 'song') {
          final aid = SongCache.assetId(up['url'].toString());
          if (aid != null) {
            unawaited(SongCache.putBytes(aid, sendBytes,
                filename: sendName, mime: sendMime, sealedKey: sealKey));
          }
        }
        // File is on the server; keep the ring moving while the message row is
        // created (the animated bar eases, so this reads as one smooth fill).
        UploadManager.instance.progress(convKey, tempId, 0.96);
        final sent = await appBusy.run(() => ApiService().sendMessage(
              widget.friendId,
              // Caption travels as the message content, so an image + text
              // render in ONE bubble (image, then this text below).
              caption,
              messageType: type,
              mediaUrl: up['url'] as String,
              mediaName: sealKey != null
                  ? sendName
                  : (up['name'] ?? sendName) as String?,
              mediaMime: sealKey != null
                  ? sendMime
                  : (up['mime'] ?? sendMime) as String?,
              mediaSize: sealKey != null
                  ? sendBytes.length
                  : (up['size'] as num?)?.toInt(),
              mediaDuration: durationMs,
              conversationId: widget.conversationId,
              meta: meta,
              mediaKey: sealKey,
            ));
        // My own copy opens from this phone at once (no download, no
        // unlocking): the cache gets the bytes I already hold.
        if (sent != null && sealKey != null) {
          final u = sent['media_url'];
          if (u is String) {
            unawaited(MediaStore.instance
                .putBytes(fullMediaUrl(u), Uint8List.fromList(sendBytes)));
          }
        }
        if (sent != null) {
          // Truly done now (uploaded AND the message was created). Fill the
          // ring to 100% and confirm with a "Sent" toast, then let the
          // optimistic bubble swap to the real sent message.
          UploadManager.instance.progress(convKey, tempId, 1.0);
          if (mounted) showToast(context, 'Sent', type: ToastType.success);
          await Future.delayed(const Duration(milliseconds: 600));
        } else if (mounted) {
          showToast(context, 'Could not send — tap the ! to retry',
              type: ToastType.error);
        }
        UploadManager.instance.finish(convKey, tempId, sent);
      } catch (e) {
        UploadManager.instance.finish(convKey, tempId, null);
        if (mounted) {
          // 🔒 A sealed chat whose friend has no keys right now: say so, as
          // a text send does (never sent unlocked).
          showToast(
              context,
              e is SealPeerAway
                  ? "They aren't signed in to Ozily right now — try again later"
                  : 'Upload failed — tap the ! to retry',
              type: ToastType.error);
        }
      }
    }

    final run = UploadManager.instance.begin(convKey, optimistic, attempt);
    if (waitForUpload) await run.catchError((_) {});
  }

  String _fmtBytes(int? n) {
    if (n == null || n <= 0) return '';
    if (n < 1024) return '$n B';
    if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(0)} KB';
    return '${(n / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  String _fmtDur(int ms) {
    final s = ms ~/ 1000;
    final m = s ~/ 60;
    final ss = (s % 60).toString().padLeft(2, '0');
    return '$m:$ss';
  }


  // ── Media message rendering ─────────────────────────────────────────────
  // Renders an optimistic (still-uploading) media bubble: the local photo for
  // images, otherwise a compact "Uploading…" card with the right icon. The
  // spinner lives in the tick slot, so this just shows what's on its way.
  Widget _pendingMediaContent(
      String type, Map<String, dynamic> msg, Color textColor) {
    final local = msg['__localBytes'];
    if (type == 'image' && local is Uint8List) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(Radii.lg),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
              maxWidth: 240, maxHeight: 300, minWidth: 120, minHeight: 80),
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              // At the bubble's size (×3), not the photo's own 4000 px.
              Image.memory(local, fit: BoxFit.cover, cacheWidth: 720),
              Positioned.fill(
                child: Container(color: Colors.black.withValues(alpha: 0.12)),
              ),
            ],
          ),
        ),
      );
    }
    IconData ic;
    String fallbackLabel;
    switch (type) {
      case 'video':
        ic = Icons.videocam_rounded;
        fallbackLabel = 'Video';
        break;
      case 'audio':
        ic = Icons.mic_rounded;
        fallbackLabel = 'Voice note';
        break;
      case 'song':
        ic = Icons.music_note_rounded;
        fallbackLabel = 'Song';
        break;
      default:
        ic = Icons.insert_drive_file_rounded;
        fallbackLabel = 'File';
    }
    final name = (msg['media_name'] as String?)?.trim();
    final label = (name == null || name.isEmpty) ? fallbackLabel : name;
    return Container(
      constraints: const BoxConstraints(maxWidth: 240),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: textColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(Radii.md),
      ),
      child: Builder(builder: (context) {
        final scheme = Theme.of(context).colorScheme;
        final p = (msg['__upProgress'] as num?)?.toDouble();
        final determinate = p != null && p > 0;
        final target = (p ?? 0.0).clamp(0.0, 1.0);
        // TweenAnimationBuilder eases the ring + percent between milestone
        // targets, so the fill reads as one continuous motion to 100% instead
        // of racing to ~99% and jumping.
        return TweenAnimationBuilder<double>(
          tween: Tween<double>(end: target),
          duration: const Duration(milliseconds: 500),
          curve: Curves.easeOut,
          builder: (context, v, _) {
            final pctInt = (v * 100).round();
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(ic, size: 22, color: textColor.withValues(alpha: 0.85)),
                const SizedBox(width: 10),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: textColor,
                              fontWeight: FontWeight.w600,
                              fontSize: 13)),
                      const SizedBox(height: 3),
                      Text(
                        determinate ? 'Uploading $pctInt%' : 'Uploading\u2026',
                        style: TextStyle(
                            color: accentInk(scheme),
                            fontSize: 11,
                            fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                // Same progress ring as the download bubble, for symmetry.
                SizedBox(
                  width: 30,
                  height: 30,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      SizedBox(
                        width: 30,
                        height: 30,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.6,
                          value: determinate ? v : null,
                          backgroundColor: textColor.withValues(alpha: 0.15),
                          valueColor:
                              AlwaysStoppedAnimation<Color>(scheme.primary),
                        ),
                      ),
                      if (determinate)
                        Text('$pctInt',
                            style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w800,
                                color: textColor)),
                    ],
                  ),
                ),
              ],
            );
          },
        );
      }),
    );
  }

  Widget _lockedMediaTile(String type, Color textColor) {
    final what = switch (type) {
      'image' => 'photo',
      'video' => 'video',
      'audio' => 'voice note',
      'song' => 'song',
      _ => 'file',
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.lock_outline_rounded,
              size: 18, color: textColor.withValues(alpha: 0.7)),
          const SizedBox(width: 8),
          Flexible(
            child: Text('Encrypted $what — can’t be opened on this device',
                style: TextStyle(
                    color: textColor.withValues(alpha: 0.75),
                    fontSize: 13.5,
                    fontStyle: FontStyle.italic)),
          ),
        ],
      ),
    );
  }

  Widget _mediaContent(String type, String rel, Map<String, dynamic> msg,
      bool isMe, Color textColor, ColorScheme scheme, {String? caption}) {
    // Still uploading: show a local preview (images) or a compact placeholder.
    if (msg['__pending'] == true) {
      return _pendingMediaContent(type, msg, textColor);
    }
    // 🔒 Sealed media this phone hasn't opened (no key here): a quiet locked
    // tile — never the locked bytes in a viewer or player.
    if (msg['media_mime']?.toString() == SealMedia.uploadMime &&
        !SealMedia.isSealed(rel)) {
      return _lockedMediaTile(type, textColor);
    }
    final url = fullMediaUrl(rel);
    switch (type) {
      case 'image':
        // A sticker (GIF) plays for a moment, then rests on its frame.
        final mime = (msg['media_mime'] ?? '').toString();
        final name = (msg['media_name'] ?? '').toString().toLowerCase();
        final gif = mime.contains('gif') ||
            name.endsWith('.gif') ||
            url.toLowerCase().split('?').first.endsWith('.gif');
        return gif ? CalmGif(child: _imageBubble(url)) : _imageBubble(url);
      case 'audio':
        return _VoiceNotePlayer(
          url: url,
          durationMs: (msg['media_duration'] as num?)?.toInt() ?? 0,
          accent: scheme.primary,
          onColor: textColor,
          bed: _bedOf(msg), // a song softly under the voice
          autoPlaySoft: _helloAutoId != null &&
              msg['id']?.toString() == _helloAutoId,
        );
      case 'song':
        return _SongBubble(
          assetId: SongCache.assetId(rel),
          url: url,
          title: _songLabel(msg),
          fileName: msg['media_name'] as String?,
          mime: msg['media_mime'] as String?,
          isMe: isMe,
          accent: scheme.primary,
          onColor: textColor,
          onDownload: _songDownload(msg),
        );
      case 'video':
        return _videoBubble(url, msg, scheme, caption: caption);
      default:
        return _fileBubble(url, msg, textColor, scheme);
    }
  }
  Future<File?> _imgFile(String url) =>
      _imgFileCache.putIfAbsent(
          url, () => MediaStore.instance.getFile(url, mediaAuthHeaders(url)));

  Widget _imgLoader() => Container(
        width: 200,
        height: 150,
        color: Colors.black.withAlpha(20),
        child: const Center(
          child: SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2)),
        ),
      );

  Widget _imgBroken() => Container(
        width: 180,
        height: 120,
        color: Colors.black.withAlpha(20),
        child: const Icon(Icons.broken_image_rounded),
      );

  // The decoded photo (cache-first: on-device copy, else network), shared by
  // the full image bubble and the side-by-side caption thumbnail. Decodes at
  // ~bubble size, not full resolution, so a thread of photos doesn't exhaust
  // memory (full res still loads in the tap-to-open viewer).
  Widget _imageData(String url) {
    final dpr = MediaQuery.of(context).devicePixelRatio.clamp(1.0, 3.0);
    final thumbW = (240 * dpr).round();
    final headers = mediaAuthHeaders(url);
    Widget net() => authNetworkImage(
          url: url,
          headers: headers,
          fit: BoxFit.cover,
          cacheWidth: thumbW,
          placeholder: (_) => _imgLoader(),
          error: (_) => _imgBroken(),
        );
    if (kIsWeb) return net();
    return FutureBuilder<File?>(
      future: _imgFile(url),
      builder: (ctx, snap) {
        if (snap.connectionState == ConnectionState.waiting) return net();
        final f = snap.data;
        if (f != null) {
          return Image.file(f,
              fit: BoxFit.cover,
              cacheWidth: thumbW,
              errorBuilder: (_, _, _) => _imgBroken());
        }
        return net();
      },
    );
  }

  Widget _imageBubble(String url) {
    final dpr = MediaQuery.of(context).devicePixelRatio.clamp(1.0, 3.0);
    final thumbW = (240 * dpr).round();
    ImageProvider provider(File? f) => ResizeImage.resizeIfNeeded(
        thumbW,
        null,
        f != null
            ? FileImage(f)
            : authNetworkImageProvider(url, mediaAuthHeaders(url),
                sizedByCaller: true));
    Widget box(ImageProvider p) => _StableImage(
          key: ValueKey(url),
          sizeKey: url,
          provider: p,
          loader: _imgLoader,
          broken: _imgBroken,
        );
    return GestureDetector(
      onTap: () => _openImageViewer(url),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(Radii.lg),
        child: kIsWeb
            ? box(provider(null))
            : FutureBuilder<File?>(
                future: _imgFile(url),
                builder: (ctx, snap) =>
                    snap.connectionState == ConnectionState.waiting
                        ? box(provider(null))
                        : box(provider(snap.data)),
              ),
      ),
    );
  }

  // ── Albums: photos sent together, shown as one grid ──────────────────────

  /// The album id a photo carries (meta.album.id), or null.
  /// A resend of a message this phone couldn't open ("Sent before this
  /// device was set up"): the original's id, else null. It's shown in the
  /// original's place, never as a bubble of its own. Read once per message.
  String? _resentOf(Map<String, dynamic> m) {
    final cached = m['__resentOf'];
    if (cached is String) return cached.isEmpty ? null : cached;
    String id = '';
    if ((m['message_type'] ?? 'text') == 'text' && m['is_deleted'] != true) {
      final r = _metaOf(m)?['resent_of'];
      if (r != null) id = r.toString();
    }
    m['__resentOf'] = id;
    return id.isEmpty ? null : id;
  }

  /// What a message says as shown: a text this phone couldn't open shows
  /// (and copies, forwards, quotes) the resend's words once one came.
  String _textOf(Map<String, dynamic> m) {
    final c = (m['content'] as String?) ?? '';
    if (c.trim() != SealIngress.lockedNoKey) return c;
    return _resentTextFor(m['id'].toString()) ?? c;
  }

  /// This phone can't read it (sent before it was set up), and no resend
  /// filled it in.
  bool _cantOpen(Map<String, dynamic> m) {
    final t = _textOf(m).trim();
    return t == SealIngress.lockedNoKey || t == SealIngress.lockedGroup;
  }

  /// The text a resend brought for the message [id], if one is in the chat.
  String? _resentTextFor(String id) {
    for (final m in _messages) {
      if (_resentOf(m) != id) continue;
      final t = _stripQuote((m['content'] as String?) ?? '').trim();
      if (t.isNotEmpty && t != SealIngress.lockedNoKey) return t;
    }
    return null;
  }

  String? _albumIdOf(Map<String, dynamic> m) {
    if (m['message_type'] != 'image' || m['is_deleted'] == true) return null;
    // One that failed to send stands on its own, so its ! retry shows.
    if (m['status'] == 'failed') return null;
    // Read from the message's extras once, then kept on the message (they
    // never change), so scrolling doesn't decode JSON for every photo.
    var id = m['__albumId'];
    if (id is! String) {
      final a = _metaOf(m)?['album'];
      id = a is Map ? (a['id']?.toString() ?? '') : '';
      m['__albumId'] = id;
    }
    return id.isEmpty ? null : id;
  }

  /// Are the messages at [a] and [b] photos of the same album, by the same
  /// person?
  bool _sameAlbum(int a, int b) {
    if (a < 0 || b < 0 || a >= _messages.length || b >= _messages.length) {
      return false;
    }
    final ma = _messages[a], mb = _messages[b];
    final id = _albumIdOf(ma);
    return id != null &&
        id == _albumIdOf(mb) &&
        ma['sender_id'].toString() == mb['sender_id'].toString();
  }

  /// An album photo that isn't the album's newest: the grid shows it, so its
  /// own row is left empty. (The list is newest-first.)
  bool _albumHidden(int msgIdx) => msgIdx > 0 && _sameAlbum(msgIdx, msgIdx - 1);

  /// Does the "seen" avatar sit under the message at [msgIdx]? An album's
  /// photos share one bubble, so a "seen" on any of them shows under it.
  bool _seenHere(int msgIdx) {
    final seen = _seenByFriendId;
    if (seen == null || _albumHidden(msgIdx)) return false;
    final msg = _messages[msgIdx];
    if (msg['id'].toString() == seen) return true;
    final album = _albumOf(msg);
    return album != null && album.any((m) => m['id'].toString() == seen);
  }

  /// For an album's newest photo: every photo in it, oldest first (null when
  /// it isn't an album of two or more).
  List<Map<String, dynamic>>? _albumOf(Map<String, dynamic> msg) {
    if (_albumIdOf(msg) == null) return null;
    // Remembered only while a frame is being built (outside it — a menu
    // action, a forward — the chat may be about to change: work it out).
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      return _findAlbum(msg);
    }
    final memo = _albumMemo ??= () {
      WidgetsBinding.instance.addPostFrameCallback((_) => _albumMemo = null);
      return <Map<String, dynamic>, List<Map<String, dynamic>>?>{};
    }();
    if (memo.containsKey(msg)) return memo[msg];
    return memo[msg] = _findAlbum(msg);
  }

  List<Map<String, dynamic>>? _findAlbum(Map<String, dynamic> msg) {
    final idx = _messages.indexOf(msg);
    if (idx < 0 || _albumHidden(idx)) return null;
    final out = <Map<String, dynamic>>[msg];
    var j = idx + 1;
    while (j < _messages.length && out.length < 60 && _sameAlbum(idx, j)) {
      out.add(_messages[j]);
      j++;
    }
    return out.length < 2 ? null : out.reversed.toList();
  }

  /// WhatsApp-style grid: 2 side by side, 3 as one wide over two, 4+ as a
  /// 2×2 with "+N" on the last tile. Tap a photo → the viewer at it (swipe
  /// for the rest).
  Widget _albumGrid(List<Map<String, dynamic>> photos) {
    // As wide as a single photo's bubble (240 at most), a little less on a
    // very narrow phone so it never overflows its bubble.
    final w = math.min(240.0, MediaQuery.sizeOf(context).width * 0.72 - 12);
    const gap = 3.0;
    final half = (w - gap) / 2;
    Widget tile(Map<String, dynamic> m, double tw, double th, {int more = 0}) {
      final rel = (m['media_url'] ?? '').toString();
      final local = m['__localBytes'];
      final pending = m['__pending'] == true;
      final locked = m['media_mime']?.toString() == SealMedia.uploadMime &&
          !SealMedia.isSealed(rel);
      final dpr = MediaQuery.of(context).devicePixelRatio.clamp(1.0, 3.0);
      Widget img;
      if (pending && local is Uint8List) {
        img = Image.memory(local,
            fit: BoxFit.cover, cacheWidth: (tw * dpr).round());
      } else if (locked || rel.isEmpty) {
        img = Container(
          color: Colors.black.withAlpha(30),
          child: Icon(locked ? Icons.lock_rounded : Icons.image_rounded,
              color: Colors.white70),
        );
      } else {
        img = _imageData(fullMediaUrl(rel));
      }
      return Semantics(
        image: true,
        button: !(pending || locked || rel.isEmpty),
        label: more > 0
            ? 'Photo ${photos.indexOf(m) + 1} of ${photos.length}, '
                'and $more more'
            : 'Photo ${photos.indexOf(m) + 1} of ${photos.length}',
        child: GestureDetector(
        onTap: pending || locked || rel.isEmpty
            ? null
            : () => _openImageViewer(fullMediaUrl(rel)),
        child: SizedBox(
          width: tw,
          height: th,
          child: Stack(fit: StackFit.expand, children: [
            img,
            if (pending)
              const Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Colors.white),
                ),
              ),
            if (more > 0)
              Container(
                color: Colors.black.withAlpha(115),
                alignment: Alignment.center,
                child: Text('+$more',
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 30,
                        fontWeight: FontWeight.w700)),
              ),
          ]),
        ),
        ),
      );
    }

    final n = photos.length;
    final Widget grid;
    if (n == 2) {
      grid = Row(mainAxisSize: MainAxisSize.min, children: [
        tile(photos[0], half, w * 0.62),
        const SizedBox(width: gap),
        tile(photos[1], half, w * 0.62),
      ]);
    } else if (n == 3) {
      grid = Column(mainAxisSize: MainAxisSize.min, children: [
        tile(photos[0], w, w * 0.52),
        const SizedBox(height: gap),
        Row(mainAxisSize: MainAxisSize.min, children: [
          tile(photos[1], half, w * 0.42),
          const SizedBox(width: gap),
          tile(photos[2], half, w * 0.42),
        ]),
      ]);
    } else {
      grid = Column(mainAxisSize: MainAxisSize.min, children: [
        Row(mainAxisSize: MainAxisSize.min, children: [
          tile(photos[0], half, half),
          const SizedBox(width: gap),
          tile(photos[1], half, half),
        ]),
        const SizedBox(height: gap),
        Row(mainAxisSize: MainAxisSize.min, children: [
          tile(photos[2], half, half),
          const SizedBox(width: gap),
          tile(photos[3], half, half, more: n - 4),
        ]),
      ]);
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(Radii.lg),
      child: grid,
    );
  }

  // Image + caption laid out as a card: the photo as a portrait thumbnail on
  // the left with the caption filling the space beside it, so a tall photo and
  // its text no longer leave a blank column. A compact look that is ours, not
  // the usual stacked photo-then-caption.
  // A linkified, wrappable text span for a caption (clickable URLs / emails),
  // shared by the image+caption layouts so text can flow around the photo.
  TextSpan _captionSpan(
      String caption, TextStyle style, TextStyle linkStyle) {
    final elements = linkify(
      caption,
      options: const LinkifyOptions(humanize: false),
      linkifiers: const [UrlLinkifier(), EmailLinkifier(), LooseUrlLinkifier()],
    );
    return buildTextSpan(
      elements,
      style: style,
      linkStyle: linkStyle,
      onOpen: (link) => _openLink(link.url),
    );
  }

  TextStyle _capStyle(Color c) =>
      (Theme.of(context).textTheme.bodyMedium ?? const TextStyle())
          .merge(TextStyle(color: c, fontSize: 15, height: 1.38));

  TextStyle _capLinkStyle(Color linkColor) => _capStyle(linkColor).copyWith(
        decoration: TextDecoration.underline,
        decorationColor: linkColor,
      );

  // Plain text bubble (no image), rendered through FloatColumn with the SAME
  // span + style + scaler as image captions — so every bubble, image or not,
  // shares one text engine and one font. Links stay tappable via _captionSpan.
  Widget _bubbleTextOnly(String text, Color textColor, Color linkColor) {
    // Rich inline formatting (*bold* _italic_ ~strike~ __underline__ `code`
    // ==highlight== ||spoiler|| + fractions + auto-links) plus block quotes
    // and bulleted/numbered lists. Selectable with a mouse (desktop/web).
    return FormattedText(
      text: text,
      style: _capStyle(textColor),
      linkStyle: _capLinkStyle(linkColor),
      onOpenLink: (url) => _openLink(url),
      codeBg: textColor.withValues(alpha: 0.12),
      highlightBg: const Color(0x66FFC107),
      spoilerCover: textColor.withValues(alpha: 0.40),
      quoteBar: linkColor,
      selectable: RendererBinding.instance.mouseTracker.mouseIsConnected,
      searchTerm: _searchTerm,
      searchBg: Theme.of(context).colorScheme.primary.withValues(alpha: 0.30),
    );
  }

  // Image + caption. The layout adapts to the caption so the bubble never
  // shows a dead gap: a caption long enough to wrap down the side of the photo
  // FLOATS (photo left, words beside it, then full-width below); a short one
  // STACKS under the photo instead of sitting beside it with blank space. Both
  // render their text through the same FloatColumn/WrappableText path (the
  // stack via _bubbleTextOnly) so the caption font matches every other bubble.
  Widget _imageCaption(
      String url, String caption, Color textColor, Color linkColor) {
    return LayoutBuilder(
      builder: (ctx, c) {
        final scaler = MediaQuery.textScalerOf(ctx);
        final maxW = c.maxWidth.isFinite ? c.maxWidth : 280.0;
        final span = _captionSpan(
            caption, _capStyle(textColor), _capLinkStyle(linkColor));
        // Float geometry: photo on the left, caption in the column beside it.
        final imgW = (maxW * 0.42).clamp(118.0, 160.0).toDouble();
        final imgH = imgW / 0.78; // _imageThumb uses aspectRatio 0.78
        final besideW = maxW - imgW - 10;
        final tp = TextPainter(
          text: span,
          textDirection: TextDirection.ltr,
          textScaler: scaler,
        )..layout(maxWidth: besideW > 40 ? besideW : maxW);
        // If the caption (wrapped at the beside width) runs most of the way
        // down the photo, floating fills the side nicely. If it is shorter it
        // would leave a blank gap beside the photo, so stack it below instead.
        final useFloat = tp.height >= imgH * 0.85;
        if (useFloat) {
          return FloatColumn(
            children: [
              Floatable(
                float: FCFloat.start,
                padding:
                    const EdgeInsetsDirectional.only(end: 10, bottom: 6),
                child: _imageThumb(url, imgW, 0.78),
              ),
              WrappableText(text: span, textScaler: scaler),
            ],
          );
        }
        // Stacked: photo on top, caption below, bubble sized to the photo width.
        final iw = (maxW * 0.52).clamp(150.0, 220.0).toDouble();
        return SizedBox(
          width: iw,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _imageThumb(url, iw, 0.82),
              const SizedBox(height: 6),
              _bubbleTextOnly(caption, textColor, linkColor),
            ],
          ),
        );
      },
    );
  }

  // Back (gesture / app-bar arrow) closes the open photo before leaving chat.
  Widget _wrapViewerBack(Widget child) => PopScope(
        canPop: _viewerImages == null && _mediaBrowser == null,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          if (_viewerImages != null) {
            _closeViewer();
          } else {
            _closeMediaBrowser();
          }
        },
        child: child,
      );

  // Desktop/web: Ctrl/Cmd+V pastes a clipboard IMAGE (e.g. a screenshot) into
  // the composer's preview + caption flow. Text paste, undo (Ctrl+Z), redo and
  // the other standard field shortcuts are Flutter defaults and keep working —
  // this only adds image paste on top.
  /// Web: drop a song dragged from the music player's queue onto this chat
  /// → it's sent here (a DM sends straight away; a group opens the share
  /// sheet). A soft card says what will happen while hovering.
  Widget _songDropTarget(Widget child) {
    if (!kIsWeb) return child;
    return DragTarget<WebSongDrag>(
      onWillAcceptWithDetails: (_) => playbackBus.webShareAt != null,
      onAcceptWithDetails: (d) {
        final i = d.data.index;
        if (!_isGroup &&
            widget.friendId > 0 &&
            playbackBus.webSendAtTo != null) {
          playbackBus.webSendAtTo!(i, widget.friendId);
        } else {
          playbackBus.webShareAt?.call(i);
        }
      },
      builder: (ctx, cand, _) {
        final scheme = Theme.of(ctx).colorScheme;
        final song = cand.isEmpty ? null : cand.first;
        return Stack(children: [
          child,
          if (song != null)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  margin: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(Radii.xl),
                    border: Border.all(color: scheme.primary, width: 2),
                  ),
                  alignment: Alignment.center,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 18, vertical: 12),
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      borderRadius: BorderRadius.circular(Radii.xl),
                      boxShadow: [
                        BoxShadow(
                            color: Colors.black.withValues(alpha: 0.15),
                            blurRadius: Depth.lg,
                            offset: const Offset(0, 6)),
                      ],
                    ),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.send_rounded, color: accentInk(scheme)),
                      const SizedBox(width: 10),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 280),
                        child: Text(
                            _isGroup
                                ? 'Drop to share “${song.title}”'
                                : 'Drop to send “${song.title}” here',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: scheme.onSurface)),
                      ),
                    ]),
                  ),
                ),
              ),
            ),
        ]);
      },
    );
  }

  Widget _pasteWrapper(Widget child) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.keyV &&
            (HardwareKeyboard.instance.isControlPressed ||
                HardwareKeyboard.instance.isMetaPressed)) {
          _tryPasteAttachment();
        }
        return KeyEventResult.ignored;
      },
      child: child,
    );
  }

  Future<void> _tryPasteImage() async {
    Uint8List? bytes;
    try {
      bytes = await _clipboardTry(() => Pasteboard.image);
    } catch (_) {
      // No image on the clipboard (or unsupported) — the default text paste
      // already handled the keystroke.
      return;
    }
    if (bytes == null || bytes.isEmpty || !mounted) return;
    // Windows hands a screenshot over as a BMP (uncompressed, ~8 MB for a
    // full screen): send a PNG instead, made off the UI thread.
    if (bytes.length > 2 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
      final png = await compute(_bmpToPng, bytes);
      if (png == null || !mounted) return;
      bytes = png;
    }
    final ts = DateTime.now().millisecondsSinceEpoch;
    await _previewAndSendImage(bytes, 'pasted_$ts.png', 'image/png');
  }

  /// Windows: Ctrl+V opens the clipboard for the text paste at the same
  /// moment we read it for an image or files, and only one reader may hold
  /// it — the loser fails ("open clipboard failed") and the screenshot was
  /// silently dropped. Try again a few times, a moment apart.
  Future<T?> _clipboardTry<T>(Future<T?> Function() read) async {
    Object? last;
    for (var i = 0; i < 4; i++) {
      try {
        return await read();
      } catch (e) {
        last = e;
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
    }
    throw last ?? StateError('clipboard');
  }

  // Ctrl/Cmd+V: first try FILES copied from a file manager (APK, PDF, Excel,
  // ...), then an image, then fall through to the default text paste.
  Future<void> _tryPasteAttachment() async {
    // On web, clipboard files arrive via the DOM paste listener instead
    // (browsers don't expose them to the key handler / pasteboard).
    if (kIsWeb) return;
    try {
      final paths =
          await _clipboardTry(() => Pasteboard.files()) ?? const <String>[];
      if (paths.isNotEmpty) {
        await _pasteFilesFlow(paths);
        return;
      }
    } catch (_) {/* no files on the clipboard */}
    await _tryPasteImage();
  }

  Future<void> _pasteFilesFlow(List<String> paths) async {
    const imgExt = ['jpg', 'jpeg', 'png', 'gif', 'webp'];
    final fileCap = PlanLimits.instance.fileBytes; // my plan's size
    const ephemeralOver = 15 * 1024 * 1024; // big files: cache-then-purge
    // Photos go together, after the files, as one "Photo i of N" batch.
    final photos =
        <({Future<Uint8List> Function() load, String name, String mime})>[];
    var asked = false; // the first FILE (not photo) gets the caption sheet
    for (var i = 0; i < paths.length; i++) {
      final path = paths[i];
      List<int> bytes;
      try {
        bytes = await readFileBytes(path);
      } catch (_) {
        if (mounted) {
          showToast(context, 'Could not read that file',
              type: ToastType.error);
        }
        continue;
      }
      if (bytes.isEmpty) continue;
      final name = path.split(RegExp(r'[\\/]+')).last;
      final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
      if (imgExt.contains(ext)) {
        final held = Uint8List.fromList(bytes);
        photos.add((load: () async => held, name: name, mime: _mimeForExt(ext)));
        continue;
      }
      if (bytes.length > fileCap) {
        if (mounted) {
          showToast(context, '"$name" is too large to send (${PlanLimits.instance.fileNote}).',
              type: ToastType.error);
        }
        continue;
      }
      // Only the FIRST file gets the caption sheet; extra files send plain so a
      // multi-file paste isn't a caption gauntlet.
      String? caption = '';
      if (!asked) {
        asked = true;
        caption = await _askFileCaption(name);
        if (caption == null) return; // cancelled the whole paste
      }
      await _uploadAndSend(
        bytes: bytes,
        filename: name,
        mime: _mimeForExt(ext),
        type: 'file',
        caption: caption,
        // Large files ride as ephemeral: the server purges the bytes once the
        // recipient caches them (or after the TTL), so a 200 MB file never
        // lives on the server long-term.
        ephemeral: bytes.length > ephemeralOver,
      );
    }
    if (photos.isNotEmpty) await _sendPhotoBatch(photos);
  }

  // Compact caption panel (file chip + caption field + send) that stands in
  // for the composer while a pasted file is awaiting its caption. WhatsApp-
  // style: it lives in the conversation's input slot, not over the whole app.
  Widget _buildFileCaptionBar(ColorScheme scheme) {
    final name = _captionFileName ?? '';
    final isVideo = _captionIcon == Icons.videocam_rounded;
    final captionCtrl = _captionCtrl;
    if (captionCtrl == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(Radii.lg),
              border: Border.all(
                  color: scheme.outlineVariant.withValues(alpha: 0.5)),
            ),
            child: Row(
              children: [
                if (isVideo)
                  // The clip itself: its first frame with a play mark (or
                  // a soft tile with the camera when there's no frame).
                  ClipRRect(
                    borderRadius: BorderRadius.circular(Radii.md),
                    child: SizedBox(
                      width: 56,
                      height: 56,
                      child: Stack(fit: StackFit.expand, children: [
                        if (_captionThumb != null)
                          Image.memory(_captionThumb!,
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                              cacheWidth: 168) // a 56 px tile
                        else
                          ColoredBox(
                              color: scheme.primary.withValues(alpha: 0.14)),
                        Center(
                          child: Container(
                            width: 24,
                            height: 24,
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.45),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(Icons.play_arrow_rounded,
                                color: Colors.white, size: 18),
                          ),
                        ),
                      ]),
                    ),
                  )
                else
                  Container(
                    width: 38,
                    height: 38,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: scheme.primary.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(Radii.md),
                    ),
                    child: Icon(_captionIcon,
                        color: accentInk(scheme), size: 20),
                  ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        if (isVideo) ...[
                          Icon(Icons.videocam_rounded,
                              size: 16, color: accentInk(scheme)),
                          const SizedBox(width: 6),
                        ],
                        Flexible(
                          child: Text(isVideo ? 'Video' : name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onSurface)),
                        ),
                      ]),
                      if (_captionMeta != null || _captionNote != null)
                        Text(
                            [?_captionMeta, ?_captionNote].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 11.5,
                                color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded, size: 18),
                  color: scheme.onSurfaceVariant,
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Cancel',
                  onPressed: _cancelFileCaption,
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                // Same pill (and keystroke ticks) as the chat composer.
                child: AlutaComposerField(
                  controller: captionCtrl,
                  hint: 'Add a caption…',
                  maxLines: 4,
                  autofocus: true,
                  onSubmit: _submitFileCaption,
                ),
              ),
              const SizedBox(width: 6),
              Material(
                color: scheme.primary,
                shape: const CircleBorder(),
                child: IconButton(
                  icon: Icon(Icons.send_rounded, color: readableOn(scheme.primary)),
                  onPressed: _submitFileCaption,
                  tooltip: 'Send',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A clipboard BMP → PNG (runs in an isolate; null when it can't be read).
Uint8List? _bmpToPng(Uint8List bmp) {
  try {
    final im = img.decodeBmp(bmp);
    if (im == null) return null;
    return Uint8List.fromList(img.encodePng(im, level: 4));
  } catch (_) {
    return null;
  }
}
