part of '../music_controls.dart';

// Split out of music_controls.dart (pure code movement, no behaviour change):
// helper methods of _MusicControlsState that don't call setState, moved into a
// private extension. A library `part`, so it shares the page's imports
// and reaches every private field and method.

extension _MusicControlsHelpers2 on _MusicControlsState {
  // Derive a usable accent from the current track's embedded artwork (mobile
  // only — desktop/web have no MediaStore art, so it stays on the theme colour).
  Future<void> _resolveArtAccent(int id) async {
    // (The file's cover needs the music permission on: without it
    // on_audio_query would ask itself, and its request crashes the app.)
    if (!_isMobile || !mediaArtAllowed.value) return;
    final path = (_currentIndex >= 0 && _currentIndex < _playlist.length)
        ? _playlist[_currentIndex]
        : null;
    if (_artAccentForId == id &&
        _artAccentVN.value != null &&
        (path == null || (audioHandler?.hasArt(path) ?? true))) {
      return;
    }
    try {
      final bytes = await _audioQuery.queryArtwork(
        id,
        ArtworkType.AUDIO,
        format: ArtworkFormat.JPEG,
        size: 512,
      );
      if (bytes == null || bytes.isEmpty) return;
      // The file has a cover → the notification, lock screen and car show
      // it too (saved as a small image file the system can always read).
      final h = audioHandler;
      if (path != null && h != null) {
        unawaited(h.setArtBytes(path, id, bytes));
      }
      // Each cover's colour is worked out once (the work runs on the
      // drawing thread): a song played again takes it from memory.
      final memoKey = 'file:$id';
      var picked = _coverColourMemo[memoKey];
      if (picked == null) {
        final palette = await PaletteGenerator.fromImageProvider(
          MemoryImage(bytes),
          size: const Size(64, 64),
          maximumColorCount: 8,
        );
        picked = palette.vibrantColor?.color ??
            palette.lightVibrantColor?.color ??
            palette.dominantColor?.color;
        if (picked == null) return;
        _rememberCoverColour(memoKey, picked);
      }
      final accent = _makeUsableAccent(picked);
      if (!mounted) return;
      _artAccentForId = id;
      _coverAccent = accent; // the file's own cover wins over an online one
      _applyCoverAccent();
    } catch (_) {}
  }

  /// No cover in the file (or not a phone) → the cover Aluta found online
  /// for this song gives Now Playing its colour too. Waits for the lookup if
  /// it hasn't landed yet; never overrides the file's own cover.
  Future<void> _resolveOnlineAccent(String path) async {
    if (_coverWait != null) {
      CoverArt.instance.version.removeListener(_coverWait!);
      _coverWait = null;
    }
    bool stillCurrent() =>
        mounted &&
        _currentIndex >= 0 &&
        _currentIndex < _playlist.length &&
        _playlist[_currentIndex] == path;
    // Give the file's own cover a moment to be read first (phones).
    await Future<void>.delayed(const Duration(milliseconds: 700));
    if (!stillCurrent() || _coverAccent != null) return;
    final ta = _effTA(path);
    final url =
        CoverArt.instance.urlFor(path, title: ta.$1, artist: ta.$2);
    if (url == null) {
      // Not looked up yet → try again once it lands (one listener at a time).
      void again() {
        CoverArt.instance.version.removeListener(again);
        if (_coverWait == again) _coverWait = null;
        if (stillCurrent() && _coverAccent == null) {
          final u = CoverArt.instance
              .urlFor(path, title: ta.$1, artist: ta.$2);
          if (u != null) unawaited(_accentFromUrl(path, u));
        }
      }
      _coverWait = again;
      CoverArt.instance.version.addListener(again);
      return;
    }
    await _accentFromUrl(path, url);
  }

  Future<void> _accentFromUrl(String path, String url) async {
    // The lock screen / notification shows the online cover too.
    audioHandler?.setArt(path, Uri.parse(url));
    try {
      final memoKey = 'url:$url';
      var picked = _coverColourMemo[memoKey];
      if (picked == null) {
        final palette = await PaletteGenerator.fromImageProvider(
          CachedNetworkImageProvider(url, maxWidth: 96),
          size: const Size(64, 64),
          maximumColorCount: 8,
        );
        picked = palette.vibrantColor?.color ??
            palette.lightVibrantColor?.color ??
            palette.dominantColor?.color;
        if (picked != null) _rememberCoverColour(memoKey, picked);
      }
      if (picked == null || !mounted) return;
      if (_currentIndex < 0 ||
          _currentIndex >= _playlist.length ||
          _playlist[_currentIndex] != path ||
          _coverAccent != null) {
        return;
      }
      _coverAccent = _makeUsableAccent(picked);
      _applyCoverAccent();
    } catch (_) {}
  }

  // Nudge an extracted artwork colour into a usable accent: enough saturation to
  // read as a colour, and a mid lightness so it works on light AND dark.
  Color _makeUsableAccent(Color c) {
    final hsl = HSLColor.fromColor(c);
    var sat = hsl.saturation;
    if (sat < 0.38) sat = 0.52;
    final lig = hsl.lightness.clamp(0.42, 0.60);
    return hsl.withSaturation(sat).withLightness(lig).toColor();
  }

