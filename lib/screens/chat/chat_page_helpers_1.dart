part of '../chat_page.dart';

// Split out of chat_page.dart (pure code movement, no behaviour change):
// helper methods of _ChatPageState that don't call setState, moved into a
// private extension. A library `part`, so it shares the page's imports
// and reaches every private field and method.

extension _ChatPageHelpers1 on _ChatPageState {
  Map<String, dynamic>? _otherMember(Map<String, dynamic> s) {
    final members = (s['members'] as List?) ?? const [];
    for (final m in members) {
      if (m is Map && (m['id']).toString() != _myId) {
        return Map<String, dynamic>.from(m);
      }
    }
    return null;
  }

  String _spaceTitle(Map<String, dynamic> s) {
    final name = (s['name'] ?? '').toString().trim();
    if (name.isNotEmpty) return name;
    final who = ContactNames.instance.displayName(
            of: _otherMember(s),
            registered: (_otherMember(s)?['username'] ?? '').toString())
        .trim();
    return who.isNotEmpty ? 'You & $who' : 'Our Space';
  }

  String _spacePartnerName(Map<String, dynamic> s) {
    final who = ContactNames.instance.displayName(
            of: _otherMember(s),
            registered: (_otherMember(s)?['username'] ?? '').toString())
        .trim();
    return who.isNotEmpty ? who : 'your partner';
  }

