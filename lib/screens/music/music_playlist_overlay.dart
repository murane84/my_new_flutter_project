part of '../music_controls.dart';

// The playlist overlay: search, groups (user-named collections), sorting,
// multi-select bulk actions, favourites filter, and an inline play/seek strip —
// all driven through constructor callbacks (no MusicControls state access).

// ─── Playlist overlay ─────────────────────────────────────────────────────────

// Sort modes for the track list.
enum _PlSort { manual, az, za, artist, recent, fileName, duration, size }

// Smart auto-lists driven by listening stats.
enum _Smart { none, recent, most, ours, rediscover }

class _PlaylistOverlay extends StatefulWidget {
  final List<String> playlist;
  final int currentIndex;
  final Set<String> favorites;
  final Map<String, List<String>> groups;
  final Map<String, int> playCounts;
  final Map<String, int> lastPlayed;
  final bool loading;

  // Inline transport strip.
  final AudioPlayer player; // observed for live play-state
  final String currentTitle;
  // Mini player extras: the artist, the song that plays next, and opening
  // Now Playing from a tap on the cover / title.
  final String? currentArtist;
  final String? nextTitle;
  final VoidCallback? onOpenNowPlaying;
  final bool hasTrack;
  final void Function(List<String> paths, int startIndex, bool shuffle)
      onPlayScope;
  final VoidCallback onTogglePlay;
  final VoidCallback onNext;
  final VoidCallback onPrev;
  final void Function(double fraction) onSeekFraction;

  // Play modes for the mini player's ⋮ (read live each time it opens):
  // shuffle on/off, repeat 'off' | 'all' | 'one', A-B step 0 off · 1 A set ·
  // 2 looping. In a live session these are the room's shared modes.
  final ({
    bool shuffle,
    bool shuffleResting,
    String repeat,
    int ab,
    String abText,
    bool live
  })
          Function()?
      playModes;
  final VoidCallback? onShuffle;
  final VoidCallback? onRepeat;
  final VoidCallback? onAB;

  // List ops.
  final void Function(int) onRemove;
  final void Function(String) onFavorite;
  final void Function(String) onShare;

  /// Share the selected songs (several at once) to one or more chats.
  final void Function(List<String> paths)? onShareMany;

  /// Dedicate a song to a friend (a heart with the song sealed inside).
  final void Function(String path)? onDedicate;

  /// Send straight to the Glow partner (shown only when bonded).
  final void Function(String path)? onSendToPartner;
  final VoidCallback onClose;
  final VoidCallback onAdd;

  // Groups.
  final void Function(String name) onCreateGroup;
  final void Function(String name) onDeleteGroup;
  final void Function(String oldName, String newName) onRenameGroup;
  final void Function(String path, Set<String> groups) onSetSongGroups;
  final void Function(List<String> paths, String group) onAddManyToGroup;

  // Bulk selection.
  final void Function(List<String> paths) onRemoveMany;
  final void Function(List<String> paths, bool fav) onFavoriteMany;

  // Presentation: when true this is shown as a right-side full-height DRAWER
  // (no bottom-sheet grab handle/margin/border of its own; a right-pointing
  // back button collapses it) rather than the old bottom sheet.
  final bool drawer;

  // True when hosted on the CHAT surface (phone), where the app's now-playing
  // bar already provides transport — so this body drops its inline strip to
  // avoid two players for one song. False on the music surface (keeps the strip).
  final bool hostIsChat;

  // True on the music surface, where the playlist takes over the whole panel as
  // a page (its own header replaces "Now Playing"; a back arrow returns). In a
  // chat it stays false and the panel remains a right-side card drawer.
  final bool fullPage;

  /// Songs the last scan just found: tinted with a NEW chip while this list
  /// is open. When [revealFresh] turns true (the "Added N new songs" toast was
  /// tapped) the list clears its filters, scrolls to the first one and lets
  /// them all breathe once — then sets it back to false.
  final Set<String> fresh;
  final ValueNotifier<bool>? revealFresh;

  /// Called when this list closes, so NEW marks don't linger to the next open.
  final VoidCallback? onFreshSeen;

  const _PlaylistOverlay({
    this.fresh = const {},
    this.revealFresh,
    this.onFreshSeen,
    required this.playlist,
    required this.currentIndex,
    required this.favorites,
    required this.groups,
    required this.playCounts,
    required this.lastPlayed,
    required this.player,
    required this.currentTitle,
    this.currentArtist,
    this.nextTitle,
    this.onOpenNowPlaying,
    required this.hasTrack,
    required this.onPlayScope,
    required this.onTogglePlay,
    required this.onNext,
    required this.onPrev,
    required this.onSeekFraction,
    this.playModes,
    this.onShuffle,
    this.onRepeat,
    this.onAB,
    required this.onRemove,
    required this.onFavorite,
    required this.onShare,
    this.onShareMany,
    this.onDedicate,
    this.onSendToPartner,
    required this.onClose,
    required this.onAdd,
    required this.onCreateGroup,
    required this.onDeleteGroup,
    required this.onRenameGroup,
    required this.onSetSongGroups,
    required this.onAddManyToGroup,
    required this.onRemoveMany,
    required this.onFavoriteMany,
    this.loading = false,
    this.drawer = false,
    this.hostIsChat = false,
    this.fullPage = false,
  });

  @override
  State<_PlaylistOverlay> createState() => _PlaylistOverlayState();
}