  // ── In-page queue mutations (drag-reorder / remove / play-next) ──────────────
  // A manual reorder makes the list order authoritative, so we clear any active
  // scope and keep _currentIndex pinned to whatever is actually playing.
  // Jump the queue list so the currently-playing track is in view (a little
  // context above it) instead of resting at the top. Row heights vary slightly,
  // so this estimates — close enough to land the highlighted track on screen.
  void _scrollQueueToCurrent([int tries = 0, bool glow = false]) {
    if (_currentIndex < 0) return;
    final attached =
        _queueScrollCtrl.hasClients && _queueScrollCtrl.positions.isNotEmpty;
    // Wait until the panel has finished revealing (its viewport is full height)
    // AND the list is attached — otherwise we'd centre against a half-open
    // viewport and land off. The reveal runs on _queueCtrl (0 -> 1).
    final ready = attached && _queueCtrl.value >= 0.995;
    if (!ready && tries < 28) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _scrollQueueToCurrent(tries + 1, glow));
      return;
    }
    if (!attached) return;
    // The one ⌖ routine every song list shares (widgets/now_glow.dart).
    locatePlayingRow(
      controller: _queueScrollCtrl,
      rowKey: _nowQueueRowKey,
      index: _currentIndex,
      count: _playlist.length,
      glow: glow ? _queueGlow : null,
    );
  }

  Widget _fsUtil(ColorScheme scheme, IconData icon, String label,
      VoidCallback onTap,
      {bool active = false, required Color accent, String? badge}) {
    final isDark = scheme.brightness == Brightness.dark;
    final c = active ? accent : scheme.onSurfaceVariant;
    return Tactile(child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 46,
            height: 46,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: active
                  ? accent.withValues(alpha: 0.14)
                  : scheme.surfaceContainerHighest
                      .withValues(alpha: isDark ? 0.5 : 0.7),
              border: Border.all(
                color: active
                    ? accent.withValues(alpha: 0.55)
                    : scheme.outlineVariant.withValues(alpha: 0.5),
              ),
            ),
            child: Icon(icon, size: 21, color: c),
          ),
          const SizedBox(height: 6),
          // Live value (speed / sleep minutes) as a small gradient pill in
          // place of the label — only while it's set, so the row stays calm.
          if (badge != null)
            AnimatedSwitcher(
              duration: Motion.quick,
              child: Container(
                key: ValueKey(badge),
                padding:
                    const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(Radii.md),
                  gradient: LinearGradient(colors: [
                    Color.lerp(accent, Colors.white, 0.15)!,
                    Color.lerp(accent, Colors.black, 0.15)!,
                  ]),
                  boxShadow: [
                    BoxShadow(
                        color: accent.withValues(alpha: 0.35),
                        blurRadius: Depth.sm,
                        offset: const Offset(0, 2)),
                  ],
                ),
                child: Text(badge,
                    style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: Colors.white)),
              ),
            )
          else
          SizedBox(
            width: 62,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11,
                color: c,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    ));
  }

  /// Now Playing's speed picker — the same card as the music page (presets +
  /// fine slider). It genies out of the tapped button like the Sleep timer
  /// (and every other popup), so the two pickers feel like one family.
  Future<void> _showSpeedSheet(BuildContext ctx) {
    return showGeniePopup<void>(
      ctx,
      barrierColor: Colors.black.withAlpha(120),
      builder: (bctx) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        // The panel draws its own card — no theme border around it.
        shape: const RoundedRectangleBorder(),
        child: _SpeedPanel(
          width: (MediaQuery.sizeOf(bctx).width - 48).clamp(260.0, 340.0),
          currentSpeed: _speed,
          onSelect: (sp) {
            _setSpeed(sp);
            Navigator.of(bctx).pop();
          },
          onChanged: _setSpeed,
          onClose: () => Navigator.of(bctx).pop(),
        ),
      ),
    );
  }

  /// Set the player source (content URI on mobile, path elsewhere) and start
  /// playback. Returns null on success, or an error string on failure ('format'
  /// for an unreadable/unsupported source, else the engine's message).
  Future<String?> _openSource(String path, {bool autoplay = true}) async {
    try {
      // A file that was moved or deleted since it was saved to the playlist
      // makes the native engine sit in "loading" forever instead of throwing.
      // Check the file is actually there first (fast-fail -> 'missing' so the
      // caller can prune + recover), and cap the load with a timeout as a
      // last-resort guard against any other stuck open.
      const loadTimeout = Duration(seconds: 15);
      if (_isMobile) {
        if (!_uriMapBuilt || !_uriByPath.containsKey(path)) {
          await _ensureUriMap();
        }
        final uri = _uriByPath[path];
        if (uri != null && uri.isNotEmpty) {
          await _player.setUrl(uri).timeout(loadTimeout);
        } else {
          if (!await _fileExists(path)) return 'missing';
          await _player.setFilePath(path).timeout(loadTimeout);
        }
      } else {
        if (!await _fileExists(path)) return 'missing';
        await _player.setFilePath(path).timeout(loadTimeout);
      }
      _appliedVol = -1; // new source: re-apply the faded level
      _edgeFade = 0.2;
      _applyVolume();
      await _player.setSpeed(_speed);
      // play() completes at track END on Android — never await it.
      if (autoplay) unawaited(_player.play());
      return null;
    } on TimeoutException catch (_) {
      // Treat a stuck open as unplayable so the UI recovers instead of
      // spinning; _pruneIfMissing decides whether the file is actually gone.
      // Stop the engine too, or it stays "loading" (spinner) forever.
      await _settleIdle();
      return 'missing';
    } on PlayerException catch (e) {
      await _settleIdle();
      return e.message ?? 'format';
    } catch (_) {
      await _settleIdle();
      return 'format';
    }
  }

  /// After a failed open: drop to a clean idle state so nothing spins.
  Future<void> _settleIdle() async {
    try {
      await _player.stop();
    } catch (_) {}
  }

  /// Whether [path] still exists on disk. Web has no real files, so assume yes.
  Future<bool> _fileExists(String path) async {
    if (kIsWeb) return true;
    try {
      return await File(path).exists();
    } catch (_) {
      return false;
    }
  }

  /// Mirror the current playlist to the global notifier so other features
  /// (e.g. starting a live session from loaded songs) can read it.
  void _publishPlaylist() {
    playlistNotifier.value = List<String>.unmodifiable(_playlist);
    _savePlaylist();
    unawaited(_learnSongNames());
  }

  /// Teach SongNames who the artists are (your edits + the files' own tags +
  /// names that recur across files), so "A - B" names split the right way
  /// round and a hidden "Title_Artist" is found.
  Future<void> _learnSongNames() async {
    final artists = <String?>[...metadataStore.artists];
    if (_isMobile) {
      try {
        final songs = await SongLibrary.songs();
        artists.addAll(songs.map((s) => s.artist));
        // Their media-library ids too: every place that shows a song's
        // picture (Up next, the disc) finds the cover inside the file.
        for (final s in songs) {
          final dynamic id = s.id;
          if (id is int && id > 0 && s.data.isNotEmpty) SongArt.ids[s.data] = id;
        }
      } catch (_) {}
    }
    SongNames.instance.learn(_playlist, artists: artists);
    if (mounted) setState(() {});
  }

  // Persist the loaded playlist so it survives a full app restart (no re-scan).
  Future<void> _savePlaylist() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setStringList('music_playlist', _playlist);
    } catch (_) {}
  }

  /// Nudge the playback position by [seconds] (negative rewinds), clamped
  /// to the current track's bounds.
  void _seekBy(int seconds) {
    final dur = _player.duration ?? Duration.zero;
    var target = _player.position + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    if (dur > Duration.zero && target > dur) target = dur;
    _player.seek(target);
  }

  // ── Overlays ───────────────────────────────────────────────────────────────

  void _openPlaylist() {
    if (_playlist.isEmpty) {
      _snack('No tracks — add music first');
      return;
    }
    _openPlaylistDrawer();
  }

  // Restart the idle countdown whenever the user touches the control.
  void _armVolumeHide() {
    _volumeHideTimer?.cancel();
    // Still under the pointer (desktop) → it waits until the pointer leaves.
    if (_overVolume) return;
    _volumeHideTimer =
        Timer(const Duration(milliseconds: 1500), _closeVolume);
  }

  // ── Helpers ────────────────────────────────────────────────────────────────

  String _nameFromPath(String path) {
    final sep = Platform.pathSeparator;
    final name = path.contains(sep)
        ? path.substring(path.lastIndexOf(sep) + 1)
        : path.contains('/')
            ? path.substring(path.lastIndexOf('/') + 1)
            : path;
    final dot = name.lastIndexOf('.');
    final base = dot > 0 ? name.substring(0, dot) : name;
    // The title part of a smartly read name ("Sean Paul - We Be Burning" →
    // "We Be Burning"; the artist line gets "Sean Paul").
    final t = SongNames.instance.parseName(base).title;
    return t.isEmpty ? _cleanTrackName(base) : t;
  }

  String _fmt(Duration d) {
    final m = NumberFormat('00').format(d.inMinutes.remainder(60));
    final s = NumberFormat('00').format(d.inSeconds.remainder(60));
    return '$m:$s';
  }

  String _fmtSleep(Duration d) {
    if (d.inSeconds < 60) return '${d.inSeconds}s';
    return '${d.inMinutes}m ${d.inSeconds.remainder(60)}s';
  }

  void _snack(String msg, {bool isError = false}) {
    if (!mounted) return;
    showToast(context, msg,
        type: isError ? ToastType.error : ToastType.info);
  }

  Widget _buildMain(
      BuildContext context, ColorScheme scheme, bool isDark) {
    final accent = scheme.primary;
    final onSurface = scheme.onSurface;

    // When a live session is active the panel becomes its console: it shows
    // and drives the LIVE track instead of the local library.
    final live = _liveActive;
    final lc = _live;
    // Really playing = the player says so AND a song is actually loaded
    // (not idle, not finished, not a hung load) — so the disc, orbit ring
    // and equalizer never animate over silence.
    final isPlaying = live
        ? (lc?.player.playing ?? false)
        : (_player.playing &&
            _player.processingState != ProcessingState.completed &&
            !_nothingLoaded);
    final hasTrack = _currentIndex >= 0 && _playlist.isNotEmpty; // local
    final controlsOn = live || hasTrack;
    final duration = live
        ? (lc?.player.duration ?? Duration.zero)
        : (_player.duration ?? Duration.zero);
    final buffering = live
        ? (lc?.player.processingState == ProcessingState.buffering ||
            lc?.player.processingState == ProcessingState.loading)
        : _loadingNow;
    final sliderMax = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;
    final isFav =
        hasTrack && _favorites.contains(_playlist[_currentIndex]);
    final displayTitle =
        live ? _liveTitle() : (hasTrack ? _trackName : 'No track loaded');
    final displayArtist = live
        ? 'Live · ${_isLiveHost ? 'streaming to' : 'with'} ${activeLiveSession?.peerName ?? ''}'
        : _artistName;

    return LayoutBuilder(builder: (context, box) {
      final isNarrow = box.maxWidth < 220;

      // Room for everything → the controls live together in one glossy
      // card pinned to the bottom; a short panel keeps scrolling instead.
      final tall = box.maxHeight >= 480;
      final controlsBody = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
            // ── Position bar — accent colour, taller thumb ────────────
            // Only this row follows the playing position (_posTick).
            ValueListenableBuilder<int>(
              valueListenable: _posTick,
              builder: (_, _, _) {
            final position = live
                ? (lc?.player.position ?? Duration.zero)
                : _player.position;
            final sliderVal =
                position.inMilliseconds.toDouble().clamp(0.0, sliderMax);
            return Row(
              children: [
                SizedBox(
                  width: 40,
                  child: Text(_fmt(position),
                      textAlign: TextAlign.left,
                      maxLines: 1,
                      style: TextStyle(
                          color: onSurface.withAlpha(150),
                          fontSize: 11,
                          // Same-width digits: the clock ticking no longer
                          // nudges the waveform sideways every second.
                          fontFeatures: const [FontFeature.tabularFigures()])),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    // A waveform that IS the seek control: drag/tap to scrub,
                    // bars fill with the accent up to the play head, with a
                    // time bubble following the finger.
                    child: WaveformSeekBar(
                      fraction: sliderMax > 0 ? sliderVal / sliderMax : 0.0,
                      accent: accent,
                      inactive: accent.withAlpha(48),
                      enabled: controlsOn,
                      seed: _trackName.hashCode ^ _currentIndex,
                      onSeek: (f) => _transportSeek(
                          Duration(milliseconds: (f * sliderMax).round())),
                      labelFor: (f) =>
                          _fmt(Duration(milliseconds: (f * sliderMax).round())),
                      markA: _abFrac(_abA, sliderMax.toDouble()),
                      markB: _abFrac(_abB, sliderMax.toDouble()),
                    ),
                  ),
                ),
                SizedBox(
                  width: 40,
                  child: Text(_fmt(duration),
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      style: TextStyle(
                          color: onSurface.withAlpha(150),
                          fontSize: 11,
                          // Same-width digits: the clock ticking no longer
                          // nudges the waveform sideways every second.
                          fontFeatures: const [FontFeature.tabularFigures()])),
                ),
              ],
            );
              },
            ),

            const SizedBox(height: 12),

            // ── Transport: shuffle · prev · −10 · play · +10 · next · repeat
            // Sunk into a soft groove in the glass; the play button rises
            // out of it, so the buttons look fused into the surface.
            _controlsGroove(
              scheme,
              accent,
              FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // Same accent as Repeat (one family of mode keys).
                  _CtrlChip(
                    icon: Icons.shuffle_rounded,
                    active: _effShuffle,
                    resting: _shuffleResting,
                    activeColor: accent,
                    onTap: _toggleShuffle,
                    tooltip: _liveActive
                        ? 'Shuffle · session'
                        : _shuffleResting
                            ? 'Shuffle · resting while Repeat One plays — tap to resume'
                            : 'Shuffle',
                  ),
                  const SizedBox(width: 14),
                  _CtrlBtn(
                    icon: Icons.skip_previous_rounded,
                    size: 32,
                    color: controlsOn ? onSurface : onSurface.withAlpha(40),
                    onTap: controlsOn ? _transportPrev : null,
                    tooltip: 'Previous',
                  ),
                  const SizedBox(width: 8),
                  _CtrlBtn(
                    icon: Icons.replay_10_rounded,
                    size: 28,
                    color: controlsOn ? onSurface : onSurface.withAlpha(40),
                    onTap: controlsOn ? () => _transportSeekBy(-10) : null,
                    tooltip: 'Back 10s',
                  ),
                  const SizedBox(width: 14),
                  PlayKey(
                    playing: isPlaying,
                    buffering: buffering,
                    accent: accent,
                    onTap: _transportPlayPause,
                  ),
                  const SizedBox(width: 14),
                  _CtrlBtn(
                    icon: Icons.forward_10_rounded,
                    size: 28,
                    color: controlsOn ? onSurface : onSurface.withAlpha(40),
                    onTap: controlsOn ? () => _transportSeekBy(10) : null,
                    tooltip: 'Forward 10s',
                  ),
                  const SizedBox(width: 8),
                  _CtrlBtn(
                    icon: Icons.skip_next_rounded,
                    size: 32,
                    color: controlsOn ? onSurface : onSurface.withAlpha(40),
                    onTap: controlsOn ? _transportNext : null,
                    tooltip: 'Next',
                  ),
                  const SizedBox(width: 14),
                  _CtrlChip(
                    icon: _effRepeatMode == 'one'
                        ? Icons.repeat_one_rounded
                        : Icons.repeat_rounded,
                    active: _effRepeatMode != 'off',
                    activeColor: accent,
                    onTap: _cycleRepeat,
                    tooltip: _effRepeatMode == 'one'
                        ? (_liveActive ? 'Repeat One · session' : 'Repeat One')
                        : _effRepeatMode == 'all'
                            ? (_liveActive ? 'Repeat All · session' : 'Repeat All')
                            : 'Repeat Off',
                  ),
                ],
              ),
            ),
            ),

            const SizedBox(height: 12),
            _lightSeam(accent),
            const SizedBox(height: 12),

            // ── Tools: one compact row (no scrolling) ─────────────────
            // Playlist · Sleep · Equalizer · Lyrics · Identify — icon tiles
            // with tooltips; badges carry the counts. Volume and Speed live
            // on the bottom row, either side of the Now Playing pill.
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _utility(
                  scheme,
                  onSurface,
                  compact: true,
                  // "Add" folded in here: first tap scans the device, later
                  // taps just open the playlist.
                  icon: Icons.queue_music_rounded,
                  label: 'Playlist',
                  color: accent,
                  active: _showPlaylist || _playlist.isNotEmpty,
                  badge: _playlist.isNotEmpty ? '${_playlist.length}' : null,
                  onTap: _openOrScanPlaylist,
                ),
                _utility(
                  scheme,
                  onSurface,
                  compact: true,
                  // Snooze "Zᶻ" glyph — deliberately distinct from the crescent
                  // moon used by the dark-theme toggle in the app header.
                  icon: Icons.snooze_rounded,
                  label: 'Sleep',
                  color: Colors.indigo,
                  active: _sleepRemaining != null,
                  badge: _sleepRemaining != null
                      ? _fmtSleep(_sleepRemaining!)
                      : null,
                  onTap: _showSleepTimerDialog,
                ),
                _utility(
                  scheme,
                  onSurface,
                  compact: true,
                  icon: Icons.graphic_eq_rounded,
                  label: 'Equalizer',
                  color: accent,
                  onTap: _openEqualizer,
                ),
                _utility(
                  scheme,
                  onSurface,
                  compact: true,
                  icon: Icons.lyrics_rounded,
                  label: 'Lyrics',
                  color: accent,
                  onTap: _openLyrics,
                ),
                Tooltip(
                  message: 'Identify song',
                  child: GestureDetector(
                    onTap: () => showSongIdentifier(context),
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: accent.withAlpha(28),
                        shape: BoxShape.circle,
                        border: Border.all(color: accent.withAlpha(120)),
                      ),
                      child: Icon(Icons.hearing_rounded, size: 20, color: accent),
                    ),
                  ),
                ),
              ],
            ),
        ],
      );
      // Base motif — the soft dancing equalizer — is now a raised 3D
      // button: tapping it opens the full Now Playing page, a second way in
      // alongside tapping the spinning disc.
      // Volume (left) · Now Playing pill (centre) · Speed (right):
      // each popup genies in toward the centre.
      final bottomRow = Padding(
            padding: tall
                ? const EdgeInsets.fromLTRB(0, 2, 0, 12)
                : EdgeInsets.fromLTRB(16, 2, 16, isNarrow ? 8 : 14),
            // Two rows: Volume · A-B · Speed on top (nothing gets pushed off
            // the edge any more), the Now Playing pill centred beneath.
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
            // Volume left, Speed right, A-B in the EXACT centre: as its
            // label grows ("A 0:42 · B?" → "0:42–1:05") it widens equally to
            // both sides and never pushes the others.
            Stack(
              alignment: Alignment.center,
              children: [
            Row(
              children: [
                CompositedTransformTarget(
                  link: _volumeLink,
                  // Desktop: hovering the icon slides the volume pill out
                  // (it folds away again once the pointer leaves it).
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    onEnter: (e) {
                      if (e.kind == PointerDeviceKind.mouse && !_showVolume) {
                        _volumeByHover = true;
                        _openVolume();
                      }
                    },
                    child: GestureDetector(
                    onTap: _openVolume,
                    child: AnimatedContainer(
                      duration: Motion.quick,
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        // While the popup is open it sits over this spot, so the
                        // button box/icon fade out — the user sees one icon only.
                        gradient: (_showVolume || _muted)
                            ? null
                            : LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  Color.alphaBlend(
                                    scheme.primary.withAlpha(
                                        scheme.brightness == Brightness.dark
                                            ? 26
                                            : 18),
                                    scheme.surface,
                                  ),
                                  Color.alphaBlend(
                                    scheme.primary.withAlpha(
                                        scheme.brightness == Brightness.dark
                                            ? 46
                                            : 33),
                                    scheme.surfaceContainerHighest,
                                  ),
                                ],
                              ),
                        color: _showVolume
                            ? Colors.transparent
                            : (_muted ? scheme.error.withAlpha(28) : null),
                        borderRadius: BorderRadius.circular(Radii.md),
                        boxShadow: _showVolume
                            ? null
                            : _glassLift(scheme,
                                _muted ? scheme.error : scheme.primary),
                        border: Border.all(
                          color: _showVolume
                              ? Colors.transparent
                              : (_muted
                                  ? scheme.error.withAlpha(90)
                                  : scheme.primary.withAlpha(
                                      scheme.brightness == Brightness.dark
                                          ? 80
                                          : 60)),
                        ),
                      ),
                      child: Icon(
                        _muted || _volume == 0
                            ? Icons.volume_off_rounded
                            : _volume < 0.5
                                ? Icons.volume_down_rounded
                                : Icons.volume_up_rounded,
                        size: 18,
                        color: _showVolume
                            ? Colors.transparent
                            : (_muted
                                ? scheme.error
                                : Color.alphaBlend(
                                    scheme.primary.withAlpha(70),
                                    onSurface.withAlpha(190),
                                  )),
                      ),
                    ),
                  ),
                  ),
                ),
                const Spacer(),
                // Speed button — anchored right so popup scales from here
                GestureDetector(
                  onTap: _toggleSpeedPanel,
                  child: AnimatedContainer(
                    duration: Motion.quick,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 11, vertical: 7),
                    decoration: BoxDecoration(
                      gradient: _showSpeedPanel
                          ? null
                          : LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [
                                Color.alphaBlend(
                                  scheme.primary.withAlpha(
                                      scheme.brightness == Brightness.dark
                                          ? 26
                                          : 18),
                                  scheme.surface,
                                ),
                                Color.alphaBlend(
                                  scheme.primary.withAlpha(
                                      scheme.brightness == Brightness.dark
                                          ? 46
                                          : 33),
                                  scheme.surfaceContainerHighest,
                                ),
                              ],
                            ),
                      color: _showSpeedPanel ? accent.withAlpha(30) : null,
                      borderRadius: BorderRadius.circular(Radii.xl),
                      boxShadow: _glassLift(scheme, scheme.primary,
                          active: _showSpeedPanel),
                      border: Border.all(
                        color: _showSpeedPanel
                            ? accent
                            : scheme.primary.withAlpha(
                                scheme.brightness == Brightness.dark
                                    ? 80
                                    : 60),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.speed_rounded,
                            size: 14,
                            color: _showSpeedPanel
                                ? accent
                                : Color.alphaBlend(
                                    scheme.primary.withAlpha(80),
                                    onSurface.withAlpha(175),
                                  )),
                        const SizedBox(width: 4),
                        Text(
                          _speedLabel(_speed),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: _showSpeedPanel
                                ? accent
                                : Color.alphaBlend(
                                    scheme.primary.withAlpha(80),
                                    onSurface.withAlpha(185),
                                  ),
                          ),
                        ),
                        const SizedBox(width: 3),
                        Icon(
                          _showSpeedPanel
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                          size: 13,
                          color: _showSpeedPanel
                              ? accent
                              : onSurface.withAlpha(120),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
                if (!live) _abChip(scheme, accent),
              ],
            ),
            const SizedBox(height: 10),
            Center(
              child: Tooltip(
                message: 'Open Now Playing',
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: (hasTrack || live) ? _openFullPlayer : null,
                    borderRadius: BorderRadius.circular(Radii.lg),
                    child: AnimatedContainer(
                      duration: Motion.quick,
                      padding: EdgeInsets.symmetric(
                          horizontal: isNarrow ? 14 : 20, vertical: 5),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(Radii.lg),
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: isDark
                              ? [
                                  Color.alphaBlend(
                                      accent.withValues(alpha: 0.12),
                                      scheme.surfaceContainerHighest),
                                  Color.alphaBlend(
                                      accent.withValues(alpha: 0.05),
                                      scheme.surfaceContainerHigh),
                                ]
                              : [
                                  Color.alphaBlend(
                                      accent.withValues(alpha: 0.05),
                                      Colors.white),
                                  Color.alphaBlend(
                                      accent.withValues(alpha: 0.10),
                                      scheme.surface),
                                ],
                        ),
                        border: Border.all(
                            color: accent.withValues(
                                alpha: isDark ? 0.22 : 0.16)),
                        boxShadow: [
                          // Accent lift — glows a touch brighter while playing.
                          BoxShadow(
                            color: accent.withValues(
                                alpha: isPlaying
                                    ? (isDark ? 0.20 : 0.22)
                                    : (isDark ? 0.10 : 0.14)),
                            blurRadius: isPlaying ? 16 : 10,
                            offset: const Offset(0, 5),
                          ),
                          BoxShadow(
                            color: Colors.white
                                .withValues(alpha: isDark ? 0.10 : 0.9),
                            blurRadius: Depth.xs,
                            offset: const Offset(-1.2, -1.8),
                          ),
                          // Tight contact shadow grounds the raised pill.
                          BoxShadow(
                            color: Colors.black
                                .withValues(alpha: isDark ? 0.30 : 0.06),
                            blurRadius: Depth.xs,
                            offset: const Offset(0, 1),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _MiniEqualizer(active: isPlaying, color: accent),
                          const SizedBox(width: 8),
                          Icon(Icons.keyboard_arrow_up_rounded,
                              size: 16,
                              color: accent.withValues(alpha: 0.65)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
              ],
            ),
          );
      Widget discWidget(double side) =>
GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    // Tap the art to open the immersive full-screen player.
                    onTap: (hasTrack || live)
                        ? _openFullPlayer
                        : _openOrScanPlaylist,
                    onDoubleTap: (!live && hasTrack)
                        ? () => _toggleFavorite(_playlist[_currentIndex])
                        : null,
                    // Long-press → the song's quick actions.
                    onLongPress: (!live && hasTrack) ? _recordMenu : null,
                    onHorizontalDragEnd: controlsOn
                        ? (d) {
                            final v = d.primaryVelocity ?? 0;
                            if (v < -120) {
                              _transportNext();
                            } else if (v > 120) {
                              _transportPrev();
                            }
                          }
                        : null,
                    onVerticalDragEnd: (d) {
                      if ((d.primaryVelocity ?? 0) < -200) {
                        _openOrScanPlaylist();
                      }
                    },
                    child: AnimatedBuilder(
                    animation: PlayerStyleController.instance,
                    builder: (context, _) {
                      final mScheme = Theme.of(context).colorScheme;
                      return _DiscOnScreen(
                        onChange: _discSeen,
                        child: PlayerDisc(
                        style: PlayerStyleController.instance
                            .shownFor(together: _togetherNow),
                        side: side,
                        accent: accent,
                        scheme: mScheme,
                        isDark: isDark,
                        spin: _discCtrl,
                        playing: isPlaying,
                        dimmed: PlayerStyleController.instance.orbDimmed,
                        artBuilder: (d, [c]) => _discCenter(d, c),
                        partner: _togetherNow ? _partnerFace : null,
                        caption: _liveActive
                            ? SongArt.splitLabel(_liveTitle()).title
                            : null,
                      ));
                    },
                  ),
                  );
      Widget sideActions() =>
Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      PresenceShareButton(color: accent, size: 20),
                      if (!live && hasTrack) ...[
                        // Clear gap + a padded hit area so the heart and the
                        // broadcast toggle above it are distinct tap targets.
                        const SizedBox(height: 10),
                        BounceTap(
                          onTap: () =>
                              _toggleFavorite(_playlist[_currentIndex]),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 4),
                            child: AnimatedSwitcher(
                              duration: Motion.quick,
                              child: Icon(
                                isFav
                                    ? Icons.favorite
                                    : Icons.favorite_border,
                                key: ValueKey(isFav),
                                color: isFav
                                    ? Colors.pinkAccent
                                    : onSurface.withAlpha(130),
                                size: 24,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  );

      // ── Tall hero (phones and the desktop app): the song card grows to fill the space under
      // the header with a big spinning disc, the title, the live lyric line
      // and what's up next, so there is no empty band above the controls.
      // [h] = the height the song card gets. The optional rows (Dedicate,
      // Up next) are kept only when they fit — decided by the space, never by
      // the song, so nothing jumps between tracks.
      Widget heroCard(double h) {
        // Rows go in priority order as the card gets shorter; the disc
        // shrinks first. The title, the heart (top row) and "How does this
        // song feel?" always stay.
        final showSmartRow = h >= 290;
        final showLyric = h >= 250;
        final showArtist = h >= 215;
        // Same prediction the skip uses (shuffle's pick is made ahead of
        // time), so Up next is always the song that really comes next.
        final nextIdx = (!live && hasTrack && _effRepeatMode != 'one')
            ? _peekNextIndex()
            : null;
        final nextPath = nextIdx == null ? null : _playlist[nextIdx];
        // In Listen Together the session's queue decides what's next.
        final liveNext = live ? _liveNextTitle() : null;
        final upNextOn = nextIdx != null || liveNext != null;
        final nextTitle = liveNext ??
            (nextPath == null
                ? ''
                : metadataStore.title(nextPath, _nameFromPath(nextPath)));
        return Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: isDark
                  ? [accent.withAlpha(38), Colors.white.withAlpha(10)]
                  : [accent.withAlpha(28), accent.withAlpha(8)],
            ),
            borderRadius: BorderRadius.circular(Radii.xl),
            border: Border.all(
              color: isDark ? Colors.white.withAlpha(20) : accent.withAlpha(40),
            ),
          ),
          child: Column(
            children: [
              // The disc takes whatever height is left, kept round; the
              // position · share · like row rides over its top corners.
              Expanded(
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: LayoutBuilder(builder: (c, cc) {
                  // The record takes as much of the card as it can (the
                  // position / share / like row floats over the top corners,
                  // which a round disc never reaches). -20: room for the
                  // loading ring (+18) around the record.
                  final side = (cc.maxWidth * 0.82 < cc.maxHeight - 20
                          ? cc.maxWidth * 0.82
                          : cc.maxHeight - 20)
                      .clamp(40.0, 340.0)
                      .toDouble();
                  // While a song (or the app) is busy, a glowing ring sweeps
                  // around the record instead of a loader over the title.
                  return Center(
                    child: VisibilityDetector(
                      key: const ValueKey('aluta-hero-disc'),
                      // The record no longer stands in for app-busy (only a
                      // real song load sweeps its ring), so the app's own
                      // loader shows as on every other page.
                      onVisibilityChanged: (_) => _setHostingBusy(false),
                      child: SizedBox(
                        width: side + 18,
                        height: side + 18,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            discWidget(side),
                            // Only a song that's REALLY loading sweeps the
                            // ring — not app work (reconnecting etc. has its
                            // own indicator), and never a hung / empty load.
                            _DiscLoadRing(
                              active: buffering,
                              side: side + 18,
                              accent: accent,
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),
                    ),
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: accent.withAlpha(isDark ? 40 : 26),
                      borderRadius: BorderRadius.circular(Radii.xl),
                    ),
                    child: Text(
                      live
                          ? 'LIVE'
                          : (_playlist.isNotEmpty
                              ? '${_currentIndex + 1} / ${_playlist.length}'
                              : 'No songs yet'),
                      style: TextStyle(
                        color: live ? accent : onSurface.withAlpha(170),
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: live ? 1 : 0.2,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  // Partner listening right now → their tiny badge, on the
                  // LEFT beside the place chip (the right corner belongs to
                  // the tonearm's resting spot).
                  const SizedBox(width: 6),
                  _partnerBadge(accent),
                  const Spacer(),
                  PresenceShareButton(color: accent, size: 20),
                  if (!live && hasTrack) BounceTap(
                          onTap: () =>
                              _toggleFavorite(_playlist[_currentIndex]),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 4),
                            child: AnimatedSwitcher(
                              duration: Motion.quick,
                              child: Icon(
                                isFav
                                    ? Icons.favorite
                                    : Icons.favorite_border,
                                key: ValueKey(isFav),
                                color: isFav
                                    ? Colors.pinkAccent
                                    : onSurface.withAlpha(130),
                                size: 24,
                              ),
                            ),
                          ),
                        ),
                ],
              ),
                    ),
                  ],
                ),
              ),
              // Everything under the disc lives in a FIXED-height area: the
              // title / artist / lyric line / Up next can appear, change or
              // vanish inside it without ever resizing the disc (that resize
              // was the shake on Android).
              // Every slot keeps a fixed height and the column hugs them (no
              // stretchy filler), so nothing jumps AND no empty band opens up
              // between Dedicate and the feel strip.
              Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                  SizedBox(
                    height: 24,
                    child: Align(
                      alignment: Alignment.center,
                      child: MarqueeText(
                        text: displayTitle,
                        height: 24,
                        style: TextStyle(
                          color: onSurface,
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                  // Always holds its line (empty until the artist is known), so
                  // the name arriving never nudges anything.
                  if (showArtist) SizedBox(
                      height: 18,
                      child: displayArtist.isEmpty ? null : Align(
                        alignment: Alignment.center,
                        child: MarqueeText(
                          text: displayArtist,
                          height: 18,
                          style: TextStyle(
                            color: live ? accent : onSurface.withAlpha(160),
                            fontWeight: live ? FontWeight.w600 : FontWeight.normal,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                    ),
                  if (showLyric) SizedBox(
                      height: 26,
                      child: _syncedLyricLine(scheme, accent, false)),
                  // ONE smart row: Up next (used every song) — or, when there
                  // is no next song (Repeat One / end of the list), Dedicate
                  // this song ❤. Fixed height, soft crossfade, so the card
                  // never jumps.
                  if (showSmartRow) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      height: 38,
                      child: AnimatedSwitcher(
                        duration: Motion.standard,
                        child: upNextOn
                            ? KeyedSubtree(
                                key: const ValueKey('upnext'),
                                child:
                    BounceTap(
                      onTap: _transportNext,
                      child: Container(
                        height: 34,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: isDark
                              ? Colors.white.withAlpha(10)
                              : Colors.white.withAlpha(150),
                          borderRadius: BorderRadius.circular(Radii.xl),
                          border: Border.all(color: accent.withAlpha(50)),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.queue_music_rounded,
                                size: 16, color: accent),
                            const SizedBox(width: 6),
                            Text('Up next',
                                style: TextStyle(
                                    color: accent,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700)),
                            const SizedBox(width: 8),
                            Expanded(
                              child: MarqueeText(
                                text: nextTitle,
                                height: 16,
                                style: TextStyle(
                                    color: onSurface.withAlpha(190),
                                    fontSize: 12),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(Icons.skip_next_rounded,
                                size: 18, color: onSurface.withAlpha(150)),
                          ],
                        ),
                      ),
                    ),
                              )
                            : (!live && hasTrack && _dedicateTo.isNotEmpty)
                                ? KeyedSubtree(
                                    key: const ValueKey('dedicate'),
                                    child: _dedicateRow(scheme, accent,
                                        padTop: 0),
                                  )
                                : const SizedBox.shrink(
                                    key: ValueKey('none')),
                      ),
                    ),
                  ],
                  if (!live && hasTrack)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: SongFeelStrip(
                          title: _trackName,
                          artist: _artistName,
                          accent: accent,
                          framed: false),
                    ),
                  ],
                ),
            ],
          ),
        );
      }

      final topBlock = Column(
                mainAxisSize: MainAxisSize.min,
                children: [

            // ── Disc + track info card ────────────────────────────────
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                // Subtle brand-tinted wash: a whisper of red in the corner that
                // fades out — modern and "alive" without overpowering the text.
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: isDark
                      ? [
                          accent.withAlpha(38),
                          Colors.white.withAlpha(10),
                        ]
                      : [
                          accent.withAlpha(28),
                          accent.withAlpha(8),
                        ],
                ),
                borderRadius: BorderRadius.circular(Radii.xl),
                border: Border.all(
                  color: isDark
                      ? Colors.white.withAlpha(20)
                      : accent.withAlpha(40),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
              Row(
                children: [
                  // Spinning disc — swipe ←/→ to skip, double-tap to like,
                  // swipe up to open the queue.
                  discWidget(isNarrow ? 58.0 : 76.0),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        MarqueeText(
                          text: displayTitle,
                          height: isNarrow ? 17 : 19,
                          style: TextStyle(
                            color: onSurface,
                            fontSize: isNarrow ? 12 : 13.5,
                            fontWeight: FontWeight.bold,
                            height: 1.3,
                          ),
                        ),
                        // Always reserved (empty until known): no jump when the
                        // artist name arrives.
                        ...[
                          const SizedBox(height: 2),
                          // Marquee (not ellipsis) so a long live line like
                          // "Live · streaming to <name>" scrolls fully instead
                          // of being cut off.
                          MarqueeText(
                            text: displayArtist,
                            height: 15,
                            style: TextStyle(
                                color: live
                                    ? accent
                                    : onSurface.withAlpha(160),
                                fontWeight: live
                                    ? FontWeight.w600
                                    : FontWeight.normal,
                                fontSize: 11.5),
                          ),
                        ],
                        if (live) ...[
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: accent,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Text('LIVE',
                                  style: TextStyle(
                                      color: accent,
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 1)),
                            ],
                          ),
                        ] else if (_playlist.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            '${_currentIndex + 1} / ${_playlist.length}',
                            style: TextStyle(
                                color: onSurface.withAlpha(100),
                                fontSize: 10.5),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  // Stacked on the card's right edge: the listening-now share
                  // toggle on top (moved off the panel header, where tapping it
                  // minimised the player), the favourite heart below.
                  sideActions(),
                ],
              ),
              // How this song feels → who it's for, folded INTO the card
              // (one surface, no extra block to scroll past).
              if (!live && hasTrack)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: SongFeelStrip(
                      title: _trackName,
                      artist: _artistName,
                      accent: accent,
                      framed: false),
                ),
                ],
              ),
            ),

            if (!tall) ...[
              const SizedBox(height: 14),
              _controlsGlass(scheme, accent, controlsBody),
            ],
                ],
              );
      final controlsCard = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: _controlsGlass(
          scheme,
          accent,
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              controlsBody,
              const SizedBox(height: 14),
              bottomRow,
            ],
          ),
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 0),
        ),
      );
      // Phones and the desktop app alike: on a tall panel the song card fills
      // the room (a big disc) and the controls sit right under it — no empty
      // bands above and below a small card on a big screen.
      if (tall && !kIsWeb) {
        return Padding(
          padding: EdgeInsets.fromLTRB(0, 6, 0, isNarrow ? 8 : 12),
          child: Column(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: LayoutBuilder(
                    // The song card adapts its rows to the room it gets, so
                    // it shows on any phone (it used to need 300 dp and fell
                    // back to the small desktop card, leaving a blank band).
                    // 190: phones with big display/font settings or 3-button
                    // navigation get less height; they used to drop to the
                    // small card here and lose the title + feel strip below
                    // the fold. The hero now sheds its optional rows instead.
                    builder: (c, cc) => cc.maxHeight >= 190
                        ? heroCard(cc.maxHeight)
                        : Align(
                            alignment: Alignment.bottomCenter,
                            child: SingleChildScrollView(child: topBlock),
                          ),
                  ),
                ),
              ),
              SizedBox(height: 30, child: _fusionBridge(scheme, accent)),
              controlsCard,
            ],
          ),
        );
      }
      if (tall) {
        // Song card → a short fused neck → the controls glass, kept together
        // as one group, controls staying low for the thumb. Spare height
        // goes mostly above the song card, never as a big hole in the middle.
        return Padding(
          padding: EdgeInsets.fromLTRB(0, 10, 0, isNarrow ? 8 : 12),
          child: Column(
            children: [
              const Spacer(flex: 2),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: topBlock,
              ),
              Flexible(
                flex: 2,
                child: ConstrainedBox(
                  constraints:
                      const BoxConstraints(minHeight: 18, maxHeight: 52),
                  child: _fusionBridge(scheme, accent),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: _controlsGlass(
                  scheme,
                  accent,
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      controlsBody,
                      const SizedBox(height: 14),
                      bottomRow,
                    ],
                  ),
                  padding: const EdgeInsets.fromLTRB(12, 14, 12, 0),
                ),
              ),
              const Spacer(flex: 1),
            ],
          ),
        );
      }
      return Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(16, 14, 16, isNarrow ? 6 : 10),
              child: topBlock,
            ),
          ),
          bottomRow,
        ],
      );
    });
  }

  /// The glass the player controls sit in. It has no hard top edge: the
  /// surface condenses out of the panel (clear at the top, deepening
  /// downward) and its rim is lit along the top and fades away down the
  /// sides, so the card melts into the page instead of sitting on it.
  /// The next song in a Listen Together session's queue (null if none or
  /// shuffle, which the host picks only at skip time).
  String? _liveNextTitle() {
    final c = _live;
    if (c == null || c.shuffle) return null;
    final host = _isLiveHost;
    final titles = host
        ? [for (final t in c.queue) t.title]
        : List<String>.from(c.remoteQueueTitles);
    final idx = host ? c.currentIndex : c.remoteIndex;
    if (idx < 0 || idx >= titles.length) return null;
    if (idx + 1 < titles.length) return titles[idx + 1];
    if (c.repeatMode == 'all' && titles.length > 1) return titles.first;
    return null;
  }

  /// Who this song seems to be for: a song I feel "in love" / "missing" on, or
  /// one already in Our Playlist, points to my bonded partner.
  int? _suggestedFor() {
    if (_currentIndex < 0) return null;
    final si = SongInsights.instance;
    final f = si.feelOf(_trackName);
    final forPartner = f == SongFeel.love ||
        f == SongFeel.missing ||
        si.isOurs(_trackName);
    if (!forPartner) return null;
    return SongBridge.instance.partnerId?.call();
  }

  Widget _dedicateRow(ColorScheme scheme, Color accent, {double padTop = 8}) {
    // The person this song seems to be for leads, softly glowing.
    final forId = _suggestedFor();
    final people = [..._dedicateTo];
    if (forId != null) {
      final i = people.indexWhere(
          (f) => (f['id'] as num?)?.toInt() == forId);
      if (i > 0) people.insert(0, people.removeAt(i));
    }
    return Padding(
      padding: EdgeInsets.only(top: padTop),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.favorite_rounded, size: 14, color: accent),
          const SizedBox(width: 5),
          Text('Dedicate',
              style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: accent)),
          const SizedBox(width: 8),
          for (final f in people)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: Tooltip(
                message: (f['id'] as num?)?.toInt() == forId
                    ? 'For ${_nameOf(f).split(' ').first}?'
                    : 'Dedicate to ${_nameOf(f)}',
                child: BounceTap(
                  onTap: () => _openDedicate(f, accent),
                  child: Container(
                    padding: const EdgeInsets.all(1.5),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                          color: (f['id'] as num?)?.toInt() == forId
                              ? accent
                              : accent.withAlpha(110),
                          width: (f['id'] as num?)?.toInt() == forId ? 2 : 1),
                      // A soft glow on the one this song seems to be for.
                      boxShadow: (f['id'] as num?)?.toInt() == forId
                          ? [
                              BoxShadow(
                                  color: accent.withAlpha(110),
                                  blurRadius: Depth.sm,
                                  spreadRadius: 1),
                            ]
                          : null,
                    ),
                    child: InitialsAvatar(
                      name: _nameOf(f),
                      radius: 14,
                      imageUrl: _avatarOf(f),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  double? _abFrac(Duration? d, double maxMs) =>
      (d == null || maxMs <= 0) ? null : (d.inMilliseconds / maxMs).clamp(0.0, 1.0);

  /// The A-B repeat key: "A-B" (off) → "A ⋯ B?" (A marked) → "0:42–1:05"
  /// (looping). Long-press clears it from any step.
  Widget _abChip(ColorScheme scheme, Color accent, {VoidCallback? after}) {
    final a = _abA, b = _abB;
    final on = a != null;
    final label = a == null
        ? 'A-B'
        : (b == null ? 'A ${_fmt(a)} · B?' : '${_fmt(a)}–${_fmt(b)}');
    final fg = on ? accent : scheme.onSurface.withAlpha(175);
    final chip = Tooltip(
      message: 'Repeat a part (A-B) · hold to clear',
      child: Tactile(
        child: GestureDetector(
          onTap: () {
            _cycleAB();
            after?.call();
          },
          onLongPress: () {
            _clearAB();
            after?.call();
          },
          child: AnimatedContainer(
            duration: Motion.quick,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: on
                  ? accent.withAlpha(b != null ? 34 : 20)
                  : scheme.surfaceContainerHighest.withAlpha(
                      scheme.brightness == Brightness.dark ? 110 : 160),
              borderRadius: BorderRadius.circular(Radii.xl),
              boxShadow: _glassLift(scheme, accent, active: b != null),
              border: Border.all(
                  color: on ? accent.withAlpha(150) : accent.withAlpha(50)),
            ),
            child: AnimatedSize(
              duration: Motion.standard,
              curve: Curves.easeOutCubic,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(b != null ? Icons.repeat_on_rounded : Icons.repeat_rounded,
                      size: 13, color: fg),
                  const SizedBox(width: 4),
                  Text(label,
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: fg,
                          fontFeatures: const [FontFeature.tabularFigures()])),
                  // One tap to stop (holding the pill still works too).
                  if (on) ...[
                    const SizedBox(width: 6),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        _clearAB();
                        after?.call();
                      },
                      child: Icon(Icons.close_rounded,
                          size: 14, color: fg.withAlpha(200)),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
    // A slow, soft breath while a part is looping.
    return _Breathe(active: b != null, child: chip);
  }

  Widget _controlsGlass(ColorScheme scheme, Color accent, Widget child,
      {EdgeInsets padding = const EdgeInsets.fromLTRB(10, 14, 10, 14)}) {
    final dark = scheme.brightness == Brightness.dark;
    return CustomPaint(
      painter: _MeltRimPainter(accent: accent, dark: dark),
      child: Container(
        padding: padding,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(Radii.xxl),
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: dark
                ? [
                    Colors.white.withAlpha(4),
                    Color.alphaBlend(
                        Colors.white.withAlpha(10), accent.withAlpha(16)),
                    Color.alphaBlend(
                        Colors.black.withAlpha(46), accent.withAlpha(22)),
                  ]
                : [
                    Colors.white.withAlpha(30),
                    Color.alphaBlend(accent.withAlpha(10), Colors.white),
                    Color.alphaBlend(accent.withAlpha(24), scheme.surface),
                  ],
            stops: const [0.0, 0.32, 1.0],
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withAlpha(dark ? 80 : 22),
              blurRadius: Depth.lg,
              offset: const Offset(0, 14),
              spreadRadius: -8,
            ),
            BoxShadow(
              color: accent.withAlpha(dark ? 26 : 16),
              blurRadius: Depth.xl,
              spreadRadius: -10,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: child,
      ),
    );
  }

  /// A recessed channel in the glass: shaded at the top, catching light at
  /// the bottom lip, the way a groove pressed into a surface would.
  Widget _controlsGroove(ColorScheme scheme, Color accent, Widget child) {
    final dark = scheme.brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(40),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? [Colors.black.withAlpha(70), Colors.white.withAlpha(8)]
              : [accent.withAlpha(22), Colors.white.withAlpha(150)],
        ),
        border: Border(
          bottom: BorderSide(
              color: Colors.white.withAlpha(dark ? 26 : 160), width: 1),
          top: BorderSide(
              color: Colors.black.withAlpha(dark ? 60 : 16), width: 1),
        ),
      ),
      child: child,
    );
  }

  /// The liquid neck joining the song card to the controls glass.
  Widget _fusionBridge(ColorScheme scheme, Color accent) => IgnorePointer(
        child: CustomPaint(
          painter: _FusionPainter(
              accent: accent, dark: scheme.brightness == Brightness.dark),
          size: Size.infinite,
        ),
      );

  /// A thin seam of light between the transport and the tools.
  Widget _lightSeam(Color accent) => Container(
        height: 1,
        margin: const EdgeInsets.symmetric(horizontal: 28),
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: [
            accent.withAlpha(0),
            accent.withAlpha(110),
            Colors.white.withAlpha(90),
            accent.withAlpha(110),
            accent.withAlpha(0),
          ]),
          boxShadow: [
            BoxShadow(color: accent.withAlpha(70), blurRadius: Depth.sm),
          ],
        ),
      );

  /// A labelled utility tile — icon in a soft rounded chip with a caption
  /// underneath, and an optional corner badge (playlist count / sleep time).
  Widget _utility(
    ColorScheme scheme,
    Color onSurface, {
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
    bool active = false,
    String? badge,
    // Compact: a 40px icon tile with a tooltip instead of a caption, so the
    // whole tools row fits on one line.
    bool compact = false,
  }) {
    return Tooltip(
      message: compact ? label : '',
      child: Tactile(child: GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              AnimatedContainer(
                duration: Motion.quick,
                width: compact ? 40 : 46,
                height: compact ? 40 : 46,
                decoration: BoxDecoration(
                  gradient: active
                      ? null
                      : LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          // Idle library tiles pick up the same faint accent
                          // wash as the transport chips so the whole panel
                          // reads as one energetic, themed surface.
                          colors: [
                            Color.alphaBlend(
                              scheme.primary.withAlpha(
                                  scheme.brightness == Brightness.dark
                                      ? 26
                                      : 18),
                              scheme.surface,
                            ),
                            Color.alphaBlend(
                              scheme.primary.withAlpha(
                                  scheme.brightness == Brightness.dark
                                      ? 46
                                      : 33),
                              scheme.surfaceContainerHighest,
                            ),
                          ],
                        ),
                  // Active = solid colour + contrasting glyph (a faint tint
                  // under a same-colour icon disappeared on some themes).
                  color: active ? color : null,
                  borderRadius: BorderRadius.circular(Radii.lg),
                  border: Border.all(
                    color: active
                        ? Color.lerp(color, Colors.black, 0.15)!
                        : _keyEdge(scheme),
                  ),
                  boxShadow: _glassLift(
                      scheme, active ? color : scheme.primary,
                      active: active),
                ),
                child: Icon(
                  icon,
                  size: compact ? 19 : 21,
                  // Full-strength icons (no wash): crisp in HD.
                  color: active
                      ? onAccent(color)
                      : Color.alphaBlend(
                          scheme.primary.withAlpha(40),
                          onSurface.withAlpha(245),
                        ),
                ),
              ),
              if (badge != null)
                Positioned(
                  top: -5,
                  right: -5,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 5, vertical: 2),
                    decoration: BoxDecoration(
                      // On a solid (active) tile the badge flips to the
                      // surface colour so it doesn't merge into the tile.
                      color: active ? scheme.surface : color,
                      borderRadius: BorderRadius.circular(Radii.md),
                      border: Border.all(
                          color: active ? color : scheme.surface, width: 1.5),
                    ),
                    child: Text(
                      badge,
                      style: TextStyle(
                        color: active ? color : onAccent(color),
                        fontSize: 8.5,
                        fontWeight: FontWeight.bold,
                        height: 1,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          if (!compact) ...[
            const SizedBox(height: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w500,
                color: active ? color : onSurface.withAlpha(160),
              ),
            ),
          ],
        ],
      ),
    )),
    );
  }
}