  /// Choose which bonded space to keep into. Auto when there's just one; a small
  /// sheet (partner's space pre-marked) when there are several. Null = cancel.
  Future<Map<String, dynamic>?> _pickKeepSpace() async {
    if (_mySpaces.isEmpty) return null;
    if (_mySpaces.length == 1) return _mySpaces.first;
    final def = _defaultKeepSpaceId;
    final chosenId = await showAdaptiveSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (bctx) {
        final scheme = Theme.of(bctx).colorScheme;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 2, 20, 8),
                child: Text('Keep to\u2026',
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface)),
              ),
              for (final s in _mySpaces)
                ListTile(
                  leading: CircleAvatar(
                    radius: 20,
                    backgroundColor: scheme.primaryContainer,
                    child: Icon(Icons.favorite_rounded,
                        size: 18, color: accentInk(scheme)),
                  ),
                  title: Text(_spaceTitle(s)),
                  trailing: (s['id'] as num?)?.toInt() == def
                      ? Icon(Icons.star_rounded,
                          size: 18, color: accentInk(scheme))
                      : null,
                  onTap: () =>
                      Navigator.pop(bctx, (s['id'] as num?)?.toInt()),
                ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (chosenId == null) return null;
    for (final s in _mySpaces) {
      if ((s['id'] as num?)?.toInt() == chosenId) return s;
    }
    return null;
  }

  // ── Harmony / Our Space actions from a chat bubble ──────────────────────────
  /// A chat 'file' message that is actually a video (by mime or extension).
  bool _isVideoMsg(Map<String, dynamic> msg) {
    final mime = (msg['media_mime'] as String?)?.toLowerCase() ?? '';
    if (mime.startsWith('video/')) return true;
    final name = (msg['media_name'] as String?)?.toLowerCase() ?? '';
    return name.endsWith('.mp4') ||
        name.endsWith('.mov') ||
        name.endsWith('.webm') ||
        name.endsWith('.mkv') ||
        name.endsWith('.m4v') ||
        name.endsWith('.avi');
  }

  /// Which bubbles get the subtle quick "keep to Our Space" star on their
  /// side: real captured media — a photo, a video, a voice note / audio, or a
  /// song. GIFs/stickers (image/gif), text, call/live logs and plain files
  /// stay clean (they keep the press-and-hold menu, where Keepsake lives).
  bool _isQuickKeepBubble(Map<String, dynamic> msg) {
    if ((msg['media_url'] as String? ?? '').isEmpty) return false;
    final type = (msg['message_type'] as String?) ?? 'text';
    final mime = (msg['media_mime'] as String?)?.toLowerCase() ?? '';
    final name = (msg['media_name'] as String?)?.toLowerCase() ?? '';
    final isGif = mime.contains('gif') || name.endsWith('.gif');
    switch (type) {
      case 'audio': // voice note / audio
        return true;
      case 'song':
        return true;
      case 'video':
        return true;
      case 'image':
        return !isGif; // real photos only — GIFs/stickers stay clean
      case 'file':
        return _isVideoMsg(msg);
      default:
        return false;
    }
  }

  /// Can this bubble become my status? Text, a photo / video / GIF, or a
  /// song — never a secret heart (personal by design), a deleted or unsent
  /// message, a call / live log, a voice note or a file.
  bool _canShareAsStatus(Map<String, dynamic> msg) {
    if ((msg['message_type'] ?? 'text') == 'heart') return false;
    if (msg['is_deleted'] == true) return false;
    if ((msg['id']?.toString() ?? 'tmp-').startsWith('tmp-')) return false;
    final t = (msg['message_type'] ?? 'text').toString();
    if (t == 'text') {
      return _stripQuote((msg['content'] as String?) ?? '').trim().isNotEmpty;
    }
    if (t == 'image' || t == 'video') {
      return ((msg['media_url'] as String?) ?? '').isNotEmpty;
    }
    return t == 'song';
  }

  /// Message ⋮ → "Share as status". Someone else's photo / words go to MY
  /// circle for 24 h, so that asks once first; my own goes straight up.
  /// The bytes are re-uploaded as mine (the server only lets me post my own
  /// media), and the usual "Posting… → Posted ✓" shows on Your story.
  Future<void> _shareMsgAsStatus(Map<String, dynamic> msg) async {
    final isMe = msg['sender_id'].toString() == _myId;
    final t = (msg['message_type'] ?? 'text').toString();
    final rel = (msg['media_url'] as String?) ?? '';
    final words = _stripQuote((msg['content'] as String?) ?? '').trim();
    final fromOther = isMe
        ? null
        : 'It came from someone else — make sure they’d be happy with your '
            'circle seeing it.';
    // Words, a song or a GIF: preview + colours + an optional line, in one
    // step (the sheet carries the "someone else's" note itself).
    if (t == 'text' || t == 'song' || rel.startsWith('http')) {
      final ta = t == 'song' ? splitTitleArtist(_songTitleOf(msg)) : null;
      final pick = await pickStatusColours(
        context,
        kind: t == 'text'
            ? QuickStatusKind.text
            : t == 'song'
                ? QuickStatusKind.music
                : QuickStatusKind.sticker,
        text: t == 'text' ? words : '',
        title: ta?.$1 ?? '',
        artist: ta?.$2 ?? '',
        stickerUrl: rel.startsWith('http') ? rel : null,
        note: fromOther,
      );
      if (pick == null || !mounted) return;
      showToast(context, 'Posting as your status…', type: ToastType.info);
      final cap = pick.text.isEmpty ? null : pick.text;
      final res = t == 'text'
          ? await ApiService().createStory(
              kind: 'text', caption: pick.text, background: pick.background)
          : t == 'song'
              ? await ApiService().createStory(
                  kind: 'music',
                  musicTitle: ta!.$1,
                  musicArtist: ta.$2,
                  caption: cap,
                  background: pick.background)
              : await ApiService().createStory(
                  kind: 'sticker',
                  musicArtUrl: rel,
                  caption: cap,
                  background: pick.background);
      if (!mounted) return;
      showToast(
          context,
          res != null
              ? 'Posted ✓ — it’s on “Your story” in Circle'
              : 'Couldn’t post it — check your connection and try again',
          type: res != null ? ToastType.success : ToastType.error);
      return;
    }
    // A photo / video keeps its own picture (no colours to pick).
    if (!isMe) {
      final what = t == 'video' ? 'this video' : 'this photo';
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('Share as your status?'),
          content: Text('Your circle will see $what on your status for 24 '
              'hours. It came from someone else — make sure they’d be happy '
              'with that.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(d, true),
                child: const Text('Share')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    showToast(context, 'Posting as your status…', type: ToastType.info);
    Map<String, dynamic>? res;
    {
      final mime = (msg['media_mime'] as String?) ??
          (t == 'video' ? 'video/mp4' : 'image/jpeg');
      // 🔒 A fresh copy for the status, locked with my Stories key when
      // everyone who may see it can open it (no longer a normal copy).
      String? assetId;
      try {
        final bytes = await _openedBytesOf(rel, t);
        if (bytes != null && bytes.isNotEmpty) {
          assetId = await ApiService().uploadStoryMedia(
              bytes: bytes,
              filename: t == 'video' ? 'status.mp4' : 'status.jpg',
              mime: mime);
        }
      } catch (_) {}
      if (assetId != null) {
        res = await ApiService().createStory(
            kind: t == 'video' ? 'video' : 'photo',
            mediaAssetId: assetId,
            mediaMime: mime,
            caption: words.isEmpty ? null : words);
      }
    }
    if (!mounted) return;
    showToast(
        context,
        res != null
            ? 'Posted ✓ — it’s on “Your story” in Circle'
            : 'Couldn’t post it — check your connection and try again',
        type: res != null ? ToastType.success : ToastType.error);
  }

  // A friendly song title for a 'song' bubble (its spoken title lives in
  // `content`, falling back to the file name).
  String _songTitleOf(Map<String, dynamic> msg) {
    final text = _stripQuote((msg['content'] as String?) ?? '').trim();
    if (text.isNotEmpty) return text;
    final name = (msg['media_name'] as String?)?.trim();
    return (name != null && name.isNotEmpty) ? name : 'A song';
  }

  /// Capture a DURABLE, moment-owned server copy of a kept media file so the
  /// moment survives the chat's store-and-forward purge — and so the partner,
  /// who may never have been in the source chat, can fetch it through Our Space.
  /// Reads the device's local cache first (what it already holds), falls back to
  /// a server fetch while the bytes are still there, then re-uploads them as a
  /// NON-ephemeral asset. Returns the new ref, or [rel] unchanged on any failure
  /// so keeping never hard-fails.
  ///
  /// 🔒 [spaceId]: the copy is for Our Space — locked on this phone when its
  /// members' Aluta can open it (the address then carries its key, which
  /// [ApiService.addMoment] seals beside the moment). Only for moments: a
  /// playlist / dedication copy goes as before.
  Future<String> _durableMediaRef(String rel, String mime,
      {int? spaceId}) async {
    if (rel.isEmpty || rel.startsWith('http')) return rel;
    try {
      final url = fullMediaUrl(rel);
      // Opened bytes (a sealed file is unlocked here, never re-uploaded
      // locked without its key) — device copy first, then the server.
      List<int>? bytes;
      if (!kIsWeb) {
        // A song lives in the song cache (the server lets it go once it's
        // delivered — a sealed one too, opened here).
        try {
          final id = SongCache.assetId(rel);
          final p = id == null
              ? null
              : await SongCache.cachedPath(id, mime: mime);
          if (p != null) bytes = await File(p).readAsBytes();
        } catch (_) {}
      }
      if (!kIsWeb && (bytes == null || bytes.isEmpty)) {
        try {
          final f =
              await MediaStore.instance.getFile(url, mediaAuthHeaders(url));
          if (f != null) bytes = await f.readAsBytes();
        } catch (_) {}
      }
      if (bytes == null || bytes.isEmpty) {
        bytes = await MediaStore.instance.bytes(url, mediaAuthHeaders(url));
      }
      if (bytes == null || bytes.isEmpty) {
        // Never hand a sealed address (it carries the key) onward.
        return SealMedia.isSealed(rel) ? '' : rel;
      }
      final name = SealMedia.bare(rel).split('/').last;
      if (spaceId != null) {
        final kind = mime.startsWith('image/')
            ? 'image'
            : mime.startsWith('video/')
                ? 'video'
                : mime.startsWith('audio/')
                    ? 'audio'
                    : 'file';
        final u = await ApiService().uploadSpaceMedia(spaceId, bytes,
            filename: name.isEmpty ? 'keepsake' : name,
            mime: mime.isNotEmpty ? mime : 'application/octet-stream',
            kind: kind);
        if (u != null && u.isNotEmpty) return u;
        return SealMedia.isSealed(rel) ? '' : rel;
      }
      final up = await ApiService().uploadMedia(
        bytes: bytes,
        filename: name.isEmpty ? 'keepsake' : name,
        mime: mime.isNotEmpty ? mime : 'application/octet-stream',
        ephemeral: false,
      );
      final newUrl = (up?['url'] as String?) ?? '';
      if (newUrl.isNotEmpty) return newUrl;
      return SealMedia.isSealed(rel) ? '' : rel;
    } catch (_) {
      return SealMedia.isSealed(rel) ? '' : rel;
    }
  }

  /// Keep [msg] into Our Space as a PinnedMoment, mapping the bubble type to a
  /// moment kind: text→note, photo→photo, voice→voice, song→song.
  Future<void> _keepsakeMessage(Map<String, dynamic> msg) async {
    final space = await _pickKeepSpace();
    if (space == null || !mounted) return;
    final sid = (space['id'] as num).toInt();
    final type = (msg['message_type'] as String?) ?? 'text';
    final rel = (msg['media_url'] as String?) ?? '';
    final mime = (msg['media_mime'] as String?)?.toLowerCase() ?? '';
    final text = _stripQuote((msg['content'] as String?) ?? '').trim();
    String kind;
    String? ref;
    String? caption;
    switch (type) {
      case 'image':
        // A kept GIF/sticker (image/gif) gets its own kind so Our Space labels
        // it "A GIF" (and still animates) instead of flattening to a photo.
        kind = ((mime).contains('gif') ||
                ((msg['media_name'] as String?) ?? '')
                    .toLowerCase()
                    .endsWith('.gif'))
            ? 'gif'
            : 'photo';
        ref = rel;
        break;
      case 'audio':
        kind = 'voice';
        ref = rel;
        break;
      case 'song':
        kind = 'song';
        ref = jsonEncode({'title': _songTitleOf(msg), 'ref': rel});
        break;
      case 'video':
        kind = 'video';
        ref = rel;
        break;
      case 'file':
        if (_isVideoMsg(msg) && rel.isNotEmpty) {
          kind = 'video';
          ref = rel;
        } else {
          final label = _replyQuoteText(msg).trim();
          if (label.isEmpty) {
            showToast(context, 'This can only be kept from Our Space',
                type: ToastType.info);
            return;
          }
          kind = 'note';
          caption = label;
        }
        break;
      case 'text':
        if (text.isEmpty) {
          showToast(context, 'Nothing to keep here', type: ToastType.info);
          return;
        }
        // A kept line IS its own words, so it keeps in one tap; the text lands
        // in `caption`, which is what the moment card renders.
        kind = 'note';
        caption = text;
        break;
      case 'heart':
        // The heart ITSELF is kept: Our Space shows who / mood / when and
        // reopens the very letter (note + photo / clip / song / voice) from
        // Love letters — the note never travels into the moment.
        final hid = int.tryParse(msg['id']?.toString() ?? '');
        if (hid == null) {
          showToast(context, 'Send it first, then keep it',
              type: ToastType.info);
          return;
        }
        final hMime = (msg['media_mime'] as String?)?.toLowerCase() ?? '';
        final hName = (msg['media_name'] as String?) ?? '';
        final mediaKind = rel.isEmpty
            ? null
            : hMime.startsWith('image/')
                ? 'photo'
                : hMime.startsWith('video/')
                    ? 'video'
                    : hMime.startsWith('audio/')
                        ? (hName.startsWith('heart_voice') ? 'voice' : 'song')
                        : null;
        kind = 'heart';
        // A private snapshot travels with the keep (shown only when the
        // letter is opened, never on the card), with its own durable copy of
        // the photo / song — so the pin still opens after the chat is cleared.
        // A still-sealed heart has no words yet: it falls back to the letter.
        final unlockAt = DateTime.tryParse('${msg['unlock_at'] ?? ''}');
        final sealed =
            unlockAt != null && DateTime.now().toUtc().isBefore(unlockAt.toUtc());
        final note = (msg['content'] as String?) ?? '';
        String? snapMedia;
        if (!sealed && rel.isNotEmpty) {
          snapMedia = await _durableMediaRef(rel, hMime, spaceId: sid);
          if (!mounted) return;
        }
        ref = jsonEncode({
          'mid': hid,
          'ts': msg['timestamp'],
          'mood': msg['heart_mood'] ?? 'love',
          'from': msg['sender_id'],
          'media': ?mediaKind,
          if (mediaKind == 'song')
            'title': hName.contains('.')
                ? hName.substring(0, hName.lastIndexOf('.'))
                : hName,
          if (!sealed)
            'snap': {
              'note': note,
              'media_url': ?snapMedia,
              if (snapMedia != null) 'media_mime': hMime,
              if (snapMedia != null) 'media_name': hName,
            },
        });
        break;
      default:
        // call / live / location / contact / file — keep a friendly label.
        final label = _replyQuoteText(msg).trim();
        if (label.isEmpty) {
          showToast(context, 'This can only be kept from Our Space',
              type: ToastType.info);
          return;
        }
        kind = 'note';
        caption = label;
    }
    // For photo / voice / song, let the keeper add an optional one-line note —
    // warmth about the two of them ("so you"), never where it came from, so the
    // moment stays pointed at the couple rather than a third person. The
    // original chat caption is deliberately NOT carried across.
    if (kind == 'photo' ||
        kind == 'voice' ||
        kind == 'song' ||
        kind == 'video' ||
        kind == 'gif') {
      final note = await _keepsakeNoteSheet(msg, type, space);
      if (note == null || !mounted) return; // cancelled
      final t = note.trim();
      caption = t.isEmpty ? null : t;
      // Durable, moment-owned copy (see _durableMediaRef) so the photo / voice
      // / song never breaks after the chat media is purged. (A GIF is an
      // external CDN url, so _durableMediaRef returns it unchanged.)
      final durable = await _durableMediaRef(
          rel, mime.isNotEmpty ? mime : (type == 'image' ? 'image/jpeg' : ''),
          spaceId: sid);
      if (!mounted) return;
      if (durable.isEmpty && rel.isNotEmpty) {
        showToast(context, 'Could not keep that — check your connection',
            type: ToastType.error);
        return;
      }
      ref = (kind == 'song')
          ? jsonEncode({'title': _songTitleOf(msg), 'ref': durable})
          : durable;
    }
    final res = await ApiService()
        .addMoment(sid, kind: kind, ref: ref, caption: caption);
    if (!mounted) return;
    if (res != null) spaceEventBus.value++;
    showToast(
        context,
        res != null ? 'Kept in Our Space 💛' : 'Could not keep that',
        type: res != null ? ToastType.success : ToastType.error);
  }

  /// A small sheet shown when keeping a photo / voice / song: a preview of what
  /// is being kept, an OPTIONAL note (with emoji + quick warmth chips), and a
  /// reminder of which space it lands in. Returns the note text (possibly empty)
  /// on Keep, or null if cancelled. Warmth for the two of them — it never
  /// records where the content came from.
  Future<String?> _keepsakeNoteSheet(
      Map<String, dynamic> msg, String type, Map<String, dynamic> space) {
    final ctrl = TextEditingController();
    final rel = (msg['media_url'] as String?) ?? '';
    final dest = _spaceTitle(space);
    const chips = <String>[
      'so you 🥰',
      'this made me smile',
      'us 🥹',
      'never forget this',
      'my favourite',
    ];
    final noteFocus = FocusNode();
    final sheet = showAdaptiveSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (bctx) {
        final scheme = Theme.of(bctx).colorScheme;
        bool showEmoji = false;
        Widget preview;
        if (type == 'image' && rel.isNotEmpty) {
          final url = fullMediaUrl(rel);
          preview = ClipRRect(
            borderRadius: BorderRadius.circular(Radii.lg),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 180),
              child: authNetworkImage(
                url: url,
                headers: mediaAuthHeaders(url),
                fit: BoxFit.cover,
                width: double.infinity,
                cacheWidth: 900,
              ),
            ),
          );
        } else {
          final isVid = _isVideoMsg(msg);
          final icon = isVid
              ? Icons.movie_rounded
              : (type == 'song'
                  ? Icons.music_note_rounded
                  : (type == 'audio'
                      ? Icons.mic_rounded
                      : Icons.sticky_note_2_rounded));
          final label = isVid
              ? ((msg['media_name'] as String?)?.trim().isNotEmpty == true
                  ? (msg['media_name'] as String).trim()
                  : 'Video')
              : (type == 'song'
                  ? _songTitleOf(msg)
                  : (type == 'audio' ? 'Voice message' : 'Moment'));
          preview = Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Color.alphaBlend(
                  scheme.primary.withValues(alpha: 0.08), scheme.surface),
              borderRadius: BorderRadius.circular(Radii.lg),
              border: Border.all(
                  color: scheme.outlineVariant.withValues(alpha: 0.5)),
            ),
            child: Row(
              children: [
                Icon(icon, color: accentInk(scheme)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
              ],
            ),
          );
        }
        return StatefulBuilder(
          builder: (bctx, setSheet) {
            return Padding(
              padding: EdgeInsets.only(
                  left: 20,
                  right: 20,
                  top: 2,
                  bottom: MediaQuery.of(bctx).viewInsets.bottom + 16),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.auto_awesome_rounded,
                            size: 20, color: accentInk(scheme)),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text('Keep in Our Space',
                              style: TextStyle(
                                  fontSize: 17, fontWeight: FontWeight.w700)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(Icons.lock_rounded,
                            size: 13, color: scheme.onSurfaceVariant),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                              'Private to $dest — only you two see it',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 12,
                                  color: scheme.onSurfaceVariant)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    preview,
                    const SizedBox(height: 14),
                    TextField(
                      controller: ctrl,
                      focusNode: noteFocus,
                      autofocus: true,
                      minLines: 1,
                      maxLines: 3,
                      textCapitalization: TextCapitalization.sentences,
                      onTap: () {
                        if (showEmoji) setSheet(() => showEmoji = false);
                      },
                      decoration: InputDecoration(
                        hintText: 'Add a note for you two… (optional)',
                        filled: true,
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(Radii.lg)),
                        // The same 😊 / ⌨ as every composer (floating card
                        // on desktop; ⌨ straight back to typing).
                        suffixIcon: Builder(
                          builder: (btn) => IconButton(
                            tooltip: showEmoji ? 'Keyboard' : 'Emoji',
                            icon: Icon(
                                showEmoji
                                    ? Icons.keyboard_rounded
                                    : Icons.emoji_emotions_outlined,
                                color: accentInk(scheme)),
                            onPressed: () {
                              final open = toggleComposerEmoji(
                                  button: btn,
                                  controller: ctrl,
                                  focus: noteFocus,
                                  open: showEmoji);
                              if (open != showEmoji) {
                                setSheet(() => showEmoji = open);
                              }
                            },
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final c in chips)
                          ActionChip(
                            label: Text(c,
                                style: const TextStyle(fontSize: 12.5)),
                            visualDensity: VisualDensity.compact,
                            onPressed: () => _appendNote(ctrl, c),
                          ),
                      ],
                    ),
                    // Trades places with the keyboard, like every composer.
                    KeyboardSwapPanel(
                      open: showEmoji,
                      builder: (h) => _emojiPickerFor(scheme, ctrl, height: h),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                            onPressed: () => Navigator.pop(bctx, null),
                            child: const Text('Cancel')),
                        const SizedBox(width: 8),
                        FilledButton.icon(
                          onPressed: () => Navigator.pop(bctx, ctrl.text),
                          icon: const Icon(Icons.auto_awesome_rounded,
                              size: 18),
                          label: const Text('Keep'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    // Freed once the sheet has finished sliding away.
    sheet.whenComplete(() =>
        Future.delayed(const Duration(seconds: 1), noteFocus.dispose));
    return sheet;
  }

  /// Append a quick note suggestion / emoji to the keepsake note field.
  void _appendNote(TextEditingController c, String text) {
    final base = c.text.trimRight();
    c.text = base.isEmpty ? text : '$base $text';
    c.selection = TextSelection.collapsed(offset: c.text.length);
  }

  /// Pin a shared song into the couple's Our Playlist (Soundtrack of Us).
  Future<void> _addSongToPlaylist(Map<String, dynamic> msg) async {
    final space = await _pickKeepSpace();
    if (space == null || !mounted) return;
    final sid = (space['id'] as num).toInt();
    final rel = (msg['media_url'] as String?) ?? '';
    final durable =
        await _durableMediaRef(rel, (msg['media_mime'] as String?) ?? '');
    if (!mounted) return;
    final res = await ApiService().addTrack(sid,
        title: _songTitleOf(msg), ref: durable, source: 'share');
    if (!mounted) return;
    if (res != null) spaceEventBus.value++;
    showToast(
        context,
        res != null ? 'Added to Our Playlist 🎵' : 'Could not add that',
        type: res != null ? ToastType.success : ToastType.error);
  }

  /// Dedicate a shared song to the partner — a one-line note turns it into a
  /// feeling. Reuses the dedication flow already in Our Space.
  Future<void> _dedicateSong(Map<String, dynamic> msg) async {
    final space = await _pickKeepSpace();
    if (space == null || !mounted) return;
    final sid = (space['id'] as num).toInt();
    final rel = (msg['media_url'] as String?) ?? '';
    final title = _songTitleOf(msg);
    final note = await _promptDedicationNote(title);
    if (note == null) return; // cancelled
    final trimmed = note.trim();
    final durable =
        await _durableMediaRef(rel, (msg['media_mime'] as String?) ?? '');
    if (!mounted) return;
    final res = await ApiService().createDedication(sid,
        title: title, ref: durable, note: trimmed.isEmpty ? null : trimmed);
    if (!mounted) return;
    if (res != null) spaceEventBus.value++;
    showToast(
        context,
        res != null
            ? 'Dedicated to ${_spacePartnerName(space)} 💫'
            : 'Could not dedicate',
        type: res != null ? ToastType.success : ToastType.error);
  }

  /// A small sheet to add an optional note when dedicating a song from a bubble.
  /// Returns the note text (possibly empty) on confirm, or null if cancelled.
  Future<String?> _promptDedicationNote(String title) {
    final ctrl = TextEditingController();
    return showDialog<String?>(
      context: context,
      builder: (dctx) {
        final scheme = Theme.of(dctx).colorScheme;
        return AlertDialog(
          title: const Text('Dedicate this song'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.music_note_rounded,
                      size: 18, color: accentInk(scheme)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              TextField(
                controller: ctrl,
                autofocus: true,
                minLines: 1,
                maxLines: 3,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  hintText: 'Say why… (optional)',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dctx, null),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(dctx, ctrl.text),
                child: const Text('Dedicate')),
          ],
        );
      },
    );
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
  }

  // ── Keepalive: ping the server every 60s while chat is open and active ──
  void _startKeepAlive() {
    _keepAliveTimer?.cancel();
    _keepAliveTimer = Timer.periodic(const Duration(seconds: 60), (_) async {
      if (!mounted) return;
      final secsSinceActivity =
          DateTime.now().difference(_lastActivityTime).inSeconds;
      if (secsSinceActivity < 180) {
        // User was active in the last 3 minutes — keep them online.
        final ok = await ApiService().setOnlineStatus(true);
        ConnectionStatus.instance.set(ok);
      }
    });
  }

  void _markActivity() {
    _lastActivityTime = DateTime.now();
    if (_isUserOffline && mounted) {
      // Quietly try to go back online when user resumes activity
      ApiService().setOnlineStatus(true).then((ok) {
        if (ok) ConnectionStatus.instance.set(true);
      });
    }
  }
  Future<File?> _chatBgFileFuture(String url, Map<String, String> headers) {
    if (_chatBgUrl != url || _chatBgFuture == null) {
      _chatBgUrl = url;
      _chatBgFuture = MediaStore.instance.getFile(url, headers);
    }
    return _chatBgFuture!;
  }

  Widget _chatPhotoWallpaper(ChatBg bg, bool isDark) {
    final veil = isDark ? Colors.black : Colors.white;
    return LayoutBuilder(
      builder: (ctx, c) {
        // Wide screens (tablet/desktop): prefer a landscape variant when the
        // wallpaper has one; otherwise tile the portrait by height so it fills
        // the width without an empty band (same as Our Space).
        final wide = c.maxWidth >= 600;
        final useWide = wide && (bg.wideUrl ?? '').isNotEmpty;
        final url = useWide ? bg.wideUrl! : (bg.url ?? '');
        final headers = mediaAuthHeaders(url);
        return FutureBuilder<File?>(
          future: _chatBgFileFuture(url, headers),
          builder: (ctx, snap) {
            final ImageProvider full = snap.data != null
                ? FileImage(snap.data!)
                : authNetworkImageProvider(url, headers, sizedByCaller: true);
            // Decode no bigger than the screen: a full-size photo (often
            // 3000-4000 px) costs memory and is slow to draw every frame.
            final dpr = MediaQuery.devicePixelRatioOf(ctx);
            final side = ((c.maxWidth > c.maxHeight ? c.maxWidth : c.maxHeight)
                        .clamp(1.0, 4000.0) *
                    dpr)
                .round();
            final ImageProvider prov = ResizeImage(full,
                width: side, height: side, policy: ResizeImagePolicy.fit);
            final tile = wide && !useWide;
            return Stack(
              fit: StackFit.expand,
              children: [
                // An Image (not a DecorationImage) so a GIF wallpaper can
                // rest after a moment (CalmGif) instead of animating behind
                // the chat forever; a still photo is unaffected.
                CalmGif(
                  child: Image(
                    image: prov,
                    fit: tile ? BoxFit.fitHeight : BoxFit.cover,
                    repeat: tile ? ImageRepeat.repeatX : ImageRepeat.noRepeat,
                    gaplessPlayback: true,
                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                  ),
                ),
                ValueListenableBuilder<double>(
                  valueListenable: wallpaperClarity,
                  builder: (_, _, _) => DecoratedBox(
                    decoration: BoxDecoration(
                      color: veil.withValues(
                          alpha: wallpaperVeilAlpha(isDark ? 0.55 : 0.62)),
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _chatMotifWallpaper(ColorScheme scheme, bool isDark) {
    // The theme colour in both modes (lifted on dark, as the watermark does),
    // so Motif follows the Appearance colour like the other patterns.
    final motifColor = isDark
        ? Color.lerp(scheme.primary, Colors.white, 0.35)!
        : scheme.primary;
    // Concentration follows the user's motif-strength setting, live.
    return ValueListenableBuilder<double>(
      valueListenable: motifStrength,
      builder: (_, _, _) => DecoratedBox(
        decoration: BoxDecoration(color: scheme.surface),
        child: CustomPaint(
          painter: RomanticPatternPainter(
            color: motifColor
                .withValues(alpha: motifAccentAlpha(isDark ? 0.06 : 0.055)),
          ),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }

  // ── Chat wallpaper chooser ───────────────────────────────────────────────
  Future<void> _openChatWallpaperSheet() => showChatWallpaperSheet(
        context,
        convKey: _convKey,
        title: _isGroup ? widget.groupTitle : widget.friendName,
        apiBase: _apiBase,
        bonded: _bondedHere,
      );

  /// Keep the chat on the phone. Changes come in bursts (a message, its
  /// delivery tick, its read tick, a reaction) and each save merges the whole
  /// kept history — up to 3000 messages — on the drawing thread; so saves
  /// wait a moment and a burst saves ONCE. [now]: save straight away (the
  /// app going to the background). A pending save still runs if the chat is
  /// closed meanwhile.
  Future<void> _saveMessagesCache({bool now = false}) {
    _saveTimer?.cancel();
    if (now) return _saveMessagesCacheNow();
    _saveTimer = Timer(const Duration(milliseconds: 600), () {
      _saveTimer = null;
      _saveMessagesCacheNow();
    });
    return Future<void>.value();
  }

  Future<void> _saveMessagesCacheNow() async {
    try {
      // Keep the FULL conversation on-device (append-only): merge the current
      // window into whatever is already cached so the local copy never shrinks
      // to a small window. With server-side purge of delivered messages, THIS
      // is the durable copy — it must hold the history, not just the latest
      // few. Bounded to the most recent 3000 per chat to cap storage.
      // The kept copy comes from memory once read (no unpacking per save),
      // and the write waits a moment so a burst of changes writes once,
      // packed off the drawing thread (ChatCacheStore).
      final stored =
          await ChatCacheStore.read(_cacheKey) ?? const <Map<String, dynamic>>[];
      // Pending (optimistic) messages are transient and carry non-JSON local
      // bytes — never persist them.
      final live = _messages.where((m) => m['__pending'] != true).toList();
      final full = _merge(stored, live);
      final toCache = full.length > 3000 ? full.take(3000).toList() : full;
      // Only once it's safely on disk do we hold this history → then let
      // the server purge its copy of what BOTH devices have cached
      // (store-and-forward). Throttled. Not written → no ack.
      ChatCacheStore.write(_cacheKey, toCache).then(
          (_) => _ackCachedToServer(toCache),
          onError: (_) {});
    } catch (_) {}
  }

  int _msgId(Map<String, dynamic> m) {
    final v = m['id'];
    return v is int ? v : int.tryParse('$v') ?? 0;
  }

  /// Tell the server how far we've DURABLY cached — which lets it purge those
  /// messages' media. Crucially, we do NOT ack past a photo whose bytes we
  /// don't yet hold on this device: we first try to persist each image locally
  /// (while the server still has it), and STOP the pointer at any recent image
  /// we couldn't save, so the server keeps holding it until we actually have
  /// it. A single old/unavailable item can't freeze the pointer (7-day grace).
  Future<void> _ackCachedToServer(List<Map<String, dynamic>> cached) async {
    final now = DateTime.now();
    // Only what's past the last acknowledged point: everything before it
    // was already checked (each save used to look at every photo in the
    // chat again — hundreds of file checks for one new message).
    final from = _lastCachedAck;
    final sorted = [
      for (final m in cached)
        if (_msgId(m) > from) m
    ]..sort((a, b) => _msgId(a).compareTo(_msgId(b)));
    int safe = from;
    for (final m in sorted) {
      final id = _msgId(m);
      if (id <= 0) continue;
      if (!kIsWeb && (m['message_type'] as String?) == 'image') {
        final rel = (m['media_url'] as String?) ?? '';
        if (rel.isNotEmpty) {
          final url = fullMediaUrl(rel);
          File? f;
          try {
            f = await MediaStore.instance.cached(url);
            f ??= await MediaStore.instance.getFile(url, mediaAuthHeaders(url));
          } catch (_) {}
          if (f == null) {
            // No local copy yet. If the photo is recent the server still holds
            // it → stop here so it isn't purged before we've saved it. If it's
            // old it's likely already handled/purged → let the pointer move on.
            final ts = DateTime.tryParse((m['timestamp'] as String?) ?? '');
            final recent = ts != null && now.difference(ts).inDays < 7;
            if (recent) break;
          }
        }
      }
      safe = id;
    }
    if (safe <= _lastCachedAck) return;
    _lastCachedAck = safe;
    if (_isGroup) {
      ApiService().ackChatCached(conversationId: _cid, upTo: safe);
    } else {
      ApiService().ackChatCached(friendId: widget.friendId, upTo: safe);
    }
  }

  // ── Connectivity watcher (WhatsApp-style auto-reconnect) ──────────────────

  void _startConnectivityWatch() {
    _connectivitySub?.cancel();
    _connectivitySub = Connectivity().onConnectivityChanged.listen((results) {
      final hasNet = results.any((r) => r != ConnectivityResult.none);
      if (hasNet && _isUserOffline) {
        _autoReconnect();
      } else if (!hasNet) {
        ConnectionStatus.instance.set(false);
      }
    });
  }

  List<Map<String, dynamic>> _merge(
    List<Map<String, dynamic>> existing,
    List<Map<String, dynamic>> fetched, {
    bool markRead = false,
    // When the fetch was asked for / it came over the socket: decides
    // whether it may change my own just-settled reaction (_reactionsIn).
    DateTime? fetchedAt,
    bool live = false,
  }) {
    final map = <String, Map<String, dynamic>>{};
    // Clone existing entries so merged items have fresh identities — that lets
    // _listEq detect in-place field changes (edits, reactions, tombstones,
    // read/delivered) every poll and trigger a rebuild.
    for (final m in existing) {
      map[m['id'].toString()] = Map<String, dynamic>.from(m);
    }
    for (final m in fetched) {
      final id = m['id'].toString();
      if (map.containsKey(id)) {
        final ex = map[id]!;
        // Status always follows the server.
        ex['delivered'] = m['delivered'];
        ex['is_read'] = m['is_read'];
        ex['edited'] = m['edited'];
        // (my own reaction stays as shown while it's still on its way)
        ex['reactions'] = _reactionsIn(id, m['reactions'], ex['reactions'],
            fetchedAt: fetchedAt, live: live);
        ex['pinned_until'] = m['pinned_until'];
        // 🔒 Sealed text: `content` below is already unlocked (SealIngress).
        ex['e2ee'] = m['e2ee'];
        ex['e2ee_rev'] = m['e2ee_rev'];
        // Secret hearts: receipt + timed-unseal state follow the server.
        ex['opened_at'] = m['opened_at'] ?? ex['opened_at'];
        // Merge (server on top of local) so an open I kept private (receipts
        // off → never sent) isn't wiped by the next poll.
        ex['heart_opens'] = _mergeOpens(ex['heart_opens'], m['heart_opens']);
        ex['unlock_at'] = m['unlock_at'];
        ex['heart_mood'] = m['heart_mood'] ?? ex['heart_mood'];
        ex['poll'] = m['poll'] ?? ex['poll'];
        // Deletion is a ONE-WAY latch: once tombstoned locally (optimistic
        // delete) or on the server, it STAYS deleted. Otherwise a poll that
        // races the server's delete would briefly un-delete the bubble (snap
        // back to the original), then re-tombstone on the next poll.
        final deleted = (m['is_deleted'] == true) || (ex['is_deleted'] == true);
        ex['is_deleted'] = deleted;
        if (deleted) {
          // Deleted for everyone while this chat was closed: the photo /
          // voice note kept on this phone (and its backup copy) goes too.
          if (ex['media_url'] != null) {
            SealIngress.dropOpenedMedia(ex['media_url']);
          }
          // Keep it a tombstone — never restore the original content/media.
          ex['content'] = '';
          ex['message_type'] = 'text';
          ex['media_url'] = null;
        } else if (m['purged'] == true) {
          // Store-and-forward: once the server PURGED its copy after delivery
          // it sends an emptied tombstone (purged:true) — keep OUR local
          // content/media, which are now the durable copy.
          ex['purged'] = true;
        } else if (m['seal_state'] != null &&
            ex['seal_state'] == null &&
            (ex['content'] ?? '').toString().isNotEmpty) {
          // 🔒 This phone couldn't open the server's copy (keys reset,
          // another device's message…) but already holds the text in its
          // chat cache — keep it rather than show a lock over it.
        } else {
          // Otherwise take the server's content/media (real edits + media).
          ex['seal_state'] = m['seal_state'];
          ex['content'] = m['content'];
          ex['message_type'] = m['message_type'];
          ex['media_url'] = m['media_url'];
          ex['media_name'] = m['media_name'];
          ex['media_mime'] = m['media_mime'];
          ex['media_size'] = m['media_size'];
          ex['media_duration'] = m['media_duration'];
        }
      } else {
        map[id] = m;
      }
    }
    // Each time read ONCE, then sorted (newest first). Reading the times
    // inside the comparison parsed two dates per comparison — some 70,000
    // for a 3000-message chat, on the drawing thread, on every merge.
    final keyed = [
      for (final m in map.values)
        (
          DateTime.tryParse('${m['timestamp'] ?? ''}')
                  ?.millisecondsSinceEpoch ??
              0,
          m
        )
    ]..sort((a, b) => b.$1.compareTo(a.$1));
    return [for (final k in keyed) k.$2];
  }

  /// Union of two heart_opens JSON maps ({uid: iso}); [server] wins per key.
  String? _mergeOpens(Object? local, Object? server) {
    Map<String, dynamic> dec(Object? v) {
      if (v is! String || v.isEmpty) return {};
      try {
        final m = jsonDecode(v);
        return m is Map ? Map<String, dynamic>.from(m) : {};
      } catch (_) {
        return {};
      }
    }

    final merged = {...dec(local), ...dec(server)};
    return merged.isEmpty ? null : jsonEncode(merged);
  }

  bool _listEq(List<Map<String, dynamic>> a, List<Map<String, dynamic>> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i]['id'] != b[i]['id'] ||
          a[i]['is_read'] != b[i]['is_read'] ||
          a[i]['delivered'] != b[i]['delivered'] ||
          a[i]['content'] != b[i]['content'] ||
          a[i]['edited'] != b[i]['edited'] ||
          a[i]['is_deleted'] != b[i]['is_deleted'] ||
          a[i]['pinned_until'] != b[i]['pinned_until'] ||
          a[i]['opened_at'] != b[i]['opened_at'] ||
          a[i]['heart_opens'] != b[i]['heart_opens'] ||
          a[i]['unlock_at'] != b[i]['unlock_at'] ||
          a[i]['poll'] != b[i]['poll'] ||
          a[i]['reactions'] != b[i]['reactions']) { return false; }
    }
    return true;
  }

  /// Bottom-sheet picker over the player's loaded songs. Returns the chosen
  /// file path, or null if dismissed.
  Future<String?> _pickFromLoadedPlaylist(List<String> paths) {
    final scheme = Theme.of(context).colorScheme;
    // Surface the currently-playing track first, flagged, so the DJ can share
    // what they're already listening to in one tap.
    final nowPath = playbackBus.currentPath?.call();
    final ordered = <String>[
      if (nowPath != null && paths.contains(nowPath)) nowPath,
      ...paths.where((p) => p != nowPath),
    ];
    return showAdaptiveSheet<String>(
      context: context,
      showDragHandle: true,
      backgroundColor: scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(Radii.xl)),
        side: BorderSide(color: scheme.primary.withAlpha(130)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Header — headphones badge + title + subtitle.
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 2, 18, 10),
                    child: Row(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: scheme.primary.withAlpha(28),
                          ),
                          child: Icon(Icons.headphones_rounded,
                              color: accentInk(scheme), size: 22),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Text(
                                'Listen together',
                                style: TextStyle(
                                    fontWeight: FontWeight.w700, fontSize: 16),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                'Pick a song to stream to $_livePeerLabel',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  Divider(
                      height: 1,
                      color: scheme.outlineVariant.withAlpha(60)),
                  Flexible(
                    child: ScrollConfiguration(
                      // Drop the always-on desktop scrollbar and use one that
                      // fades out shortly after scrolling stops, so it never
                      // sits over the row's broadcast icons.
                      behavior: ScrollConfiguration.of(ctx)
                          .copyWith(scrollbars: false),
                      child: Scrollbar(
                        controller: _pickerScrollCtrl,
                        thumbVisibility: false,
                        child: ListView.builder(
                      controller: _pickerScrollCtrl,
                      shrinkWrap: true,
                      padding: const EdgeInsets.only(top: 6, bottom: 6, right: 8),
                      itemCount: ordered.length,
                      itemBuilder: (_, i) {
                        final p = ordered[i];
                        final isNow = p == nowPath;
                        final tile = ListTile(
                          contentPadding:
                              const EdgeInsets.symmetric(horizontal: 8),
                          leading: CircleAvatar(
                            radius: 18,
                            backgroundColor: isNow
                                ? scheme.primary
                                : scheme.primaryContainer,
                            child: isNow
                                ? const PlayingBars(
                                    color: Colors.white, scale: 0.7)
                                : SongArt(
                                    path: p,
                                    title: displayTitleForPath(p),
                                    artist: displayArtistForPath(p),
                                    size: 36,
                                    fallback: Icon(Icons.music_note_rounded,
                                        size: 17,
                                        color: scheme.onPrimaryContainer),
                                  ),
                          ),
                          title: MarqueeText(
                            text: _titleFromPath(p),
                            height: 18,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: isNow
                                  ? FontWeight.bold
                                  : FontWeight.w500,
                              color:
                                  isNow ? scheme.primary : scheme.onSurface,
                            ),
                          ),
                          subtitle: isNow
                              ? Text('Now playing — share from here',
                                  style: TextStyle(
                                      fontSize: 11, color: accentInk(scheme)))
                              : null,
                          trailing: Icon(Icons.sensors_rounded,
                              size: 18,
                              color: isNow
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant.withAlpha(120)),
                          onTap: () => Navigator.pop(ctx, p),
                        );
                        if (!isNow) return tile;
                        // Highlight the now-playing row as a rounded chip.
                        return Container(
                          margin: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: scheme.primary.withAlpha(22),
                            borderRadius: BorderRadius.circular(Radii.lg),
                            border: Border.all(
                                color: scheme.primary.withAlpha(90)),
                          ),
                          child: tile,
                        );
                      },
                    ),
                      ),
                    ),
                  ),
                  Divider(
                      height: 1,
                      color: scheme.outlineVariant.withAlpha(60)),
                  // Let the user still browse files if the song isn't loaded.
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton.tonalIcon(
                        onPressed: () => Navigator.pop(ctx, '__browse__'),
                        icon: const Icon(Icons.folder_open_rounded, size: 18),
                        label: const Text('Choose a file instead'),
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                ],
              ),
            ),
          ),
        );
      },
    ).then((choice) async {
      if (choice == '__browse__') {
        // Deferred: reopen via the file browser path.
        final token = await getToken();
        final myUserId = int.tryParse(_myId ?? '');
        if (token != null && myUserId != null && mounted) {
          await _startListenTogetherFromFile(token, myUserId);
        }
        return null;
      }
      return choice;
    });
  }

  /// Fallback: pick a song from the device's file browser and start the
  /// session (used when the player has no loaded songs, or on the user's
  /// explicit request).
  Future<void> _startListenTogetherFromFile(String token, int myUserId) async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['mp3', 'wav', 'm4a', 'aac', 'ogg', 'flac'],
    );
    if (result == null || result.files.isEmpty) return;

    final picked = result.files.single;
    final Uint8List bytes = await picked.readAsBytes();
    if (bytes.isEmpty) {
      if (mounted) {
        showToast(context, 'Could not read that audio file.',
            type: ToastType.error);
      }
      return;
    }
    if (!mounted) return;
    Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => _isGroup
          ? LiveSessionScreen.roomHost(
              token: token,
              myUserId: myUserId,
              audioBytes: bytes,
              title: cleanDisplayName(picked.name),
              conversationId: widget.conversationId,
              groupName:
                  widget.groupTitle.isEmpty ? 'the group' : widget.groupTitle,
            )
          : LiveSessionScreen.host(
              token: token,
              myUserId: myUserId,
              receiverId: widget.friendId,
              audioBytes: bytes,
              title: cleanDisplayName(picked.name),
              peerName: _livePeerLabel,
            ),
    ));
  }
}