class _PlaylistOverlayState extends State<_PlaylistOverlay>
    with TickerProviderStateMixin {
  String _search = '';
  // Free music opens INSIDE this page (same card, header, transport), like
  // the other music-player pages; its back chip returns to the list.
  bool _freeMode = false;
  final TextEditingController _searchCtrl = TextEditingController();
  late final AnimationController _freshCtrl;
  Future<void>? _filtersRestored;
  bool _favOnly = false;
  String? _activeGroup; // null = no group filter
  _Smart _smart = _Smart.none; // Recent / Most-played auto-list
  _PlSort _sort = _PlSort.manual;

  // Per-track duration (ms) + file size (bytes), used by the Duration / File
  // size sorts. Filled lazily from the device MediaStore (+ filesystem fallback
  // for app-cached files); missing entries sort as 0.
  Map<String, int> _durMs = {};
  Map<String, int> _sizeB = {};
  // Per-track MediaStore id, used to pull embedded album art for the row leading.
  Map<String, int> _songId = {};

  // Multi-select mode.
  bool _selecting = false;
  final Set<String> _selected = {};

  late final ScrollController _listCtrl;
  late final AnimationController _pulseCtrl;
  final GlobalKey _nowKey = GlobalKey();
  final NowGlowController _nowGlow = NowGlowController();

  // Where the list was when it last closed — ONE position for every place
  // the playlist opens (music player, DM drawer, full page), kept for the
  // session and across restarts. Opening lands exactly there; it no longer
  // jumps to the playing song (that's the ⌖ "Find the playing song" chip).
  static double? _lastOffset;
  static const _kPlOffsetKey = 'pl_offset_v1';

  @override
  void initState() {
    super.initState();
    final offset = _lastOffset ?? prefsNow?.getDouble(_kPlOffsetKey) ?? 0.0;
    _listCtrl = SmoothWheelController(initialScrollOffset: offset);
    _listCtrl.addListener(() {
      // A search is never restored on reopen, so a position inside search
      // results isn't one to come back to — keep the list's own.
      if (_listCtrl.hasClients && _search.isEmpty) {
        _lastOffset = _listCtrl.offset;
      }
    });
    _pulseCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 500));
    _loadTrackMeta();
    _filtersRestored = _restoreFilters();
    _freshCtrl = AnimationController(
        vsync: this, duration: Motion.slow);
    widget.revealFresh?.addListener(_onRevealFresh);
    if (widget.revealFresh?.value == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _onRevealFresh());
    }
  }

  void _onRevealFresh() {
    final n = widget.revealFresh;
    if (n == null || !n.value || !mounted) return;
    n.value = false;
    _revealFreshSongs();
  }

  /// Bring the newly found songs into view: drop any filter that hides them,
  /// scroll to the first, and let them all breathe once (the ⌖ breath).
  Future<void> _revealFreshSongs() async {
    await _filtersRestored;
    if (!mounted || widget.fresh.isEmpty) return;
    setState(() {
      _search = '';
      _searchCtrl.clear();
      _favOnly = false;
      _activeGroup = null;
      _smart = _Smart.none;
      if (_selecting) {
        _selecting = false;
        _selected.clear();
      }
    });
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    final d = _displayed();
    final i = d.indexWhere((e) => widget.fresh.contains(e.value));
    if (i >= 0 && _listCtrl.hasClients) {
      final pos = _listCtrl.position;
      final total = pos.maxScrollExtent + pos.viewportDimension;
      final per = d.isEmpty ? 0.0 : total / d.length;
      final target = (per * i - pos.viewportDimension * 0.3)
          .clamp(0.0, pos.maxScrollExtent);
      await _listCtrl.animateTo(target,
          duration: Motion.slow,
          curve: Curves.easeOutCubic);
    }
    // One breath: rises over ~35 % of it, settles slower (as calmBreath).
    final ms = kCalmBreath.inMilliseconds;
    await _freshCtrl.animateTo(1,
        duration: Duration(milliseconds: (ms * 0.35).round()),
        curve: Curves.easeOut);
    if (!mounted) return;
    await _freshCtrl.animateBack(0,
        duration: Duration(milliseconds: (ms * 0.65).round()),
        curve: Curves.easeInOut);
  }

  // ── Filter / sort persistence ───────────────────────────────────────────────
  // The overlay is rebuilt every time the drawer opens, so the chosen filter and
  // sort used to reset on collapse (and on app restart). We now persist them to
  // SharedPreferences so the user's view sticks until they change it.
  static const _kPlSortKey = 'pl_sort_v1';
  static const _kPlSmartKey = 'pl_smart_v1';
  static const _kPlFavKey = 'pl_fav_v1';
  static const _kPlGroupKey = 'pl_group_v1';

  Future<void> _restoreFilters() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (!mounted) return;
      final sortIdx = p.getInt(_kPlSortKey);
      final smartIdx = p.getInt(_kPlSmartKey);
      final fav = p.getBool(_kPlFavKey) ?? false;
      final group = p.getString(_kPlGroupKey);
      setState(() {
        if (sortIdx != null && sortIdx >= 0 && sortIdx < _PlSort.values.length) {
          _sort = _PlSort.values[sortIdx];
        }
        if (smartIdx != null &&
            smartIdx >= 0 &&
            smartIdx < _Smart.values.length) {
          _smart = _Smart.values[smartIdx];
        }
        _favOnly = fav;
        _activeGroup = (group != null && group.isNotEmpty) ? group : null;
        // The three filter kinds are mutually exclusive in the UI — keep only the
        // most specific if an older/corrupt state stored more than one.
        if (_favOnly) {
          _smart = _Smart.none;
          _activeGroup = null;
        } else if (_activeGroup != null) {
          _smart = _Smart.none;
        }
      });
    } catch (_) {
      // Prefs unavailable (private mode, first run) — just use defaults.
    }
  }

  Future<void> _persistFilters() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setInt(_kPlSortKey, _sort.index);
      await p.setInt(_kPlSmartKey, _smart.index);
      await p.setBool(_kPlFavKey, _favOnly);
      await p.setString(_kPlGroupKey, _activeGroup ?? '');
    } catch (_) {}
    AccountPrefs.touch();
  }

  /// A short label for the active sort mode (parallel to [_activeFilterLabel]).
  String _activeSortLabel() {
    switch (_sort) {
      case _PlSort.az:
        return 'A → Z';
      case _PlSort.za:
        return 'Z → A';
      case _PlSort.artist:
        return 'Artist';
      case _PlSort.recent:
        return 'Recent';
      case _PlSort.fileName:
        return 'File name';
      case _PlSort.duration:
        return 'Duration';
      case _PlSort.size:
        return 'Size';
      case _PlSort.manual:
        return 'Custom';
    }
  }

  /// Populate the duration/size maps used by the Duration & File-size sorts.
  /// MediaStore (on_audio_query) gives both for device songs; for any path it
  /// doesn't know (app-cached / shared files) we read the size off disk.
  Future<void> _loadTrackMeta() async {
    final dur = <String, int>{};
    final size = <String, int>{};
    final ids = <String, int>{};
    try {
      if (Platform.isAndroid || Platform.isIOS) {
        final songs = await SongLibrary.songs();
        for (final s in songs) {
          final p = s.data;
          if (p.isEmpty) continue;
          // Read via dynamic so this compiles whether the plugin types these as
          // int or int? — and to sidestep the matching analyzer warnings.
          final dynamic dRaw = s.duration;
          final dynamic szRaw = s.size;
          final dynamic idRaw = s.id;
          final int d = dRaw is int ? dRaw : 0;
          final int sz = szRaw is int ? szRaw : 0;
          final int id = idRaw is int ? idRaw : 0;
          if (d > 0) dur[p] = d;
          if (sz > 0) size[p] = sz;
          if (id > 0) ids[p] = id;
        }
      }
    } catch (_) {/* desktop / no permission — fall back to file stats */}
    // Read sizes off disk ASYNCHRONOUSLY (await exists/length) so this never
    // blocks the UI thread — a synchronous existsSync/lengthSync loop over a big
    // library (WhatsApp audio & other non-MediaStore files) was long enough to
    // trip Android's "isn't responding" (ANR).
    for (final p in widget.playlist) {
      if (!size.containsKey(p)) {
        try {
          final f = File(p);
          if (await f.exists()) size[p] = await f.length();
        } catch (_) {/* unreadable path */}
      }
    }
    if (!mounted) return;
    setState(() {
      _durMs = dur;
      _sizeB = size;
      _songId = ids;
    });
    SongArt.ids.addAll(ids); // Up next / the disc find the same covers
  }

  /// Row leading: the now-playing indicator, else the song's art (the cover
  /// in the file, else the real cover found online — see SongArt), else a
  /// music-note badge — never the raw track number.
  Widget _leadingArt(String path, bool isNow, ColorScheme scheme) {
    final isDark = scheme.brightness == Brightness.dark;
    if (isNow) {
      // Glowing accent disc for the playing track.
      return Container(
        width: 30,
        height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color.lerp(scheme.primary, Colors.white, 0.24)!,
              scheme.primary,
            ],
          ),
          boxShadow: [
            BoxShadow(
              color: scheme.primary.withValues(alpha: 0.45),
              blurRadius: Depth.sm,
              spreadRadius: 1,
            ),
          ],
        ),
        child: PlayingBars(color: scheme.onPrimary, scale: 0.62),
      );
    }
    // Inactive tracks get a faint accent-tinted disc (not flat grey) so the
    // list reads as one themed surface.
    final fallback = Container(
      width: 30,
      height: 30,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(
                scheme.primary.withValues(alpha: isDark ? 0.16 : 0.10),
                scheme.surface),
            Color.alphaBlend(
                scheme.primary.withValues(alpha: isDark ? 0.26 : 0.18),
                scheme.surfaceContainerHighest),
          ],
        ),
        border: Border.all(
          color: scheme.primary.withValues(alpha: isDark ? 0.28 : 0.18),
          width: 1,
        ),
      ),
      child: Icon(Icons.music_note_rounded,
          size: 16,
          color: Color.alphaBlend(
              scheme.primary.withValues(alpha: 0.5),
              scheme.onSurfaceVariant)),
    );
    // Decode only what a 30 px circle needs — lighter rows, smoother flings.
    return SongArt(
        path: path,
        title: _effTitle(path),
        artist: _effArtist(path),
        size: 30,
        fallback: fallback,
        mediaId: _songId[path],
        decode: 96);
  }

  /// A larger rounded-square cover for the mini-player: embedded art on mobile,
  /// a themed tinted placeholder elsewhere (e.g. desktop).
  Widget _miniArt(String path, ColorScheme scheme) {
    final isDark = scheme.brightness == Brightness.dark;
    final fallback = Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.md),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(
                scheme.primary.withValues(alpha: isDark ? 0.22 : 0.14),
                scheme.surface),
            Color.alphaBlend(
                scheme.primary.withValues(alpha: isDark ? 0.34 : 0.22),
                scheme.surfaceContainerHighest),
          ],
        ),
        border: Border.all(
            color: scheme.primary.withValues(alpha: isDark ? 0.30 : 0.20)),
      ),
      child: Icon(Icons.music_note_rounded,
          size: 20,
          color: Color.alphaBlend(
              scheme.primary.withValues(alpha: 0.55),
              scheme.onSurfaceVariant)),
    );
    // Same art as the row (file cover, else the online one) — it spins
    // while the song plays.
    return SongArt(
        path: path,
        title: _effTitle(path),
        artist: _effArtist(path),
        size: 40,
        radius: Radii.md,
        fallback: fallback,
        mediaId: _songId[path],
        decode: 128);
  }

  // Raw file name (with extension) for the "File name" sort — distinct from the
  // cleaned display title used by the A→Z sorts.
  String _rawFileName(String path) {
    final sep = Platform.pathSeparator;
    if (path.contains(sep)) return path.substring(path.lastIndexOf(sep) + 1);
    if (path.contains('/')) return path.substring(path.lastIndexOf('/') + 1);
    return path;
  }

  @override
  void dispose() {
    widget.revealFresh?.removeListener(_onRevealFresh);
    widget.onFreshSeen?.call();
    final last = _lastOffset;
    if (last != null) prefsNow?.setDouble(_kPlOffsetKey, last);
    _listCtrl.dispose();
    _pulseCtrl.dispose();
    _nowGlow.dispose();
    _freshCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  String _effTitle(String path) {
    final ta = _titleArtistOf(path);
    return metadataStore.title(path, ta.$1);
  }

  String _effArtist(String path) {
    final ta = _titleArtistOf(path);
    return metadataStore.artist(path, ta.$2 ?? '');
  }

  String _fmtTime(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  // The filtered + sorted view. entry.key = real library index, entry.value = path.
  List<MapEntry<int, String>> _displayed() {
    final q = _search.toLowerCase();
    final groupMembers =
        _activeGroup == null ? null : (widget.groups[_activeGroup] ?? const []);

    var entries = widget.playlist.asMap().entries.where((e) {
      // Forgiving: "ali kiba" finds "AliKiba", a slip of a key is fine.
      if (q.isNotEmpty &&
          !looseMatch(_effTitle(e.value), q) &&
          !looseMatch(_effArtist(e.value), q)) {
        return false;
      }
      // Smart lists override the favourite/group filter with a stats filter.
      if (_smart == _Smart.recent) {
        return (widget.lastPlayed[e.value] ?? 0) > 0;
      }
      if (_smart == _Smart.most) {
        return (widget.playCounts[e.value] ?? 0) > 0;
      }
      if (_smart == _Smart.ours) {
        return SongInsights.instance.sharedSong(_effTitle(e.value)) ||
            SongInsights.instance.sharedSong(cleanedNameFromPath(e.value));
      }
      if (_smart == _Smart.rediscover) return _forgotten(e.value);
      if (_favOnly && !widget.favorites.contains(e.value)) return false;
      if (groupMembers != null && !groupMembers.contains(e.value)) return false;
      return true;
    }).toList();
    // The same song saved twice shows once (the best copy plays).
    entries = _collapseDuplicates(entries);

    // Smart lists carry their own ordering (most-recent / most-played first).
    if (_smart == _Smart.recent) {
      entries.sort((a, b) => (widget.lastPlayed[b.value] ?? 0)
          .compareTo(widget.lastPlayed[a.value] ?? 0));
      return entries;
    }
    if (_smart == _Smart.most || _smart == _Smart.rediscover) {
      entries.sort((a, b) => (widget.playCounts[b.value] ?? 0)
          .compareTo(widget.playCounts[a.value] ?? 0));
      return entries;
    }

    switch (_sort) {
      case _PlSort.az:
        entries.sort((a, b) =>
            _effTitle(a.value).toLowerCase().compareTo(_effTitle(b.value).toLowerCase()));
        break;
      case _PlSort.za:
        entries.sort((a, b) =>
            _effTitle(b.value).toLowerCase().compareTo(_effTitle(a.value).toLowerCase()));
        break;
      case _PlSort.artist:
        entries.sort((a, b) {
          final c = _effArtist(a.value)
              .toLowerCase()
              .compareTo(_effArtist(b.value).toLowerCase());
          return c != 0
              ? c
              : _effTitle(a.value)
                  .toLowerCase()
                  .compareTo(_effTitle(b.value).toLowerCase());
        });
        break;
      case _PlSort.recent:
        // Newly-added songs are appended to the library, so newest = highest index.
        entries = entries.reversed.toList();
        break;
      case _PlSort.fileName:
        entries.sort((a, b) => _rawFileName(a.value)
            .toLowerCase()
            .compareTo(_rawFileName(b.value).toLowerCase()));
        break;
      case _PlSort.duration:
        // Shortest first; unknown durations (0) sink to the top harmlessly.
        entries.sort(
            (a, b) => (_durMs[a.value] ?? 0).compareTo(_durMs[b.value] ?? 0));
        break;
      case _PlSort.size:
        // Largest first — the more useful default when hunting big files.
        entries.sort(
            (a, b) => (_sizeB[b.value] ?? 0).compareTo(_sizeB[a.value] ?? 0));
        break;
      case _PlSort.manual:
        break;
    }
    return entries;
  }

  void _toggleSelect(String path) {
    setState(() {
      if (_selected.contains(path)) {
        _selected.remove(path);
        if (_selected.isEmpty) _selecting = false;
      } else {
        _selected.add(path);
      }
    });
  }

  void _enterSelect(String path) {
    setState(() {
      _selecting = true;
      _selected
        ..clear()
        ..add(path);
    });
  }

  void _exitSelect() {
    setState(() {
      _selecting = false;
      _selected.clear();
    });
  }

  // ── Groups: create / manage ─────────────────────────────────────────────────

  Future<void> _promptCreateGroup(BuildContext context,
      {List<String>? addPaths}) async {
    final scheme = Theme.of(context).colorScheme;
    final c = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: scheme.surface,
        title: const Text('New group'),
        content: TextField(
          controller: c,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(
            hintText: 'e.g. Gospels',
            prefixIcon: Icon(Icons.folder_rounded),
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, c.text.trim()),
              child: const Text('Create')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    widget.onCreateGroup(name);
    if (addPaths != null && addPaths.isNotEmpty) {
      widget.onAddManyToGroup(addPaths, name);
    }
    if (mounted) setState(() => _activeGroup = name);
  }

  void _manageGroup(BuildContext context, String name) {
    final scheme = Theme.of(context).colorScheme;
    showAdaptiveSheet(
      context: context,
      backgroundColor: Colors.transparent,
      // No theme outline — this sheet draws its own card.
      shape: const RoundedRectangleBorder(),
      builder: (ctx) => Container(
        margin: const EdgeInsets.all(10),
        decoration: BoxDecoration(
            color: scheme.surface, borderRadius: BorderRadius.circular(Radii.xl)),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 10),
              Text(name,
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 15)),
              Text('${widget.groups[name]?.length ?? 0} songs',
                  style: TextStyle(
                      fontSize: 12, color: scheme.onSurfaceVariant)),
              const SizedBox(height: 6),
              Divider(height: 1, color: scheme.outlineVariant.withAlpha(70)),
              _optionTile(scheme, Icons.play_arrow_rounded, 'Play group', () {
                Navigator.pop(ctx);
                final paths = List<String>.from(widget.groups[name] ?? const []);
                if (paths.isNotEmpty) widget.onPlayScope(paths, 0, false);
              }),
              _optionTile(scheme, Icons.shuffle_rounded, 'Shuffle group', () {
                Navigator.pop(ctx);
                final paths = List<String>.from(widget.groups[name] ?? const []);
                if (paths.isNotEmpty) widget.onPlayScope(paths, 0, true);
              }),
              _optionTile(scheme, Icons.drive_file_rename_outline_rounded,
                  'Rename group', () {
                Navigator.pop(ctx);
                _promptRenameGroup(context, name);
              }),
              _optionTile(scheme, Icons.delete_outline_rounded, 'Delete group',
                  () {
                Navigator.pop(ctx);
                widget.onDeleteGroup(name);
                if (mounted && _activeGroup == name) {
                  setState(() => _activeGroup = null);
                }
              }, danger: true),
              const SizedBox(height: 6),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _promptRenameGroup(BuildContext context, String oldName) async {
    final scheme = Theme.of(context).colorScheme;
    final c = TextEditingController(text: oldName);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: scheme.surface,
        title: const Text('Rename group'),
        content: TextField(
          controller: c,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, c.text.trim()),
              child: const Text('Save')),
        ],
      ),
    );
    if (name == null || name.isEmpty || name == oldName) return;
    widget.onRenameGroup(oldName, name);
    if (mounted && _activeGroup == oldName) {
      setState(() => _activeGroup = name);
    }
  }

  // Checkbox sheet: which groups a song belongs to.
  void _showAddToGroups(BuildContext context, String path) {
    final scheme = Theme.of(context).colorScheme;
    final selected = <String>{
      for (final e in widget.groups.entries)
        if (e.value.contains(path)) e.key
    };
    showAdaptiveSheet(
      context: context,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 10),
              const Text('Add to groups',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
              const SizedBox(height: 6),
              if (widget.groups.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text('No groups yet — create one below.',
                      style: TextStyle(color: scheme.onSurfaceVariant)),
                ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final g in widget.groups.keys)
                      CheckboxListTile(
                        dense: true,
                        value: selected.contains(g),
                        title: Text(g),
                        onChanged: (v) => setSheet(() {
                          v == true ? selected.add(g) : selected.remove(g);
                        }),
                      ),
                  ],
                ),
              ),
              Divider(height: 1, color: scheme.outlineVariant.withAlpha(70)),
              ListTile(
                leading: Icon(Icons.add_rounded, color: accentInk(scheme)),
                title: Text('New group…',
                    style: TextStyle(color: accentInk(scheme))),
                onTap: () {
                  Navigator.pop(ctx);
                  _promptCreateGroup(context, addPaths: [path]);
                },
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: () {
                      widget.onSetSongGroups(path, selected);
                      Navigator.pop(ctx);
                    },
                    icon: const Icon(Icons.check_rounded),
                    label: const Text('Save'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Bulk: pick a group to add the current selection to.
  void _bulkAddToGroup(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final paths = _selected.toList();
    showAdaptiveSheet(
      context: context,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Text('Add ${paths.length} to group',
                style:
                    const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
            const SizedBox(height: 6),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final g in widget.groups.keys)
                    ListTile(
                      dense: true,
                      leading: Icon(Icons.folder_rounded, color: accentInk(scheme)),
                      title: Text(g),
                      onTap: () {
                        widget.onAddManyToGroup(paths, g);
                        Navigator.pop(ctx);
                        _exitSelect();
                      },
                    ),
                ],
              ),
            ),
            Divider(height: 1, color: scheme.outlineVariant.withAlpha(70)),
            ListTile(
              leading: Icon(Icons.add_rounded, color: accentInk(scheme)),
              title:
                  Text('New group…', style: TextStyle(color: accentInk(scheme))),
              onTap: () {
                Navigator.pop(ctx);
                _promptCreateGroup(context, addPaths: paths);
                _exitSelect();
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  // Sort picker.
  void _showSort(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget tile(_PlSort mode, IconData icon, String label) {
      final on = _sort == mode;
      return ListTile(
        dense: true,
        selected: on,
        selectedTileColor: scheme.primary.withValues(alpha: 0.10),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Radii.md)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14),
        leading: Icon(icon,
            color: on ? scheme.primary : scheme.onSurfaceVariant),
        title: Text(label,
            style: TextStyle(
                color: on ? scheme.primary : null,
                fontWeight: on ? FontWeight.w700 : FontWeight.w500)),
        trailing: on
            ? Icon(Icons.check_rounded, color: accentInk(scheme))
            : null,
        onTap: () {
          setState(() => _sort = mode);
          _persistFilters();
          Navigator.pop(context);
        },
      );
    }
    showAdaptiveSheet(
      context: context,
      backgroundColor: Colors.transparent,
      // No theme outline — this sheet draws its own card.
      shape: const RoundedRectangleBorder(),
      builder: (ctx) => Container(
        margin: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(Radii.xl),
          border: Border.all(color: scheme.primary.withAlpha(50)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withAlpha(70),
              blurRadius: Depth.lg,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                    color: scheme.onSurfaceVariant.withAlpha(80),
                    borderRadius: BorderRadius.circular(2)),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  const SizedBox(width: 6),
                  Icon(Icons.swap_vert_rounded,
                      size: 18, color: accentInk(scheme)),
                  const SizedBox(width: 8),
                  Text('Sort by',
                      style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 15,
                          color: scheme.onSurface)),
                ],
              ),
              const SizedBox(height: 6),
              tile(_PlSort.manual, Icons.reorder_rounded, 'Custom (added order)'),
            tile(_PlSort.az, Icons.sort_by_alpha_rounded, 'Title A → Z'),
            tile(_PlSort.za, Icons.sort_by_alpha_rounded, 'Title Z → A'),
            tile(_PlSort.fileName, Icons.text_snippet_rounded, 'File name'),
            tile(_PlSort.artist, Icons.person_rounded, 'Artist'),
            tile(_PlSort.recent, Icons.schedule_rounded, 'Recently added'),
            tile(_PlSort.duration, Icons.timer_outlined, 'Duration (shortest first)'),
              tile(_PlSort.size, Icons.sd_storage_rounded,
                  'File size (largest first)'),
              const SizedBox(height: 6),
            ],
          ),
        ),
      ),
    );
  }

  /// ⋮ → "Find real name": identify the song by its sound (the same
  /// service as "Identify a song", fed a slice of the file itself), then
  /// offer the title + artist it found as this song's details.
  Future<void> _findRealName(String path) async {
    showToast(context, 'Listening to the song…', type: ToastType.info);
    Map<String, dynamic>? res;
    var readable = false; // set once the file's bytes are in hand
    try {
      final f = File(path);
      final len = await f.length();
      final lower = path.toLowerCase();
      final mp3 = lower.endsWith('.mp3');
      // A ~1.5 MB slice from a quarter in (MP3 frames resync anywhere);
      // other formats go whole (the service takes up to 6 MB).
      const slice = 1536 * 1024;
      const maxWhole = 6 * 1024 * 1024 - 1024;
      final raf = await f.open();
      List<int> bytes;
      try {
        if (mp3 && len > slice * 2) {
          await raf.setPosition(len ~/ 4);
          bytes = await raf.read(slice);
        } else {
          bytes = await raf.read(len > maxWhole ? maxWhole : len);
        }
      } finally {
        await raf.close();
      }
      readable = true;
      final ext = lower.split('.').last;
      final mime = ext == 'wav'
          ? 'audio/wav'
          : (ext == 'm4a' || ext == 'aac')
              ? 'audio/aac'
              : ext == 'ogg' || ext == 'opus'
                  ? 'audio/ogg'
                  : ext == 'flac'
                      ? 'audio/flac'
                      : 'audio/mpeg';
      res = await ApiService()
          .recognizeSong(bytes: bytes, filename: 'song.$ext', mime: mime);
    } catch (_) {}
    if (!mounted) return;
    if (res == null || res['matched'] != true) {
      final why = !readable
          ? 'Ozily can’t open this file to listen to it'
          : res?['error'] == 'limit'
          ? (res?['detail'] ?? '').toString()
          : res?['error'] == 'not_configured'
          ? 'Song recognition isn’t set up on the server yet'
          : res?['error'] == 'service_error'
              ? 'The recognition service is busy — try again later'
              : 'Couldn’t recognise this one';
      showToast(context, why, type: ToastType.info);
      return;
    }
    final title = (res['title'] ?? '').toString().trim();
    final artist = (res['artist'] ?? '').toString().trim();
    if (title.isEmpty) {
      showToast(context, 'Couldn’t recognise this one', type: ToastType.info);
      return;
    }
    showToast(
      context,
      'It’s “$title”${artist.isEmpty ? '' : ' by $artist'}',
      type: ToastType.success,
      duration: const Duration(seconds: 12),
      detail: 'Use this name for the song?',
      actions: [
        ToastAction('No', () {}),
        ToastAction('Use it', () async {
          final old = metadataStore.of(path);
          await metadataStore.set(
              path,
              TrackMeta(
                  title: title,
                  artist: artist.isEmpty ? old?.artist : artist,
                  album: old?.album,
                  genre: old?.genre,
                  year: old?.year));
          SongNames.instance.addArtist(artist);
          if (mounted) setState(() {});
        }),
      ],
    );
  }

  static const _kRediscoverSeen = 'pl_rediscover_seen_v1';

  /// A favourite gone quiet: played 3+ times, last played over 90 days ago.
  bool _forgotten(String path) {
    final plays = widget.playCounts[path] ?? 0;
    final last = widget.lastPlayed[path] ?? 0;
    if (plays < 3 || last <= 0) return false;
    return DateTime.now()
            .difference(DateTime.fromMillisecondsSinceEpoch(last))
            .inDays >=
        90;
  }

  /// "You haven't played these in 3 months" — at most once a week, never
  /// together with the Tidy banner, gone once opened or dismissed.
  Widget _rediscoverBanner(ColorScheme scheme) {
    if (_smart != _Smart.none || _activeGroup != null || _favOnly) {
      return const SizedBox.shrink();
    }
    final dismissed = prefsNow?.getInt(_kTidyDismissed) ?? 0;
    final messyN = _messySongs().length;
    final tidyShowing = messyN >= 3 && messyN > dismissed;
    if (tidyShowing) return const SizedBox.shrink();
    final seen = prefsNow?.getInt(_kRediscoverSeen) ?? 0;
    if (DateTime.now().millisecondsSinceEpoch - seen <
        const Duration(days: 7).inMilliseconds) {
      return const SizedBox.shrink();
    }
    final n = widget.playlist.where(_forgotten).length;
    if (n < 3) return const SizedBox.shrink();
    void done() => prefsNow?.setInt(
        _kRediscoverSeen, DateTime.now().millisecondsSinceEpoch);
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
        decoration: BoxDecoration(
          color: scheme.tertiary.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(Radii.lg),
          border: Border.all(color: scheme.tertiary.withValues(alpha: 0.22)),
        ),
        child: Row(children: [
          Icon(Icons.auto_awesome_rounded, size: 18, color: scheme.tertiary),
          const SizedBox(width: 10),
          Expanded(
            child: Text('$n favourites you haven’t played in 3 months',
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface)),
          ),
          IconButton(
            tooltip: 'Not now',
            icon: Icon(Icons.close_rounded,
                size: 18, color: scheme.onSurfaceVariant),
            onPressed: () => setState(done),
          ),
          FilledButton.tonal(
            style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                shape: const StadiumBorder()),
            onPressed: () => setState(() {
              done();
              _smart = _Smart.rediscover;
              _activeGroup = null;
              _favOnly = false;
            }),
            child: const Text('Listen'),
          ),
        ]),
      ),
    );
  }

  static const _kDupSplit = 'pl_dup_split_v1';
  // Shown path → the other copies hidden behind it, and its duplicate key.
  final Map<String, List<String>> _copiesOf = {};
  final Map<String, String> _dupKeyOf = {};

  static String _dupNorm(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'\(feat\.[^)]*\)'), ' ')
      .replaceAll(RegExp(r'[^a-z0-9\u00c0-\u024f]+'), ' ')
      .trim();

  /// Same title + artist and the same length (± 2 s; or the same file size
  /// when the length isn't known) = one song. Shows the best copy (not a
  /// WhatsApp copy, the bigger / higher-quality file) where the first copy
  /// stood; the rest wait behind ⋮ ("1 more copy"). "These are different
  /// songs" keeps a title apart for good.
  List<MapEntry<int, String>> _collapseDuplicates(
      List<MapEntry<int, String>> es) {
    _copiesOf.clear();
    _dupKeyOf.clear();
    if (es.length < 2) return es;
    final split = (prefsNow?.getStringList(_kDupSplit) ?? const []).toSet();
    // cluster: first index in `es`, members
    final clusters = <String, List<List<MapEntry<int, String>>>>{};
    final firstPos = <List<MapEntry<int, String>>, int>{};
    for (var i = 0; i < es.length; i++) {
      final e = es[i];
      final t = _dupNorm(_effTitle(e.value));
      if (t.length < 2) continue;
      final key = '$t|${_dupNorm(_effArtist(e.value))}';
      if (split.contains(key)) continue;
      _dupKeyOf[e.value] = key;
      final list = clusters.putIfAbsent(key, () => []);
      List<MapEntry<int, String>>? home;
      for (final c in list) {
        if (_sameSong(c.first.value, e.value)) {
          home = c;
          break;
        }
      }
      if (home == null) {
        home = [e];
        list.add(home);
        firstPos[home] = i;
      } else {
        home.add(e);
      }
    }
    final drop = <String>{};
    final replace = <int, MapEntry<int, String>>{}; // position → best
    for (final list in clusters.values) {
      for (final c in list) {
        if (c.length < 2) continue;
        c.sort((a, b) => _copyScore(b.value).compareTo(_copyScore(a.value)));
        final best = c.first;
        _copiesOf[best.value] = [for (final x in c.skip(1)) x.value];
        for (final x in c) {
          if (x != best) drop.add(x.value);
        }
        replace[firstPos[c]!] = best;
        drop.remove(best.value);
      }
    }
    if (drop.isEmpty) return es;
    final out = <MapEntry<int, String>>[];
    final placed = <String>{};
    for (var i = 0; i < es.length; i++) {
      final e = replace[i] ?? es[i];
      if (drop.contains(e.value) || !placed.add(e.value)) continue;
      out.add(e);
    }
    return out;
  }

  bool _sameSong(String a, String b) {
    final da = _durMs[a], db = _durMs[b];
    if (da != null && db != null && da > 0 && db > 0) {
      return (da - db).abs() <= 2000;
    }
    final sa = _sizeB[a], sb = _sizeB[b];
    return sa != null && sa > 0 && sa == sb;
  }

  int _copyScore(String p) {
    final l = p.toLowerCase();
    var s = (_sizeB[p] ?? 0) ~/ 1024; // bigger file ≈ better quality
    if (!l.contains('whatsapp')) s += 1 << 30;
    if (metadataStore.of(p) != null) s += 1 << 20; // the one you edited
    if (widget.favorites.contains(p)) s += 1 << 21;
    return s;
  }

  static const _kTidyDismissed = 'pl_tidy_dismissed_v1';

  /// Untagged songs whose file name reads messy and that you haven't edited.
  List<String> _messySongs() => widget.playlist
      .where((p) =>
          metadataStore.of(p) == null && SongNames.instance.looksMessy(p))
      .toList();

  /// "23 song names look messy — Tidy them": saves the clean title + artist
  /// as your song details (they follow your account), with Undo. "Not now"
  /// hides it until more messy names arrive.
  Widget _tidyBanner(ColorScheme scheme) {
    final messy = _messySongs();
    final dismissed = prefsNow?.getInt(_kTidyDismissed) ?? 0;
    if (messy.length < 3 || messy.length <= dismissed) {
      return const SizedBox.shrink();
    }
    final n = messy.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
        decoration: BoxDecoration(
          color: scheme.primary.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(Radii.lg),
          border: Border.all(color: scheme.primary.withValues(alpha: 0.22)),
        ),
        child: Row(children: [
          Icon(Icons.auto_fix_high_rounded, size: 18, color: scheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text('$n song names look messy',
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface)),
          ),
          TextButton(
            onPressed: () {
              prefsNow?.setInt(_kTidyDismissed, n);
              setState(() {});
            },
            child: const Text('Not now'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                shape: const StadiumBorder()),
            onPressed: () => _tidyAll(messy),
            child: const Text('Tidy them'),
          ),
        ]),
      ),
    );
  }

  Future<void> _tidyAll(List<String> paths) async {
    final edits = <String, TrackMeta?>{};
    for (final p in paths) {
      final n = SongNames.instance.parse(p);
      edits[p] = TrackMeta(
          title: n.title, artist: n.artist.isEmpty ? null : n.artist);
    }
    await metadataStore.setMany(edits);
    if (!mounted) return;
    setState(() {});
    showToast(context, 'Tidied ${paths.length} song names ✨',
        type: ToastType.success,
        duration: const Duration(seconds: 8),
        actions: [
          ToastAction('Undo', () async {
            await metadataStore.setMany({for (final p in paths) p: null});
            // Undo = "keep these names": never offered again.
            await SongNames.instance.keep(paths);
            if (mounted) setState(() {});
          }),
        ]);
  }

  /// The quiet last line: "12 voice notes & recordings hidden · Show".
  Widget _hiddenLine(ColorScheme scheme) {
    return ValueListenableBuilder<List<String>>(
      valueListenable: SongFilter.instance.hiddenList,
      builder: (context, hidden, _) {
        if (hidden.isEmpty) return const SizedBox(height: 8);
        final n = hidden.length;
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
          child: Center(
            child: TextButton.icon(
              onPressed: () => _showHidden(context),
              icon: Icon(Icons.mic_none_rounded,
                  size: 16, color: scheme.onSurfaceVariant),
              label: Text(
                '$n voice note${n == 1 ? '' : 's'} & recordings hidden · Show',
                style: TextStyle(
                    fontSize: 12.5, color: scheme.onSurfaceVariant),
              ),
            ),
          ),
        );
      },
    );
  }

  /// The hidden files, each with "This is a song" to bring it back.
  void _showHidden(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    showAdaptiveSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => ValueListenableBuilder<List<String>>(
        valueListenable: SongFilter.instance.hiddenList,
        builder: (ctx, hidden, _) => ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.75),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 2),
                child: Text('Hidden from your playlist',
                    style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: scheme.onSurface)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                    'Voice notes and recordings aren’t songs, so Ozily keeps '
                    'them out. Nothing is deleted — bring back any that are '
                    'really songs.',
                    style: TextStyle(
                        fontSize: 12.5, color: scheme.onSurfaceVariant)),
              ),
              if (hidden.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: Text('Nothing hidden')),
                ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: hidden.length,
                  itemBuilder: (_, i) {
                    final p = hidden[i];
                    final file = p.split(RegExp(r'[\\/]')).last;
                    return ListTile(
                      dense: true,
                      minTileHeight: 54,
                      leading: Icon(Icons.graphic_eq_rounded,
                          color: scheme.onSurfaceVariant),
                      title: Text(file,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: TextButton(
                        onPressed: () => SongFilter.instance.bringBack([p]),
                        child: const Text('This is a song'),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  // Per-track options sheet (⋮).
  void _showTrackOptions(
      BuildContext context, String path, int realIdx, bool isFav) {
    final scheme = Theme.of(context).colorScheme;
    final title = _effTitle(path);
    final artist = _effArtist(path);
    showAdaptiveSheet(
      context: context,
      backgroundColor: Colors.transparent,
      // No theme outline — this sheet draws its own card.
      shape: const RoundedRectangleBorder(),
      builder: (ctx) => Container(
        margin: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(Radii.xl),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                margin: const EdgeInsets.only(top: 10, bottom: 6),
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: scheme.onSurfaceVariant.withAlpha(80),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 15)),
                    if (artist.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 12, color: scheme.onSurfaceVariant)),
                      ),
                  ],
                ),
              ),
              Divider(height: 1, color: scheme.outlineVariant.withAlpha(70)),
              _optionTile(scheme, Icons.play_arrow_rounded, 'Play now', () {
                Navigator.pop(ctx);
                _playPath(path);
              }),
              _optionTile(scheme, Icons.playlist_add_rounded, 'Add to groups',
                  () {
                Navigator.pop(ctx);
                _showAddToGroups(context, path);
              }),
              if (widget.onSendToPartner != null &&
                  SongBridge.instance.partnerId?.call() != null)
                _optionTile(
                    scheme, Icons.favorite_rounded, 'Send to my partner', () {
                  Navigator.pop(ctx);
                  widget.onSendToPartner!(path);
                }, iconColor: scheme.primary),
              _optionTile(scheme, Icons.share_rounded, 'Share to chat', () {
                Navigator.pop(ctx);
                widget.onShare(path);
              }),
              if (widget.onDedicate != null)
                _optionTile(scheme, Icons.volunteer_activism_rounded,
                    'Dedicate to…', () {
                  Navigator.pop(ctx);
                  widget.onDedicate!(path);
                }),
              _optionTile(scheme, Icons.edit_rounded, 'Edit details', () {
                // Close the options sheet and open the edit sheet in the SAME
                // frame so they cross-fade (options slides down as edit slides
                // up) — no dead gap where the screen just sits on the playlist,
                // which is what made this feel stuck/slow. The Title field
                // autofocuses so the keyboard rises with the sheet.
                Navigator.pop(ctx);
                _showEditDetails(context, path);
              }),
              _optionTile(
                scheme,
                isFav ? Icons.favorite : Icons.favorite_border,
                isFav ? 'Remove from favourites' : 'Add to favourites',
                () {
                  Navigator.pop(ctx);
                  widget.onFavorite(path);
                },
                iconColor: isFav ? Colors.pinkAccent : null,
              ),
              if ((_copiesOf[path] ?? const []).isNotEmpty)
                _optionTile(
                    scheme,
                    Icons.call_split_rounded,
                    '${_copiesOf[path]!.length} more '
                    'cop${_copiesOf[path]!.length == 1 ? 'y' : 'ies'} · '
                    'These are different songs', () {
                  Navigator.pop(ctx);
                  final k = _dupKeyOf[path];
                  if (k == null) return;
                  final s = (prefsNow?.getStringList(_kDupSplit) ?? const [])
                      .toSet()
                    ..add(k);
                  prefsNow?.setStringList(_kDupSplit, s.toList());
                  setState(() {});
                }),
              if (CoverArt.instance.hasCover(path))
                _optionTile(scheme, Icons.hide_image_outlined, 'Wrong cover',
                    () {
                  Navigator.pop(ctx);
                  CoverArt.instance.markWrong(path);
                }),
              // No usable name ("Track 07", "AUD…")? Ask the song itself.
              if (!kIsWeb)
                _optionTile(scheme, Icons.graphic_eq_rounded,
                    'Find real name', () {
                  Navigator.pop(ctx);
                  _findRealName(path);
                }),
              // A voice note / recording that slipped in: out, and it never
              // comes back on a rescan ("This is a song" undoes it).
              _optionTile(scheme, Icons.mic_off_rounded, 'Not a song', () {
                Navigator.pop(ctx);
                SongFilter.instance.hide(path);
                widget.onRemove(realIdx);
                showToast(context, 'Hidden — find it under “hidden” at the '
                    'bottom of the list', type: ToastType.info);
              }),
              _optionTile(
                scheme,
                Icons.playlist_remove_rounded,
                'Remove from list',
                () {
                  Navigator.pop(ctx);
                  _confirmRemove(realIdx, title);
                },
                danger: true,
              ),
              const SizedBox(height: 6),
            ],
          ),
        ),
      ),
    );
  }

  /// Confirm before removing a track from the playlist (no accidental deletes).
  Future<void> _confirmRemove(int realIdx, String title) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (dctx) {
        final scheme = Theme.of(dctx).colorScheme;
        return AlertDialog(
          title: const Text('Remove track?'),
          content: Text(
            'Remove "$title" from your playlist?\n'
            'This only removes it from the list — the file stays on your device.',
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dctx, false),
                child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: scheme.error),
              onPressed: () => Navigator.pop(dctx, true),
              child: const Text('Remove'),
            ),
          ],
        );
      },
    );
    if (yes == true) widget.onRemove(realIdx);
  }

  Widget _optionTile(ColorScheme scheme, IconData icon, String label,
      VoidCallback onTap,
      {Color? iconColor, bool danger = false}) {
    final c = danger ? scheme.error : scheme.onSurface;
    return ListTile(
      dense: true,
      leading: Icon(icon, color: iconColor ?? c, size: 22),
      title: Text(label, style: TextStyle(color: c, fontSize: 14)),
      onTap: onTap,
    );
  }

  String _activeFilterLabel() {
    if (_smart == _Smart.recent) return 'Recent';
    if (_smart == _Smart.most) return 'Most played';
    if (_smart == _Smart.ours) return 'Our songs';
    if (_smart == _Smart.rediscover) return 'Rediscover';
    if (_activeGroup != null) return _activeGroup!;
    if (_favOnly) return 'Favourites';
    return 'All';
  }

  bool get _isFiltered =>
      _smart != _Smart.none || _activeGroup != null || _favOnly;

  void _playPath(String path) {
    final disp = _displayed();
    final paths = disp.map((e) => e.value).toList();
    final pos = paths.indexOf(path);
    widget.onPlayScope(paths, pos < 0 ? 0 : pos, false);
  }

  // ── Edit track details (in-app, Play-safe — no file rewrite) ────────────────
  Future<void> _showEditDetails(BuildContext context, String path) async {
    final scheme = Theme.of(context).colorScheme;
    final o = metadataStore.of(path);
    final ta = _titleArtistOf(path);
    final titleC = TextEditingController(text: o?.title ?? ta.$1);
    final artistC = TextEditingController(text: o?.artist ?? (ta.$2 ?? ''));
    final albumC = TextEditingController(text: o?.album ?? '');
    final genreC = TextEditingController(text: o?.genre ?? '');
    final yearC = TextEditingController(text: o?.year ?? '');

    Widget field(String label, TextEditingController c,
        {TextInputType? kb, IconData? icon, bool autofocus = false}) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: c,
          keyboardType: kb,
          // Focus the first field on open so the keyboard rises together with
          // the sheet (one smooth motion) instead of on a second tap.
          autofocus: autofocus,
          decoration: InputDecoration(
            labelText: label,
            prefixIcon: icon != null ? Icon(icon, size: 20) : null,
            isDense: true,
            filled: true,
            fillColor: scheme.surfaceContainerHighest,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(Radii.md),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      );
    }

    await showAdaptiveSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: 8,
            bottom: MediaQuery.of(ctx).viewInsets.bottom + 16),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  margin: const EdgeInsets.only(top: 4, bottom: 12),
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: scheme.onSurfaceVariant.withAlpha(80),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Row(
                children: [
                  Icon(Icons.edit_note_rounded, color: accentInk(scheme)),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text('Edit details',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 16)),
                  ),
                  TextButton.icon(
                    onPressed: () {
                      titleC.text = _cleanTrackName(titleC.text);
                    },
                    icon: const Icon(Icons.auto_fix_high_rounded, size: 16),
                    label: const Text('Clean'),
                    style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(0, 32),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              field('Title', titleC,
                  icon: Icons.music_note_rounded, autofocus: true),
              field('Artist', artistC, icon: Icons.person_rounded),
              field('Album', albumC, icon: Icons.album_rounded),
              Row(
                children: [
                  Expanded(child: field('Genre', genreC)),
                  const SizedBox(width: 10),
                  SizedBox(
                    width: 110,
                    child: field('Year', yearC, kb: TextInputType.number),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              FilledButton.icon(
                onPressed: () async {
                  await metadataStore.set(
                    path,
                    TrackMeta(
                      title: titleC.text.trim(),
                      artist: artistC.text.trim(),
                      album: albumC.text.trim(),
                      genre: genreC.text.trim(),
                      year: yearC.text.trim(),
                    ),
                  );
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (mounted) setState(() {});
                },
                icon: const Icon(Icons.check_rounded),
                label: const Text('Save details'),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final displayed = _displayed();
    final displayedPaths = displayed.map((e) => e.value).toList();
    // On the CHAT surface the app's own now-playing bar (richer, at the bottom)
    // already controls playback, so the card drawer omits its inline strip —
    // otherwise one playing song would show two transport controls. On the music
    // surface there's no bottom bar, so the strip stays as the drawer's control.
    final bool appBarHandlesPlayback = widget.hostIsChat;

    return Container(
      // In drawer mode the surrounding Material provides the surface, left-
      // rounded corners and elevation, so this inner container stays flush with
      // no margin/border of its own. The bottom-sheet look keeps its card.
      margin: widget.drawer
          ? EdgeInsets.zero
          : const EdgeInsets.only(left: 8, right: 8, bottom: 8),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: scheme.surface,
        // Full page: round the corners so the header + footer sit inside the
        // music panel's rounded frame instead of squaring off against it.
        // Chat drawer: flush. Bottom sheet: its own rounded card.
        borderRadius: widget.fullPage
            ? BorderRadius.circular(Radii.xl)
            : (widget.drawer ? BorderRadius.zero : BorderRadius.circular(Radii.xl)),
        border: widget.fullPage
            ? Border.all(color: scheme.primary.withAlpha(60))
            : (widget.drawer
                ? null
                : Border.all(color: scheme.primary.withAlpha(130))),
        boxShadow: widget.drawer
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withAlpha(50),
                  blurRadius: Depth.lg,
                  offset: const Offset(0, 8),
                ),
              ],
      ),
      child: Column(
        // Stretch every row to the full panel width so the header spans edge to
        // edge and its trailing collapse chevron stays pinned to the far right,
        // however wide the panel is stretched.
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Grab handle — bottom-sheet only (tap OR slide down to dismiss). The
          // drawer collapses via its header back button or a right swipe.
          if (!widget.drawer)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onClose,
              onVerticalDragEnd: (d) {
                if ((d.primaryVelocity ?? 0) > 0) widget.onClose();
              },
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 6),
                width: double.infinity,
                alignment: Alignment.center,
                child: Container(
                  width: 44,
                  height: 5,
                  decoration: BoxDecoration(
                    color: scheme.onSurfaceVariant.withAlpha(90),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
            ),

          if (_freeMode)
            Expanded(
              child: FreeMusicPanel(
                  onBack: () => setState(() => _freeMode = false)),
            )
          else ...[
          // Header — either the normal header or the multi-select action bar.
          _selecting
              ? _selectionBar(scheme)
              : _header(scheme, shownCount: displayed.length),

          // Search + filter + sort — the ONLY chrome above the list now. The
          // old always-on chip row and the Play/Shuffle row were folded into
          // the filter menu (the funnel button) to give the list more room.
          if (!_selecting)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      onTapOutside: unfocusOnTapOutside,
                      controller: _searchCtrl,
                      onChanged: (v) => setState(() => _search = v),
                      decoration: InputDecoration(
                        // Pill, like every search box (theme borders are 12 px boxes).
                        border: pillSearchBorder(scheme),
                        enabledBorder: pillSearchBorder(scheme),
                        focusedBorder: pillSearchBorder(scheme, focused: true),
                        // One compact height for every search pill (38 px, like Circle's).
                        isDense: true,
                        constraints: const BoxConstraints(minHeight: 38, maxHeight: 38),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        prefixIconConstraints: const BoxConstraints(minWidth: 40, minHeight: 38, maxHeight: 38),
                        suffixIconConstraints: const BoxConstraints(minWidth: 38, minHeight: 38, maxHeight: 38),
                        hintText: 'Search tracks…',
                        prefixIcon: const Icon(Icons.search, size: 18),
                        filled: true,
                        fillColor: scheme.surfaceContainerHighest,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  // Two DISTINCT controls (no longer a pair of look-alike
                  // icons): the funnel picks WHICH tracks show (All / Recent /
                  // groups + play), the swap-arrows pill picks their ORDER. Both
                  // grow a label when active so their job is obvious at a glance.
                  _filterButton(scheme),
                  const SizedBox(width: 6),
                  _sortButton(scheme),
                ],
              ),
            ),

          // "23 song names look messy · Tidy them" (only when there are),
          // else a gentle "Rediscover" nudge.
          if (!_selecting) _tidyBanner(scheme),
          if (!_selecting) _rediscoverBanner(scheme),

          // Track list.
          Expanded(
            child: widget.loading && widget.playlist.isEmpty
                ? _loadingView(scheme)
                : displayed.isEmpty
                    ? _emptyView(scheme)
                    : ListView.builder(
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        controller: _listCtrl,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 4),
                        // + one quiet line at the end when voice notes /
                        // recordings were kept out ("12 hidden · Show").
                        itemCount: displayed.length + 1,
                        itemBuilder: (ctx, i) => i < displayed.length
                            ? _row(scheme, displayed, displayedPaths, i)
                            : _hiddenLine(scheme),
                      ),
          ),
          ],

          // Inline transport strip — control playback without leaving the list.
          // Skipped on phone (the app's now-playing bar handles it), so a single
          // song never shows two players stacked.
          if (widget.hasTrack && !_selecting && !appBarHandlesPlayback)
            _transportStrip(scheme),
        ],
      ),
    );
  }

  // ── Header ──────────────────────────────────────────────────────────────────

  Widget _header(ColorScheme scheme, {int? shownCount}) {
    // The header doubles as a swipe handle: a downward or rightward fling
    // dismisses the playlist (back to Now Playing), alongside the back/collapse
    // button. The scrolling track list below is untouched.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragEnd: (d) {
        if ((d.primaryVelocity ?? 0) > 150) widget.onClose();
      },
      onHorizontalDragEnd: (d) {
        if ((d.primaryVelocity ?? 0) > 200) widget.onClose();
      },
      child: Container(
        padding: EdgeInsets.fromLTRB(widget.fullPage ? 8 : 12, 10, 10, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withAlpha(120),
        border: Border(
            bottom: BorderSide(color: scheme.outlineVariant.withAlpha(80))),
      ),
      child: LayoutBuilder(builder: (ctx, c) {
        // The header's actions, described once and drawn two ways: chips in
        // one row on wide panels, a neat toolbar strip on phones.
        final messyNow = _messySongs();
        final actions = <({
          IconData icon,
          String tip,
          void Function(BuildContext)? onTap,
          bool active,
          Color? activeColor,
        })>[
          (
            icon: Icons.add_rounded,
            tip: 'Add music',
            onTap: _addMenu,
            active: false,
            activeColor: null,
          ),
          (
            icon: _favOnly
                ? Icons.favorite_rounded
                : Icons.favorite_border_rounded,
            tip: _favOnly ? 'Showing favourites' : 'Favourites',
            onTap: (_) {
              setState(() {
                _favOnly = !_favOnly;
                if (_favOnly) {
                  _activeGroup = null;
                  _smart = _Smart.none;
                }
              });
              _persistFilters();
            },
            active: _favOnly,
            activeColor: Colors.pinkAccent,
          ),
          (
            icon: Icons.checklist_rounded,
            tip: 'Select songs',
            onTap: widget.playlist.isEmpty
                ? null
                : (_) => setState(() {
                      _selecting = true;
                      _selected.clear();
                    }),
            active: false,
            activeColor: null,
          ),
          // Tidy names any time (shuffle lives in the player's ⋮ menu). It
          // glows amber while some names look messy.
          (
            icon: Icons.auto_fix_high_rounded,
            tip: messyNow.isEmpty
                ? 'Song names are tidy'
                : 'Tidy ${messyNow.length} song name${messyNow.length == 1 ? '' : 's'}',
            onTap: widget.playlist.isEmpty
                ? null
                : (_) {
                    if (messyNow.isEmpty) {
                      showToast(context, 'All your song names look tidy ✨',
                          type: ToastType.success);
                    } else {
                      _tidyAll(messyNow);
                    }
                  },
            active: messyNow.isNotEmpty,
            activeColor: Colors.amber,
          ),
          if (widget.hasTrack)
            (
              icon: Icons.my_location_rounded,
              tip: 'Find the playing song',
              onTap: (_) => _locateNow(),
              active: false,
              activeColor: null,
            ),
        ];

        final leading = widget.fullPage
            ? _backBtn(scheme)
            : Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Icon(Icons.queue_music_rounded,
                    color: accentInk(scheme), size: 20),
              );
        final trailing = widget.fullPage
            ? null
            : AlutaTapChip(
                icon: widget.drawer
                    ? Icons.chevron_right_rounded
                    : Icons.keyboard_arrow_down_rounded,
                tooltip: widget.drawer ? 'Collapse' : 'Close',
                onTap: widget.onClose,
              );
        final title = Row(mainAxisSize: MainAxisSize.min, children: [
          const Flexible(
            child: Text('Playlist',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                overflow: TextOverflow.ellipsis),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: scheme.primary.withAlpha(30),
              borderRadius: BorderRadius.circular(Radii.md),
            ),
            child: Text('${widget.playlist.length}',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: accentInk(scheme))),
          ),
        ]);

        final wide = c.maxWidth >= 44.0 * actions.length + 190;
        if (wide) {
          return Row(children: [
            leading,
            const SizedBox(width: 8),
            // The title takes ALL the free room (left-aligned), so the
            // actions sit flush right. (Flexible + Spacer split it in half
            // and parked the actions mid-header on a full-screen player.)
            Expanded(
              child: Align(alignment: Alignment.centerLeft, child: title),
            ),
            for (final a in actions)
              Builder(
                builder: (bctx) => AlutaTapChip(
                  icon: a.icon,
                  tooltip: a.tip,
                  active: a.active,
                  activeColor: a.activeColor,
                  onTap: a.onTap == null ? null : () => a.onTap!(bctx),
                ),
              ),
            if (trailing != null) ...[const SizedBox(width: 6), trailing],
          ]);
        }
        // Phones: ONE row — [← 93] back + song count, then the toolbar strip
        // with the actions evenly inside it (no separate title row: more
        // room for the songs).
        final total = widget.playlist.length;
        final shown = shownCount ?? _displayed().length;
        final filtered = shown != total;
        final countTip = filtered
            ? '${_groupedCount(shown)} of ${_groupedCount(total)} songs'
            : '${_groupedCount(total)} ${total == 1 ? 'song' : 'songs'}';
        final backCount = Tooltip(
          message: widget.fullPage
              ? 'Back to Now Playing · $countTip'
              : countTip,
          child: Material(
            color: scheme.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(Radii.lg),
              side: BorderSide(color: scheme.primary.withAlpha(40)),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: widget.fullPage ? widget.onClose : null,
              child: SizedBox(
                height: 44,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(
                        widget.fullPage
                            ? Icons.arrow_back_rounded
                            : Icons.queue_music_rounded,
                        size: 20,
                        color: accentInk(scheme)),
                    const SizedBox(width: 5),
                    // Count badge: never wider than ~5 characters —
                    // 93 · 999 · 5,000 · 12.3k · 250k · 1.2M — and it
                    // shrinks rather than ever overflowing.
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 46),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: scheme.primary.withAlpha(30),
                            borderRadius: BorderRadius.circular(Radii.md),
                          ),
                          child: Text(_compactCount(shown),
                              maxLines: 1,
                              style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w800,
                                  color: accentInk(scheme),
                                  fontFeatures: const [
                                    FontFeature.tabularFigures()
                                  ])),
                        ),
                      ),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        );
        return Row(children: [
          backCount,
          const SizedBox(width: 8),
          Expanded(child: Container(
            height: 44,
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(Radii.lg),
              border: Border.all(color: scheme.primary.withAlpha(40)),
            ),
            child: Row(children: [
              for (var i = 0; i < actions.length; i++) ...[
                if (i > 0)
                  Container(
                      width: 1,
                      height: 20,
                      color: scheme.outlineVariant.withAlpha(90)),
                Expanded(
                  child: Builder(builder: (bctx) {
                    final a = actions[i];
                    final color = a.active
                        ? (a.activeColor ?? scheme.primary)
                        : (a.onTap == null
                            ? scheme.onSurface.withAlpha(70)
                            : scheme.primary);
                    return Tooltip(
                      message: a.tip,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(Radii.md),
                        onTap: a.onTap == null ? null : () => a.onTap!(bctx),
                        child: SizedBox.expand(
                          child: Icon(a.icon, size: 21, color: color),
                        ),
                      ),
                    );
                  }),
                ),
              ],
            ]),
          )),
          if (trailing != null) ...[const SizedBox(width: 6), trailing],
        ]);
      }),
      ),
    );
  }

  /// 1234 → "1,234" (for tooltips: the exact number).
  String _groupedCount(int n) {
    final s = n.toString();
    final b = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
      b.write(s[i]);
    }
    return b.toString();
  }

  /// The header badge: exact up to 9,999 ("93", "5,000"), then short —
  /// "12.3k", "250k", "1.2M" — so it never grows past ~5 characters.
  String _compactCount(int n) {
    if (n < 10000) return _groupedCount(n);
    String short(double v) {
      final one = v.toStringAsFixed(1);
      return one.endsWith('.0') ? one.substring(0, one.length - 2) : one;
    }
    if (n < 100000) return '${short(n / 1000)}k';
    if (n < 1000000) return '${(n / 1000).floor()}k';
    return '${short(n / 1000000)}M';
  }

  // Back to Now Playing (full-page mode) — the same tactile chip as the rest.
  Widget _backBtn(ColorScheme scheme) {
    return AlutaTapChip(
      icon: Icons.arrow_back_rounded,
      tooltip: 'Back to Now Playing',
      onTap: widget.onClose,
    );
  }

  /// "+" → scan / pick music from this device, or open Free music.
  Future<void> _addMenu(BuildContext chipCtx) async {
    final box = chipCtx.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(chipCtx).context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null) return;
    final topLeft = box.localToGlobal(Offset(0, box.size.height + 4),
        ancestor: overlay);
    final scheme = Theme.of(context).colorScheme;
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
          topLeft & const Size(1, 1), Offset.zero & overlay.size),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.lg)),
      items: [
        PopupMenuItem(
          value: 'device',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.phone_android_rounded, color: accentInk(scheme)),
            title: const Text('From this device'),
            subtitle: const Text('Find new songs saved here'),
          ),
        ),
        PopupMenuItem(
          value: 'free',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading:
                Icon(Icons.travel_explore_rounded, color: accentInk(scheme)),
            title: const Text('Free music'),
            subtitle: const Text('Songs artists share for free'),
          ),
        ),
      ],
    );
    if (!mounted) return;
    if (choice == 'device') widget.onAdd();
    if (choice == 'free') setState(() => _freeMode = true);
  }

  /// Scroll the list so the playing song sits mid-view (and flash it). If the
  /// current filter hides it, say so instead of jumping nowhere.
  /// ⋮ → "Share as status": what I'm playing becomes my music status in
  /// one tap (no composer). A new music status replaces my previous one.
  Future<void> _shareAsStatus(String path) async {
    final o = metadataStore.of(path);
    final ta = _titleArtistOf(path);
    final title = (o?.title?.trim().isNotEmpty ?? false) ? o!.title! : ta.$1;
    final artist =
        (o?.artist?.trim().isNotEmpty ?? false) ? o!.artist : ta.$2;
    // Preview it, pick its colours, add a line if you like — then post.
    final pick = await pickStatusColours(context,
        kind: QuickStatusKind.music, title: title, artist: artist ?? '');
    if (pick == null || !mounted) return;
    // Right away: it's on its way ("Your story" shows a posting ring too).
    showToast(context, 'Posting “$title” as your status…',
        type: ToastType.info);
    // The song itself travels with it — a 15-second moment friends HEAR
    // when they open the status. The playing song starts where I am in it;
    // another starts a third of the way in (past the intro).
    final dur = _durMs[path] ??
        (widget.currentIndex >= 0 &&
                widget.currentIndex < widget.playlist.length &&
                widget.playlist[widget.currentIndex] == path
            ? widget.player.duration?.inMilliseconds
            : null) ??
        0;
    final isNow = widget.currentIndex >= 0 &&
        widget.currentIndex < widget.playlist.length &&
        widget.playlist[widget.currentIndex] == path;
    var start = isNow
        ? widget.player.position.inMilliseconds
        : (dur > 60000 ? (dur * 0.33).round() : 0);
    if (dur > 0 && start > dur - 16000) start = (dur - 16000).clamp(0, dur);
    final clip = await uploadSongMoment(SongMoment(
      title: title,
      fileName: path.split(RegExp(r'[\\/]')).last,
      load: () => readFileBytes(path),
      startMs: start,
      durationMs: dur,
    ));
    final res = await ApiService().createStory(
        kind: 'music',
        musicTitle: title,
        musicArtist: artist,
        background: pick.background,
        caption: pick.text.isEmpty ? null : pick.text,
        songAssetId: clip?.$1,
        songTitle: clip == null ? null : title,
        songStartMs: clip?.$2);
    if (!mounted) return;
    showToast(
        context,
        res == null
            ? 'Couldn’t post it — check your connection and try again'
            : clip == null
                ? 'Posted 🎶 — the song’s sound couldn’t be added, its name is there'
                : 'Posted 🎶 — friends hear it when they open your status',
        type: res != null ? ToastType.success : ToastType.error);
  }

  void _locateNow() {
    final d = _displayed();
    final i = d.indexWhere((e) => e.key == widget.currentIndex);
    if (i < 0) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(
        content: Text('The playing song is hidden by the current filter'),
        duration: Duration(seconds: 2),
      ));
      return;
    }
    // The one ⌖ routine every song list shares: lands on the row itself,
    // centred, then it breathes once (a ♪ floats off it).
    locatePlayingRow(
      controller: _listCtrl,
      rowKey: _nowKey,
      index: i,
      count: d.length,
      glow: _nowGlow,
    );
  }

  Widget _selectionBar(ColorScheme scheme) {
    final paths = _selected.toList();
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
      decoration: BoxDecoration(
        color: scheme.primary.withAlpha(22),
        border: Border(
            bottom: BorderSide(color: scheme.outlineVariant.withAlpha(80))),
      ),
      child: Row(
        children: [
          // Raised 3D chip (red hairline) — the old flat icon was near-invisible
          // on the dark selection bar.
          HeaderActionButton(
            icon: Icons.close_rounded,
            tooltip: 'Cancel',
            onPressed: _exitSelect,
          ),
          const SizedBox(width: 4),
          Text('${_selected.length} selected',
              style: const TextStyle(fontWeight: FontWeight.bold)),
          const Spacer(),
          // Play just the picked songs, in list order.
          AlutaTapChip(
            icon: Icons.play_arrow_rounded,
            tooltip: 'Play selected',
            onTap: paths.isEmpty
                ? null
                : () {
                    final ordered = _displayed()
                        .map((e) => e.value)
                        .where(_selected.contains)
                        .toList();
                    widget.onPlayScope(
                        ordered.isEmpty ? paths : ordered, 0, false);
                    _exitSelect();
                  },
          ),
          if (widget.onShareMany != null)
            AlutaTapChip(
              icon: Icons.send_rounded,
              tooltip: 'Share to chats',
              onTap: paths.isEmpty
                  ? null
                  : () {
                      widget.onShareMany!(paths);
                      _exitSelect();
                    },
            ),
          AlutaTapChip(
            icon: Icons.playlist_add_rounded,
            tooltip: 'Add to group',
            onTap: paths.isEmpty ? null : () => _bulkAddToGroup(context),
          ),
          AlutaTapChip(
            icon: Icons.favorite_rounded,
            tooltip: 'Favourite',
            active: true,
            activeColor: Colors.pinkAccent,
            onTap: paths.isEmpty
                ? null
                : () => widget.onFavoriteMany(paths, true),
          ),
          AlutaTapChip(
            icon: Icons.delete_outline_rounded,
            tooltip: 'Remove',
            active: true,
            activeColor: scheme.error,
            onTap: paths.isEmpty
                ? null
                : () {
                    widget.onRemoveMany(paths);
                    _exitSelect();
                  },
          ),
        ],
      ),
    );
  }

  /// Compact filter control that sits in the search row: a funnel icon that
  /// grows a tinted label when a filter is active, so the current view is
  /// visible at a glance without a dedicated chip row. Tapping opens the menu.
  Widget _filterButton(ColorScheme scheme) {
    final on = _isFiltered;
    final fg = on ? scheme.primary : scheme.onSurfaceVariant;
    return Tooltip(
      message: 'Filter & play',
      child: InkWell(
        borderRadius: BorderRadius.circular(Radii.xl),
        onTap: () => _showFilterMenu(context),
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: on ? 10 : 8, vertical: 7),
          decoration: BoxDecoration(
            color: on ? scheme.primary.withAlpha(28) : Colors.transparent,
            borderRadius: BorderRadius.circular(Radii.xl),
            border: Border.all(
                color: on
                    ? scheme.primary.withAlpha(120)
                    : scheme.outlineVariant.withAlpha(120)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.filter_list_rounded, size: 18, color: fg),
              if (on) ...[
                const SizedBox(width: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 92),
                  child: Text(
                    _activeFilterLabel(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w600, color: fg),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Sort control that mirrors [_filterButton] but is visually distinct — a
  /// swap-arrows icon that grows a label (A → Z, Recent, …) when a non-default
  /// order is active, so it never reads as a duplicate of the filter funnel.
  Widget _sortButton(ColorScheme scheme) {
    final on = _sort != _PlSort.manual;
    final fg = on ? scheme.primary : scheme.onSurfaceVariant;
    return Tooltip(
      message: 'Sort order',
      child: InkWell(
        borderRadius: BorderRadius.circular(Radii.xl),
        onTap: () => _showSort(context),
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: on ? 10 : 8, vertical: 7),
          decoration: BoxDecoration(
            color: on ? scheme.primary.withAlpha(28) : Colors.transparent,
            borderRadius: BorderRadius.circular(Radii.xl),
            border: Border.all(
                color: on
                    ? scheme.primary.withAlpha(120)
                    : scheme.outlineVariant.withAlpha(120)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.swap_vert_rounded, size: 18, color: fg),
              if (on) ...[
                const SizedBox(width: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 84),
                  child: Text(
                    _activeSortLabel(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w600, color: fg),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// The filter + play sheet: pick All / Recent / Most played / a group / make
  /// a new group, and Play or Shuffle the current view — everything the old
  /// chip row and Play/Shuffle row used to hold, now off the panel's main area.
  void _showFilterMenu(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final displayedPaths = _displayed().map((e) => e.value).toList();
    final label = _activeFilterLabel();
    final scopeWord = label == 'All' ? 'all' : label;

    void pick(VoidCallback apply) {
      setState(apply);
      _persistFilters();
      Navigator.pop(context);
    }

    Widget filterTile(IconData icon, String text, bool active, VoidCallback onTap,
        {Widget? trailing}) {
      return ListTile(
        dense: true,
        selected: active,
        selectedTileColor: scheme.primary.withValues(alpha: 0.10),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Radii.md)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14),
        leading:
            Icon(icon, color: active ? scheme.primary : scheme.onSurfaceVariant),
        title: Text(text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                color: active ? scheme.primary : null,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500)),
        trailing: trailing ??
            (active ? Icon(Icons.check_rounded, color: accentInk(scheme)) : null),
        onTap: onTap,
      );
    }

    showAdaptiveSheet(
      context: context,
      backgroundColor: Colors.transparent,
      // No theme outline — this sheet draws its own card.
      shape: const RoundedRectangleBorder(),
      builder: (ctx) => Container(
        margin: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(Radii.xl),
          border: Border.all(color: scheme.primary.withAlpha(50)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withAlpha(70),
              blurRadius: Depth.lg,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                    color: scheme.onSurfaceVariant.withAlpha(80),
                    borderRadius: BorderRadius.circular(2)),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  const SizedBox(width: 6),
                  Icon(Icons.filter_list_rounded,
                      size: 18, color: accentInk(scheme)),
                  const SizedBox(width: 8),
                  Text('Show',
                      style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 15,
                          color: scheme.onSurface)),
                ],
              ),
              const SizedBox(height: 6),
              Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  filterTile(
                    Icons.library_music_rounded,
                    'All songs',
                    _activeGroup == null && !_favOnly && _smart == _Smart.none,
                    () => pick(() {
                      _activeGroup = null;
                      _favOnly = false;
                      _smart = _Smart.none;
                    }),
                  ),
                  filterTile(
                    Icons.history_rounded,
                    'Recently played',
                    _smart == _Smart.recent,
                    () => pick(() {
                      _smart = _Smart.recent;
                      _activeGroup = null;
                      _favOnly = false;
                    }),
                  ),
                  filterTile(
                    Icons.trending_up_rounded,
                    'Most played',
                    _smart == _Smart.most,
                    () => pick(() {
                      _smart = _Smart.most;
                      _activeGroup = null;
                      _favOnly = false;
                    }),
                  ),
                  // Builds itself: songs you've listened to together.
                  filterTile(
                    Icons.favorite_rounded,
                    'Our songs',
                    _smart == _Smart.ours,
                    () => pick(() {
                      _smart = _Smart.ours;
                      _activeGroup = null;
                      _favOnly = false;
                    }),
                  ),
                  filterTile(
                    Icons.auto_awesome_rounded,
                    'Rediscover',
                    _smart == _Smart.rediscover,
                    () => pick(() {
                      _smart = _Smart.rediscover;
                      _activeGroup = null;
                      _favOnly = false;
                    }),
                  ),
                  if (widget.groups.isNotEmpty)
                    Divider(
                        height: 1, color: scheme.outlineVariant.withAlpha(70)),
                  for (final g in widget.groups.keys)
                    filterTile(
                      Icons.folder_rounded,
                      '$g (${widget.groups[g]?.length ?? 0})',
                      _activeGroup == g,
                      () => pick(() {
                        _activeGroup = g;
                        _favOnly = false;
                        _smart = _Smart.none;
                      }),
                      trailing: IconButton(
                        icon: Icon(Icons.more_horiz_rounded,
                            color: scheme.onSurfaceVariant),
                        tooltip: 'Manage group',
                        onPressed: () {
                          Navigator.pop(ctx);
                          _manageGroup(context, g);
                        },
                      ),
                    ),
                  ListTile(
                    dense: true,
                    leading: Icon(Icons.create_new_folder_rounded,
                        color: accentInk(scheme)),
                    title: Text('New group…',
                        style: TextStyle(color: accentInk(scheme))),
                    onTap: () {
                      Navigator.pop(ctx);
                      _promptCreateGroup(context);
                    },
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: scheme.outlineVariant.withAlpha(70)),
            _optionTile(scheme, Icons.play_arrow_rounded, 'Play $scopeWord', () {
              Navigator.pop(ctx);
              if (displayedPaths.isNotEmpty) {
                widget.onPlayScope(displayedPaths, 0, false);
              }
            }),
              _optionTile(scheme, Icons.shuffle_rounded, 'Shuffle $scopeWord',
                  () {
                Navigator.pop(ctx);
                if (displayedPaths.isNotEmpty) {
                  widget.onPlayScope(displayedPaths, 0, true);
                }
              }),
              const SizedBox(height: 6),
            ],
          ),
        ),
      ),
    );
  }

  // Song rows taking shape (cover + title + artist), with what's happening.
  Widget _loadingView(ColorScheme scheme) => SingleChildScrollView(
        physics: const NeverScrollableScrollPhysics(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Text('Scanning your music…',
                  style:
                      TextStyle(color: scheme.onSurfaceVariant, fontSize: 13)),
            ),
            const SkeletonList(rows: 8, avatar: 44, square: true),
          ],
        ),
      );

  Widget _emptyView(ColorScheme scheme) {
    String msg;
    if (_smart == _Smart.recent) {
      msg = 'Nothing played yet';
    } else if (_smart == _Smart.most) {
      msg = 'No play history yet';
    } else if (_smart == _Smart.ours) {
      msg = 'Songs you listen to together will gather here 💞';
    } else if (_smart == _Smart.rediscover) {
      msg = 'No forgotten favourites — you keep them all close 🎶';
    } else if (_activeGroup != null) {
      msg = 'No songs in "$_activeGroup" yet';
    } else if (_favOnly) {
      msg = 'No favourites yet';
    } else {
      msg = 'No tracks match';
    }
    return Center(
      child: Text(msg, style: TextStyle(color: scheme.onSurfaceVariant)),
    );
  }

  // ── Track row ─────────────────────────────────────────────────────────────

  Widget _row(ColorScheme scheme, List<MapEntry<int, String>> displayed,
      List<String> displayedPaths, int i) {
    final entry = displayed[i];
    final realIdx = entry.key;
    final path = entry.value;
    final isNow = realIdx == widget.currentIndex;
    final isFav = widget.favorites.contains(path);
    final isSel = _selected.contains(path);
    final isFresh = widget.fresh.contains(path);

    Widget buildRow() {
      final tile = ListTile(
        key: ValueKey('tile_$i'),
        // Just found by a scan: a soft tint that pulses when revealed.
        tileColor: isFresh
            ? const Color(0xFF2EC4B6)
                .withAlpha(22 + (80 * _freshCtrl.value).round())
            : null,
        dense: true,
        visualDensity: const VisualDensity(vertical: -3),
        minVerticalPadding: 0,
        // Every row the same height, artist line or not — a one-line song
        // (no artist) used to be shorter, so rows bunched up unevenly.
        // The title centres in the same slot instead.
        minTileHeight: 54,
        horizontalTitleGap: 10,
        selected: isNow || isSel,
        selectedTileColor: isSel
            ? scheme.primary.withAlpha(40)
            : scheme.primary.withAlpha(
                isNow ? 22 + (70 * _pulseCtrl.value).round() : 22),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md)),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
        leading: _selecting
            ? Icon(
                isSel
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                color: isSel ? scheme.primary : scheme.onSurfaceVariant,
              )
            : _leadingArt(path, isNow, scheme),
        title: Text(
          _effTitle(path),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: isNow ? FontWeight.bold : FontWeight.w500,
            color: isNow ? scheme.primary : null,
          ),
        ),
        subtitle: TrackMemory.instance.isBroken(path)
            ? Text('Can’t play this file',
                maxLines: 1,
                style: TextStyle(fontSize: 11, color: scheme.error))
            : _effArtist(path).isEmpty
            ? null
            : Text(_effArtist(path),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
        trailing: _selecting
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isFresh)
                    Container(
                      margin: const EdgeInsets.only(right: 4),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      // Same teal NEW mark as "Your week in music".
                      decoration: BoxDecoration(
                        color: const Color(0xFF2EC4B6).withAlpha(36),
                        borderRadius: BorderRadius.circular(Radii.sm),
                      ),
                      child: const Text('NEW',
                          style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 0.4,
                              color: Color(0xFF2EC4B6))),
                    ),
                  if (isFav)
                    const Padding(
                      padding: EdgeInsets.only(right: 2),
                      child: Icon(Icons.favorite,
                          size: 14, color: Colors.pinkAccent),
                    ),
                  IconButton(
                    icon: Icon(Icons.more_vert,
                        size: 20, color: scheme.onSurfaceVariant),
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Options',
                    onPressed: () =>
                        _showTrackOptions(context, path, realIdx, isFav),
                  ),
                ],
              ),
        onTap: () {
          if (_selecting) {
            _toggleSelect(path);
          } else {
            // Play within the CURRENT view so auto-advance respects the filter.
            widget.onPlayScope(displayedPaths, i, false);
          }
        },
        onLongPress: () {
          if (!_selecting) _enterSelect(path);
        },
      );

      // Removal is an explicit action (row ⋮ → Remove, with a confirm dialog),
      // never a swipe — swiping accidentally deleted tracks and clashed with the
      // drawer's swipe-to-close.
      return tile;
    }

    if (isFresh && !isNow) {
      return AnimatedBuilder(
        animation: _freshCtrl,
        builder: (_, _) => buildRow(),
      );
    }
    if (!isNow) return buildRow();
    return KeyedSubtree(
      key: _nowKey,
      child: NowGlow(
        controller: _nowGlow,
        child: AnimatedBuilder(
          animation: Listenable.merge([_pulseCtrl, _freshCtrl]),
          builder: (_, _) => buildRow(),
        ),
      ),
    );
  }

  // ── Inline transport strip ────────────────────────────────────────────────

  /// Path of the track currently playing, or null if the index is out of range.
  String? _curPath() {
    final i = widget.currentIndex;
    if (i >= 0 && i < widget.playlist.length) return widget.playlist[i];
    return null;
  }

  Widget _transportStrip(ColorScheme scheme) {
    final a = scheme.primary;
    final isDark = scheme.brightness == Brightness.dark;
    final path = _curPath();
    final fav = path != null && widget.favorites.contains(path);
    final artist = (widget.currentArtist ?? '').trim();
    final next = (widget.nextTitle ?? '').trim();
    final sub = [
      if (artist.isNotEmpty && artist != '<unknown>') artist,
      if (next.isNotEmpty) 'Next: $next',
    ].join('  ·  ');
    // The playlist card's own footer (connected, edge to edge — it's how
    // you control the music while the list is open): softly theme-tinted,
    // waveform seek, spinning cover, title + artist + up next, share, the
    // animated play key. Swipe it sideways to skip.
    return LayoutBuilder(builder: (context, cons) {
      // Narrow card: the heart moves into the ⋮ menu so the title keeps room.
      final roomy = cons.maxWidth >= 460;
      return GestureDetector(
        onHorizontalDragEnd: (d) {
          final v = d.primaryVelocity ?? 0;
          if (v < -250) widget.onNext();
          if (v > 250) widget.onPrev();
        },
        child: Container(
              padding: const EdgeInsets.fromLTRB(10, 6, 6, 8),
              decoration: BoxDecoration(
                border: Border(
                    top: BorderSide(color: a.withValues(alpha: 0.22))),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Color.alphaBlend(a.withValues(alpha: isDark ? 0.14 : 0.08),
                        scheme.surfaceContainerHigh),
                    Color.alphaBlend(a.withValues(alpha: isDark ? 0.05 : 0.03),
                        scheme.surfaceContainerHigh),
                  ],
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Waveform seek (same as the music card) + times.
                  ValueListenableBuilder<PlayClock>(
                    valueListenable: playClockNotifier,
                    builder: (_, clock, _) {
                      final total = clock.duration.inMilliseconds;
                      final pos = clock.position.inMilliseconds;
                      final frac =
                          total > 0 ? (pos / total).clamp(0.0, 1.0) : 0.0;
                      final timeStyle = TextStyle(
                          fontSize: 10.5,
                          color: scheme.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()]);
                      return Row(children: [
                        Text(_fmtTime(clock.position), style: timeStyle),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: WaveformSeekBar(
                              fraction: frac.toDouble(),
                              accent: a,
                              inactive: a.withAlpha(48),
                              enabled: total > 0,
                              seed: widget.currentTitle.hashCode ^
                                  widget.currentIndex,
                              onSeek: widget.onSeekFraction,
                              labelFor: (f) => _fmtTime(Duration(
                                  milliseconds: (f * total).round())),
                            ),
                          ),
                        ),
                        Text(_fmtTime(clock.duration), style: timeStyle),
                        const SizedBox(width: 4),
                      ]);
                    },
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      // Spinning cover + title: tap to open Now Playing.
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(Radii.lg),
                          onTap: widget.onOpenNowPlaying,
                          child: Row(children: [
                            if (path != null) ...[
                              StreamBuilder<PlayerState>(
                                stream: widget.player.playerStateStream,
                                builder: (_, snap) {
                                  final st = snap.data;
                                  final on = st != null &&
                                      st.playing &&
                                      st.processingState !=
                                          ProcessingState.completed;
                                  return SpinArt(
                                    spinning: on,
                                    child: ClipOval(
                                        child: _miniArt(path, scheme)),
                                  );
                                },
                              ),
                              const SizedBox(width: 10),
                            ],
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  MarqueeText(
                                    text: widget.currentTitle,
                                    height: 18,
                                    style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        color: scheme.onSurface),
                                  ),
                                  if (sub.isNotEmpty)
                                    Text(sub,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontSize: 11,
                                            color: scheme.onSurfaceVariant)),
                                ],
                              ),
                            ),
                          ]),
                        ),
                      ),
                      if (path != null && roomy)
                        IconButton(
                          icon: AnimatedSwitcher(
                            duration: Motion.standard,
                            transitionBuilder: (c, an) =>
                                ScaleTransition(scale: an, child: c),
                            child: Icon(
                              fav
                                  ? Icons.favorite_rounded
                                  : Icons.favorite_border_rounded,
                              key: ValueKey(fav),
                              color: fav ? Colors.pinkAccent : scheme.onSurfaceVariant,
                            ),
                          ),
                          visualDensity: VisualDensity.compact,
                          tooltip: fav ? 'Unlike' : 'Like',
                          onPressed: () => widget.onFavorite(path),
                        ),
                      // Share stays one tap away, as before.
                      if (path != null)
                        IconButton(
                          icon: Icon(Icons.share_rounded, color: a),
                          visualDensity: VisualDensity.compact,
                          tooltip: 'Share this song',
                          onPressed: () => widget.onShare(path),
                        ),
                      IconButton(
                        icon: Icon(Icons.skip_previous_rounded,
                            color: scheme.onSurface),
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Previous',
                        onPressed: widget.onPrev,
                      ),
                      StreamBuilder<PlayerState>(
                        stream: widget.player.playerStateStream,
                        builder: (_, snap) {
                          final st = snap.data;
                          final playing = st != null &&
                              st.playing &&
                              st.processingState != ProcessingState.completed;
                          final buffering = st != null &&
                              (st.processingState == ProcessingState.loading ||
                                  st.processingState ==
                                      ProcessingState.buffering);
                          // Same key as the music card and Now Playing.
                          return PlayKey(
                            playing: playing,
                            buffering: buffering,
                            accent: a,
                            onTap: widget.onTogglePlay,
                            diameter: 38,
                          );
                        },
                      ),
                      IconButton(
                        icon: Icon(Icons.skip_next_rounded,
                            color: scheme.onSurface),
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Next',
                        onPressed: widget.onNext,
                      ),
                      // More: find the playing song (+ like, on a narrow card).
                      // Aluta's genie menu (same as every other ⋮): it opens
                      // from the button, stays inside the window on any
                      // screen and never sits on top of the controls.
                      GeniePopupMenuButton<String>(
                        tooltip: 'More',
                        // A small accent dot while a play mode is on, so
                        // shuffle / repeat / A-B are never a hidden surprise.
                        icon: Builder(builder: (_) {
                          final m = widget.playModes?.call();
                          final on = m != null &&
                              (m.shuffle ||
                                  m.shuffleResting ||
                                  m.repeat != 'off' ||
                                  m.ab > 0);
                          return Badge(
                            isLabelVisible: on,
                            smallSize: 6,
                            backgroundColor: a,
                            child: Icon(Icons.more_vert_rounded,
                                size: 20, color: scheme.onSurfaceVariant),
                          );
                        }),
                        padding: EdgeInsets.zero,
                        onSelected: (v) {
                          if (v == 'shuffle') widget.onShuffle?.call();
                          if (v == 'repeat') widget.onRepeat?.call();
                          if (v == 'ab') widget.onAB?.call();
                          if (v == 'find') _locateNow();
                          if (v == 'status' && path != null) {
                            _shareAsStatus(path);
                          }
                          if (v == 'like' && path != null) {
                            widget.onFavorite(path);
                          }
                        },
                        itemBuilder: (_) {
                          final m = widget.playModes?.call();
                          return [
                          // How it plays: the three modes of Now Playing,
                          // each row saying what it is now (tap = next).
                          if (m != null) ...[
                            PopupMenuItem<String>(
                              value: 'shuffle',
                              child: _miniMenuRow(
                                  m.shuffle
                                      ? Icons.shuffle_on_rounded
                                      : Icons.shuffle_rounded,
                                  m.shuffle
                                      ? 'Shuffle · on'
                                      : m.shuffleResting
                                          ? 'Shuffle · resting (Repeat one)'
                                          : 'Shuffle · off',
                                  scheme),
                            ),
                            PopupMenuItem<String>(
                              value: 'repeat',
                              child: _miniMenuRow(
                                  m.repeat == 'one'
                                      ? Icons.repeat_one_on_rounded
                                      : m.repeat == 'all'
                                          ? Icons.repeat_on_rounded
                                          : Icons.repeat_rounded,
                                  m.repeat == 'one'
                                      ? 'Repeat · one'
                                      : m.repeat == 'all'
                                          ? 'Repeat · all'
                                          : 'Repeat · off',
                                  scheme),
                            ),
                            // A-B isn't shared in a live session.
                            if (!m.live && path != null)
                              PopupMenuItem<String>(
                                value: 'ab',
                                // Same words + times as Now Playing's A-B key.
                                child: _miniMenuRow(
                                    Icons.linear_scale_rounded,
                                    m.ab == 0
                                        ? 'Repeat a part (A-B) · set A'
                                        : m.ab == 1
                                            ? '${m.abText} · set B here'
                                            : '${m.abText} · stop',
                                    scheme),
                              ),
                            const PopupMenuDivider(),
                          ],
                          PopupMenuItem<String>(
                            value: 'find',
                            child: _miniMenuRow(Icons.my_location_rounded,
                                'Find playing song', scheme),
                          ),
                          if (path != null)
                            PopupMenuItem<String>(
                              value: 'status',
                              child: _miniMenuRow(Icons.amp_stories_rounded,
                                  'Share as status', scheme),
                            ),
                          if (path != null && !roomy)
                            PopupMenuItem<String>(
                              value: 'like',
                              child: _miniMenuRow(
                                  fav
                                      ? Icons.favorite_rounded
                                      : Icons.favorite_border_rounded,
                                  fav ? 'Unlike' : 'Like',
                                  scheme),
                            ),
                          ];
                        },
                      ),
                    ],
                  ),
                ],
              ),
        ),
      );
    });
  }
}

/// One row of the mini player's ⋮ menu: accent icon in a soft round chip +
/// a one-line label that never wraps (scales down a touch when tight).
Widget _miniMenuRow(IconData icon, String label, ColorScheme scheme) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 30,
          height: 30,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.14),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: 17, color: accentInk(scheme)),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Text(label,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 14.5, fontWeight: FontWeight.w600)),
        ),
      ],
    );

/// The mini player's cover, turning slowly like a little record while music
/// plays (and easing to a stop on pause).
class SpinArt extends StatefulWidget {
  const SpinArt({super.key, required this.spinning, required this.child});
  final bool spinning;
  final Widget child;
  @override
  State<SpinArt> createState() => _SpinArtState();
}

class _SpinArtState extends State<SpinArt>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(seconds: 9));

  @override
  void initState() {
    super.initState();
    if (widget.spinning) _c.repeat();
  }

  @override
  void didUpdateWidget(covariant SpinArt old) {
    super.didUpdateWidget(old);
    if (widget.spinning && !_c.isAnimating) _c.repeat();
    if (!widget.spinning && _c.isAnimating) _c.stop();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      RotationTransition(turns: _c, child: widget.child);
}