/// The controls glass's rim: brightest along the top curve, dissolving down
/// the sides and picking up a faint accent at the bottom — no closed outline.
class _MeltRimPainter extends CustomPainter {
  _MeltRimPainter({required this.accent, required this.dark});
  final Color accent;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
        (Offset.zero & size).deflate(0.5), const Radius.circular(Radii.xxl));
    final rect = Offset.zero & size;
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.white.withAlpha(dark ? 60 : 200),
            Colors.white.withAlpha(0),
            Colors.white.withAlpha(0),
            accent.withAlpha(dark ? 50 : 70),
          ],
          stops: const [0.0, 0.3, 0.7, 1.0],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_MeltRimPainter o) => o.accent != accent || o.dark != dark;
}

/// Two glass bodies melting into each other: the shape leaves the bottom of
/// the song card at its full width, pinches to a soft waist and swells back
/// out into the top of the controls glass, like a drop about to merge.
class _FusionPainter extends CustomPainter {
  _FusionPainter({required this.accent, required this.dark});
  final Color accent;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final h = size.height;
    if (h < 6) return;
    final w = size.width;
    final cx = w / 2;
    // Overlap a little into both cards so there is no seam.
    const over = 12.0;
    final top = -over, bot = h + over;
    final topHalf = (w - 32) / 2 - 18;
    final botHalf = (w - 24) / 2 - 14;
    // The waist narrows more when the gap is long, stays plump when short.
    final waist = (topHalf * (0.72 - (h / 900).clamp(0.0, 0.34)));
    final midY = h * 0.55;
    final path = Path()
      ..moveTo(cx - topHalf, top)
      ..cubicTo(cx - topHalf, midY * 0.5, cx - waist, midY * 0.7, cx - waist,
          midY)
      ..cubicTo(cx - waist, midY + (h - midY) * 0.35, cx - botHalf,
          h - (h - midY) * 0.4, cx - botHalf, bot)
      ..lineTo(cx + botHalf, bot)
      ..cubicTo(cx + botHalf, h - (h - midY) * 0.4, cx + waist,
          midY + (h - midY) * 0.35, cx + waist, midY)
      ..cubicTo(cx + waist, midY * 0.7, cx + topHalf, midY * 0.5, cx + topHalf,
          top)
      ..close();
    final rect = Rect.fromLTRB(0, top, w, bot);
    // Body: a faint accent glass, brightest where the two meet.
    canvas.drawPath(
      path,
      Paint()
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10)
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? [
                  accent.withAlpha(30),
                  Colors.white.withAlpha(8),
                  accent.withAlpha(26),
                ]
              : [
                  accent.withAlpha(22),
                  Colors.white.withAlpha(120),
                  accent.withAlpha(20),
                ],
        ).createShader(rect),
    );
    // A glowing core running down the neck — the "current" between them.
    canvas.drawPath(
      Path()
        ..moveTo(cx, top + over)
        ..lineTo(cx, bot - over),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4)
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            accent.withAlpha(0),
            accent.withAlpha(dark ? 90 : 60),
            accent.withAlpha(0),
          ],
        ).createShader(rect),
    );
    // A few motes of light caught inside the glass.
    final r = Random(3);
    for (var i = 0; i < 7; i++) {
      final y = h * (0.15 + 0.7 * r.nextDouble());
      final t = (y / h);
      final half = t < 0.55
          ? topHalf + (waist - topHalf) * (t / 0.55)
          : waist + (botHalf - waist) * ((t - 0.55) / 0.45);
      final x = cx + (r.nextDouble() * 2 - 1) * half * 0.7;
      canvas.drawCircle(
        Offset(x, y),
        0.8 + r.nextDouble() * 1.6,
        Paint()
          ..color = (i.isEven ? Colors.white : accent)
              .withAlpha(dark ? 70 : 110)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.5),
      );
    }
  }

  @override
  bool shouldRepaint(_FusionPainter o) => o.accent != accent || o.dark != dark;
}

/// Each song cover's colour, worked out once per run (the latest 200).
final Map<String, Color> _coverColourMemo = <String, Color>{};

void _rememberCoverColour(String key, Color c) {
  _coverColourMemo[key] = c;
  while (_coverColourMemo.length > 200) {
    _coverColourMemo.remove(_coverColourMemo.keys.first);
  }
}
