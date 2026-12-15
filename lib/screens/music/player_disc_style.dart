import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../services/account_prefs.dart';
import '../../utils/readable.dart';
import '../home_page.dart' show playProgressNotifier;
import '../../utils/motion.dart';
import '../../utils/radii.dart';
import '../../utils/adaptive_sheet.dart';
import '../../utils/depth.dart';
import '../../utils/toast_helper.dart';
import '../../widgets/song_art.dart';
import 'player_disc_more.dart';

/// The look of the big rotating "now playing" glyph. The user can switch
/// between these from the player; the choice is remembered across launches.
enum PlayerDiscStyle {
  orb,
  modernVinyl,
  classicVinyl,
  cd,
  cassette,
  halo,
  pulse,
  heartbeat,
  duet,
  equalizer,
  polaroid,
  aura,
  sunset,
  boombox,
  // Earned: unlocked by a 30-day "In tune" streak in Our Space (§5.7).
  anniversary,
}

/// The warm gold the Anniversary Vinyl disc wears.
const Color kAnniversaryGold = Color(0xFFE6B84C);

extension PlayerDiscStyleX on PlayerDiscStyle {
  String get id => switch (this) {
        PlayerDiscStyle.orb => 'orb',
        PlayerDiscStyle.modernVinyl => 'modern_vinyl',
        PlayerDiscStyle.classicVinyl => 'classic_vinyl',
        PlayerDiscStyle.cd => 'cd',
        PlayerDiscStyle.cassette => 'cassette',
        PlayerDiscStyle.halo => 'halo',
        PlayerDiscStyle.pulse => 'pulse',
        PlayerDiscStyle.heartbeat => 'heartbeat',
        PlayerDiscStyle.duet => 'duet',
        PlayerDiscStyle.equalizer => 'equalizer',
        PlayerDiscStyle.polaroid => 'polaroid',
        PlayerDiscStyle.aura => 'aura',
        PlayerDiscStyle.sunset => 'sunset',
        PlayerDiscStyle.boombox => 'boombox',
        PlayerDiscStyle.anniversary => 'anniversary_vinyl',
      };

  String get label => switch (this) {
        PlayerDiscStyle.orb => 'Default',
        PlayerDiscStyle.modernVinyl => 'Modern vinyl',
        PlayerDiscStyle.classicVinyl => 'Classic vinyl',
        PlayerDiscStyle.cd => 'CD',
        PlayerDiscStyle.cassette => 'Cassette',
        PlayerDiscStyle.halo => 'Halo',
        PlayerDiscStyle.pulse => 'Pulse',
        PlayerDiscStyle.heartbeat => 'Heartbeat',
        PlayerDiscStyle.duet => 'Duet',
        PlayerDiscStyle.equalizer => 'Equalizer',
        PlayerDiscStyle.polaroid => 'Polaroid',
        PlayerDiscStyle.aura => 'Aura',
        PlayerDiscStyle.sunset => 'Sunset',
        PlayerDiscStyle.boombox => 'Boombox',
        PlayerDiscStyle.anniversary => 'Anniversary Vinyl',
      };

  /// Round styles get the circular progress ring; shaped or busy ones
  /// (cassette, turntables, heart, duet, equalizer bars) do not.
  bool get roundRing => switch (this) {
        PlayerDiscStyle.cassette ||
        PlayerDiscStyle.classicVinyl ||
        PlayerDiscStyle.anniversary ||
        PlayerDiscStyle.heartbeat ||
        PlayerDiscStyle.duet ||
        PlayerDiscStyle.equalizer ||
        PlayerDiscStyle.polaroid ||
        PlayerDiscStyle.sunset ||
        PlayerDiscStyle.boombox =>
          false,
        _ => true,
      };

  static PlayerDiscStyle fromId(String? s) => PlayerDiscStyle.values
      .firstWhere((e) => e.id == s, orElse: () => PlayerDiscStyle.orb);
}

/// Remembers the chosen disc style and notifies the player when it changes.
class PlayerStyleController extends ChangeNotifier {
  PlayerStyleController._() {
    // The account copy came back (update / reinstall / new device) → re-read.
    AccountPrefs.onRestore(() {
      _loaded = false;
      return load();
    });
    // A new song: a hand-picked look lets go, and "New look each song"
    // draws the next one.
    SongArt.now.addListener(_onSong);
  }
  static final PlayerStyleController instance = PlayerStyleController._();

  static const _key = 'player_disc_style_v1';
  static const _dimKey = 'player_orb_dimmed_v1';
  // Now Playing's colour: from the song's cover (default) or my theme.
  static const _coverKey = 'player_cover_colours_v1';
  bool _coverColours = true;
  bool get coverColours => _coverColours;
  // Earned cosmetics (e.g. the Anniversary Vinyl disc) — unlocked by a bond's
  // "In tune" streak and remembered on-device so the style stays available.
  static const _annivKey = 'player_anniversary_unlocked_v1';
  // Smart looks (sheet switches) + favourites.
  static const _favKey = 'player_style_favs_v1';
  static const _newLookKey = 'player_new_look_v1';
  static const _dayKey = 'player_match_day_v1';
  static const _duetKey = 'player_duet_together_v1';
  // My bond's current "In tune" days, for the locked Anniversary card.
  static const _streakKey = 'player_streak_days_v1';
  static const anniversaryDays = 30;
  Set<PlayerDiscStyle> _favs = <PlayerDiscStyle>{};
  bool _newLook = false;
  bool _matchDay = false;
  bool _duetTogether = true;
  int _streakDays = 0;
  PlayerDiscStyle? _auto; // this song's look ("New look each song")
  bool _pinned = false; // picked by hand → held until the next song
  String? _songPath;

  PlayerDiscStyle _style = PlayerDiscStyle.orb;
  bool _orbDimmed = false;
  bool _anniversaryUnlocked = false;
  bool _loaded = false;

  PlayerDiscStyle get style => _style;
  bool get orbDimmed => _orbDimmed;
  bool get loaded => _loaded;
  bool get anniversaryUnlocked => _anniversaryUnlocked;
  bool get newLook => _newLook;
  bool get matchDay => _matchDay;
  bool get duetTogether => _duetTogether;
  int get streakDays => _streakDays;
  bool isFav(PlayerDiscStyle s) => _favs.contains(s);

  /// The look for the time of day ("Match my day"), or null for "mine".
  static PlayerDiscStyle? dayLook([DateTime? at]) {
    final t = at ?? DateTime.now();
    final m = t.hour * 60 + t.minute;
    if (m >= 17 * 60 + 30 && m < 20 * 60) return PlayerDiscStyle.sunset;
    if (m >= 22 * 60 || m < 5 * 60) return PlayerDiscStyle.aura;
    if (t.weekday >= DateTime.saturday && t.hour >= 12 && t.hour < 17) {
      return PlayerDiscStyle.boombox;
    }
    return null;
  }

  /// The look the player shows now. [together] = a 1:1 Listen Together.
  /// A look picked by hand wins (until the next song), then Duet while
  /// together, this song's new look, the time of day, and my applied look.
  PlayerDiscStyle shownFor({bool together = false}) {
    if (_pinned) return _style;
    if (together && _duetTogether) return PlayerDiscStyle.duet;
    final auto = _auto;
    if (_newLook && auto != null && !isLocked(auto)) return auto;
    if (_matchDay) {
      final d = dayLook();
      if (d != null) return d;
    }
    return _style;
  }

  /// Why the player shows another look than the applied one (or null).
  String? reasonFor({bool together = false}) {
    final shown = shownFor(together: together);
    if (shown == _style) return null;
    if (!_pinned && together && _duetTogether) return 'listening together';
    if (_newLook && shown == _auto) return 'new look for this song';
    final h = DateTime.now().hour;
    if (shown == PlayerDiscStyle.sunset) return 'evening';
    if (shown == PlayerDiscStyle.aura) return h < 5 || h >= 22 ? 'late night' : null;
    if (shown == PlayerDiscStyle.boombox) return 'weekend afternoon';
    return null;
  }

  void _onSong() {
    final path = SongArt.now.value?.path;
    if (path == null || path == _songPath) return;
    _songPath = path;
    _pinned = false;
    if (_newLook) _pickAuto();
    // Never mid-build: the song can change while the player rebuilds.
    Future.microtask(notifyListeners);
  }

  void _pickAuto() {
    var pool = [
      for (final s in _favs)
        if (!isLocked(s)) s
    ];
    if (pool.length < 2) {
      pool = [
        for (final s in PlayerDiscStyle.values)
          if (!isLocked(s)) s
      ];
    }
    pool.remove(_auto ?? _style);
    if (pool.isEmpty) return;
    _auto = pool[math.Random().nextInt(pool.length)];
  }

  Future<void> _saveBool(String key, bool v) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(key, v);
      AccountPrefs.touch();
    } catch (_) {/* best-effort — applies this session */}
  }

  Future<void> toggleFav(PlayerDiscStyle s) async {
    if (!_favs.remove(s)) _favs.add(s);
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      await p.setStringList(_favKey, [for (final f in _favs) f.id]);
      AccountPrefs.touch();
    } catch (_) {}
  }

  Future<void> setNewLook(bool v) async {
    if (_newLook == v) return;
    _newLook = v;
    _pinned = false;
    _auto = null;
    if (v) _pickAuto();
    notifyListeners();
    await _saveBool(_newLookKey, v);
  }

  // While "Match my day" is on: a light check every few minutes, so the
  // look turns at the hour (5:30 pm → Sunset) without waiting for a song.
  Timer? _dayTimer;
  PlayerDiscStyle? _dayWas;

  void _watchDay() {
    _dayTimer?.cancel();
    _dayTimer = null;
    if (!_matchDay) return;
    _dayWas = dayLook();
    _dayTimer = Timer.periodic(const Duration(minutes: 3), (_) {
      final now = dayLook();
      if (now != _dayWas) {
        _dayWas = now;
        notifyListeners();
      }
    });
  }

  Future<void> setMatchDay(bool v) async {
    if (_matchDay == v) return;
    _matchDay = v;
    _pinned = false;
    _watchDay();
    notifyListeners();
    await _saveBool(_dayKey, v);
  }

  Future<void> setDuetTogether(bool v) async {
    if (_duetTogether == v) return;
    _duetTogether = v;
    notifyListeners();
    await _saveBool(_duetKey, v);
  }

  /// Our Space reports the bond's "In tune" days (locked-card progress).
  Future<void> noteStreak(int days) async {
    if (days == _streakDays) return;
    _streakDays = days;
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      await p.setInt(_streakKey, days);
    } catch (_) {}
  }

  /// A style the user hasn't earned yet (shown locked in the picker).
  bool isLocked(PlayerDiscStyle s) =>
      s == PlayerDiscStyle.anniversary && !_anniversaryUnlocked;

  Future<void> load() async {
    if (_loaded) return;
    try {
      final p = await SharedPreferences.getInstance();
      _style = PlayerDiscStyleX.fromId(p.getString(_key));
      _orbDimmed = p.getBool(_dimKey) ?? false;
      _coverColours = p.getBool(_coverKey) ?? true;
      _anniversaryUnlocked = p.getBool(_annivKey) ?? false;
      _favs = {
        for (final id in p.getStringList(_favKey) ?? const <String>[])
          PlayerDiscStyleX.fromId(id)
      };
      _newLook = p.getBool(_newLookKey) ?? false;
      _matchDay = p.getBool(_dayKey) ?? false;
      _duetTogether = p.getBool(_duetKey) ?? true;
      _streakDays = p.getInt(_streakKey) ?? 0;
      _watchDay();
    } catch (_) {
      // Keep the default on any read failure.
    }
    _loaded = true;
    notifyListeners();
  }

  /// Mark the Anniversary Vinyl disc as earned (via a 30-day streak). Idempotent.
  Future<void> unlockAnniversary() async {
    if (_anniversaryUnlocked) return;
    _anniversaryUnlocked = true;
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(_annivKey, true);
    } catch (_) {
      // Best-effort — unlock still applies this session.
    }
  }

  Future<void> setStyle(PlayerDiscStyle s) async {
    if (isLocked(s)) return; // can't pick what isn't earned yet
    // A hand pick shows at once, over Duet / new look / time of day, until
    // the next song.
    _pinned = true;
    if (_style == s) {
      notifyListeners();
      return;
    }
    _style = s;
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_key, s.id);
      AccountPrefs.touch();
    } catch (_) {
      // Best-effort — selection still applies this session.
    }
  }

  /// Let Now Playing take the song cover's colour, or keep my theme's.
  /// Remembered (and follows my account like the disc style).
  Future<void> setCoverColours(bool v) async {
    if (_coverColours == v) return;
    _coverColours = v;
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(_coverKey, v);
      AccountPrefs.touch();
    } catch (_) {
      // Best-effort — still applies this session.
    }
  }

  Future<void> toggleOrbDim() => setOrbDimmed(!_orbDimmed);

  Future<void> setOrbDimmed(bool v) async {
    if (_orbDimmed == v) return;
    _orbDimmed = v;
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(_dimKey, v);
      AccountPrefs.touch();
    } catch (_) {
      // Best-effort — toggle still applies this session.
    }
  }
}

/// Renders the rotating now-playing glyph for a given [style].
///
/// [spin] is the shared disc controller (turns 0..1, repeating while playing,
/// stopped when paused), so every spinning style naturally halts on pause.
/// [playing] additionally drives the classic-vinyl tonearm lift/drop.
/// [artBuilder] yields the centre album art / note sized to the diameter asked.
class PlayerDisc extends StatelessWidget {
  const PlayerDisc({
    super.key,
    required this.style,
    required this.side,
    required this.accent,
    required this.scheme,
    required this.isDark,
    required this.spin,
    required this.artBuilder,
    this.playing = true,
    this.dimmed = false,
    this.progress,
    this.partner,
    this.caption,
  });

  /// Polaroid's caption when the player knows better than "my song now"
  /// (Listen Together: the shared song's name).
  final String? caption;

  /// Duet's second record label: the person I'm listening with (else ♥).
  final Widget Function(double diameter)? partner;

  /// Song progress 0..1 for the classic tonearm's creep toward the centre.
  /// Defaults to the music player's own; Listen Together passes the
  /// session's.
  final ValueListenable<double>? progress;

  final PlayerDiscStyle style;
  final double side;
  final Color accent;
  final ColorScheme scheme;
  final bool isDark;
  final Animation<double> spin;
  final Widget Function(double diameter, [Color? noteColor]) artBuilder;
  final bool playing;
  final bool dimmed;

  Widget _rotate(Widget child) => AnimatedBuilder(
        animation: spin,
        builder: (_, c) =>
            Transform.rotate(angle: spin.value * 2 * math.pi, child: c),
        child: child,
      );

  @override
  Widget build(BuildContext context) {
    return switch (style) {
      PlayerDiscStyle.orb => _orb(),
      PlayerDiscStyle.modernVinyl => _modernVinyl(),
      PlayerDiscStyle.classicVinyl => _ClassicVinyl(
          side: side,
          accent: accent,
          isDark: isDark,
          spin: spin,
          playing: playing,
          artBuilder: artBuilder,
          progress: progress,
        ),
      PlayerDiscStyle.cd => _cd(),
      PlayerDiscStyle.cassette => _cassette(),
      PlayerDiscStyle.halo => _halo(),
      PlayerDiscStyle.pulse => _PulseDisc(
          side: side,
          accent: accent,
          scheme: scheme,
          isDark: isDark,
          playing: playing,
          artBuilder: artBuilder,
        ),
      PlayerDiscStyle.heartbeat => _HeartbeatDisc(
          side: side,
          accent: accent,
          isDark: isDark,
          playing: playing,
          artBuilder: artBuilder,
        ),
      PlayerDiscStyle.duet => _duet(),
      PlayerDiscStyle.equalizer => _EqualizerDisc(
          side: side,
          accent: accent,
          isDark: isDark,
          spin: spin,
          playing: playing,
          artBuilder: artBuilder,
        ),
      PlayerDiscStyle.polaroid => PolaroidDisc(
          side: side,
          accent: accent,
          isDark: isDark,
          playing: playing,
          artBuilder: artBuilder,
          caption: caption,
        ),
      PlayerDiscStyle.aura => AuraDisc(
          side: side,
          accent: accent,
          isDark: isDark,
          playing: playing,
          artBuilder: artBuilder,
        ),
      PlayerDiscStyle.sunset => SunsetDisc(
          side: side,
          accent: accent,
          isDark: isDark,
          playing: playing,
          artBuilder: artBuilder,
          progress: progress,
        ),
      PlayerDiscStyle.boombox => BoomboxDisc(
          side: side,
          accent: accent,
          isDark: isDark,
          playing: playing,
          artBuilder: artBuilder,
        ),
      // A classic vinyl dressed in anniversary gold.
      PlayerDiscStyle.anniversary => _ClassicVinyl(
          side: side,
          accent: kAnniversaryGold,
          isDark: isDark,
          spin: spin,
          playing: playing,
          artBuilder: artBuilder,
          progress: progress,
        ),
    };
  }

  // ── Default glossy orb ────────────────────────────────────────────────────
  Widget _orb() {
    if (dimmed) return _orbDim();
    return _rotate(Container(
      width: side,
      height: side,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          center: const Alignment(-0.32, -0.40),
          radius: 0.95,
          colors: [
            Color.lerp(accent, Colors.white, 0.58)!,
            accent,
            Color.lerp(accent, Colors.black, 0.46)!,
          ],
          stops: const [0.0, 0.55, 1.0],
        ),
        border: Border.all(
          color: Colors.white.withValues(alpha: isDark ? 0.14 : 0.40),
          width: 1.6,
        ),
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: 0.42),
            blurRadius: Depth.xl,
            spreadRadius: 2,
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.50 : 0.22),
            blurRadius: Depth.md,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipOval(child: Center(child: artBuilder(side * 0.86))),
    ));
  }

  // Muted "transport-button" finish for the orb — a soft top-lit accent disc
  // instead of the bright glossy ball, so a neon accent in dark mode isn't
  // blinding. Still spins, still carries the accent side-glow.
  Widget _orbDim() {
    final d = side * 0.86;
    final glyph = isDark
        ? Color.lerp(accent, Colors.white, 0.38)!
        : Color.lerp(accent, Colors.black, 0.32)!;
    return _rotate(Container(
      width: side,
      height: side,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(
                accent.withValues(alpha: isDark ? 0.16 : 0.10), scheme.surface),
            Color.alphaBlend(accent.withValues(alpha: isDark ? 0.26 : 0.18),
                scheme.surfaceContainerHighest),
          ],
        ),
        border: Border.all(
          color: accent.withValues(alpha: isDark ? 0.34 : 0.26),
          width: 1.6,
        ),
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: isDark ? 0.28 : 0.18),
            blurRadius: Depth.xl,
            spreadRadius: 1,
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.5 : 0.20),
            blurRadius: Depth.md,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipOval(child: Center(child: artBuilder(d, glyph))),
    ));
  }

  // ── Modern vinyl: glossy accent record with a centre label ────────────────
  Widget _modernVinyl() {
    final labelD = side * 0.46;
    return Container(
      width: side,
      height: side,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: 0.40),
            blurRadius: Depth.xl,
            spreadRadius: 1,
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.5 : 0.24),
            blurRadius: Depth.md,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: _rotate(Stack(
        alignment: Alignment.center,
        children: [
          // Glossy coloured disc body.
          Container(
            width: side,
            height: side,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                center: const Alignment(-0.3, -0.4),
                radius: 1.0,
                colors: [
                  Color.lerp(accent, Colors.white, 0.42)!,
                  accent,
                  Color.lerp(accent, Colors.black, 0.40)!,
                ],
                stops: const [0.0, 0.5, 1.0],
              ),
              border: Border.all(
                color: Colors.white.withValues(alpha: isDark ? 0.14 : 0.35),
                width: 1.4,
              ),
            ),
          ),
          // Faint grooves.
          SizedBox(
            width: side,
            height: side,
            child: CustomPaint(
              painter: _GroovePainter(
                color: Colors.white.withValues(alpha: 0.12),
                innerFrac: labelD / side * 1.1,
              ),
            ),
          ),
          // Glossy specular streaks — give it life and make the spin read.
          Container(
            width: side,
            height: side,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: SweepGradient(
                colors: [
                  Colors.transparent,
                  Colors.white.withValues(alpha: 0.0),
                  Colors.white.withValues(alpha: 0.35),
                  Colors.white.withValues(alpha: 0.0),
                  Colors.transparent,
                  Colors.white.withValues(alpha: 0.0),
                  Colors.white.withValues(alpha: 0.18),
                  Colors.white.withValues(alpha: 0.0),
                  Colors.transparent,
                ],
                stops: const [0.0, 0.11, 0.14, 0.17, 0.5, 0.61, 0.64, 0.67, 1.0],
              ),
            ),
          ),
          // Centre label — an inset dark disc with the art, or a cleanly
          // centred glyph (no clashing spindle dot).
          Container(
            width: labelD,
            height: labelD,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: [
                  Color.alphaBlend(accent.withValues(alpha: 0.40),
                      const Color(0xFF101017)),
                  Color.alphaBlend(accent.withValues(alpha: 0.58),
                      const Color(0xFF1C1C26)),
                ],
              ),
              border: Border.all(
                  color: Colors.white.withValues(alpha: 0.16), width: 1),
              boxShadow: [
                BoxShadow(
                    color: Colors.black.withValues(alpha: 0.35),
                    blurRadius: Depth.sm,
                    spreadRadius: -2),
              ],
            ),
            child: ClipOval(child: Center(child: artBuilder(labelD * 0.6))),
          ),
        ],
      )),
    );
  }

  // ── Duet: two records turning together, one for each of you ──────────────
  // The back disc wears the accent, the front one carries the art; they spin
  // in opposite directions like two people dancing to the same song.
  Widget _duet() {
    final rd = side * 0.64;
    Widget record({required bool front}) {
      final labelD = rd * 0.44;
      final body = front
          ? const [Color(0xFF2A2A34), Color(0xFF141418), Color(0xFF09090B)]
          : [
              Color.lerp(accent, Colors.white, 0.30)!,
              accent,
              Color.lerp(accent, Colors.black, 0.45)!,
            ];
      return Container(
        width: rd,
        height: rd,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            center: const Alignment(-0.3, -0.4),
            radius: 1.0,
            colors: body,
            stops: const [0.0, 0.55, 1.0],
          ),
          border: Border.all(
              color: Colors.white.withValues(alpha: front ? 0.08 : 0.22),
              width: 1.2),
          boxShadow: [
            BoxShadow(
              color: (front ? Colors.black : accent)
                  .withValues(alpha: front ? (isDark ? 0.55 : 0.32) : 0.40),
              blurRadius: front ? 18 : 34,
              offset: front ? const Offset(-4, 8) : Offset.zero,
            ),
          ],
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            SizedBox(
              width: rd,
              height: rd,
              child: CustomPaint(
                painter: _GroovePainter(
                  color: Colors.white.withValues(alpha: front ? 0.06 : 0.14),
                  innerFrac: labelD / rd * 1.12,
                ),
              ),
            ),
            Container(
              width: rd,
              height: rd,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: SweepGradient(
                  colors: [
                    Colors.transparent,
                    Colors.white.withValues(alpha: 0.0),
                    Colors.white.withValues(alpha: front ? 0.16 : 0.30),
                    Colors.white.withValues(alpha: 0.0),
                    Colors.transparent,
                  ],
                  stops: const [0.0, 0.10, 0.14, 0.18, 1.0],
                ),
              ),
            ),
            Container(
              width: labelD,
              height: labelD,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(colors: [
                  Color.alphaBlend(accent.withValues(alpha: front ? 0.55 : 0.20),
                      const Color(0xFF1C1C26)),
                  Color.alphaBlend(accent.withValues(alpha: front ? 0.40 : 0.12),
                      const Color(0xFF0E0E14)),
                ]),
                border: Border.all(
                    color: Colors.white.withValues(alpha: 0.14), width: 1),
              ),
              child: ClipOval(
                child: Center(
                  child: front
                      ? artBuilder(labelD * 0.82, Colors.transparent)
                      : partner?.call(labelD * 0.86) ??
                          Icon(Icons.favorite_rounded,
                              size: labelD * 0.42,
                              color: Color.lerp(accent, Colors.white, 0.55)),
                ),
              ),
            ),
          ],
        ),
      );
    }

    Widget turning(Widget r, {required bool reverse}) => AnimatedBuilder(
          animation: spin,
          builder: (_, c) => Transform.rotate(
              angle: (reverse ? -1 : 1) * spin.value * 2 * math.pi, child: c),
          child: r,
        );

    return SizedBox(
      width: side,
      height: side,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            right: side * 0.02,
            top: side * 0.04,
            child: turning(record(front: false), reverse: true),
          ),
          Positioned(
            left: side * 0.02,
            bottom: side * 0.04,
            child: turning(record(front: true), reverse: false),
          ),
        ],
      ),
    );
  }

  // ── CD: iridescent disc ───────────────────────────────────────────────────
  Widget _cd() {
    return Container(
      width: side,
      height: side,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: 0.38),
            blurRadius: Depth.xl,
            spreadRadius: 1,
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.5 : 0.24),
            blurRadius: Depth.md,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: _rotate(Stack(
        alignment: Alignment.center,
        children: [
          // Iridescent sweep.
          Container(
            width: side,
            height: side,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: SweepGradient(
                colors: [
                  Color.lerp(accent, const Color(0xFF8E7BFF), 0.6)!,
                  const Color(0xFF59E0C8),
                  const Color(0xFFFFE08A),
                  Color.lerp(accent, const Color(0xFFFF7AA8), 0.6)!,
                  const Color(0xFF7AC7FF),
                  Color.lerp(accent, const Color(0xFF8E7BFF), 0.6)!,
                ],
                stops: const [0.0, 0.2, 0.4, 0.6, 0.8, 1.0],
              ),
            ),
          ),
          // Darkening + sheen so it reads as a shiny disc, not flat colour.
          Container(
            width: side,
            height: side,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                center: const Alignment(-0.3, -0.4),
                radius: 1.1,
                colors: [
                  Colors.white.withValues(alpha: 0.28),
                  Colors.transparent,
                  Colors.black.withValues(alpha: 0.42),
                ],
                stops: const [0.0, 0.45, 1.0],
              ),
            ),
          ),
          // Two bright specular streaks so the spin is clearly visible — a
          // smooth iridescent sweep alone looks static as it turns.
          Container(
            width: side,
            height: side,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: SweepGradient(
                colors: [
                  Colors.transparent,
                  Colors.white.withValues(alpha: 0.0),
                  Colors.white.withValues(alpha: 0.6),
                  Colors.white.withValues(alpha: 0.0),
                  Colors.transparent,
                  Colors.white.withValues(alpha: 0.0),
                  Colors.white.withValues(alpha: 0.35),
                  Colors.white.withValues(alpha: 0.0),
                  Colors.transparent,
                ],
                stops: const [0.0, 0.10, 0.13, 0.16, 0.5, 0.60, 0.63, 0.66, 1.0],
              ),
            ),
          ),
          // Faint read-track rings.
          SizedBox(
            width: side,
            height: side,
            child: CustomPaint(
              painter: _GroovePainter(
                  color: Colors.white.withValues(alpha: 0.08), innerFrac: 0.26),
            ),
          ),
          // Silver hub ring + clear centre + hole.
          Container(
            width: side * 0.34,
            height: side * 0.34,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: const RadialGradient(
                colors: [Color(0xFFF2F3F7), Color(0xFFB9BCC8)],
              ),
              border: Border.all(
                  color: Colors.white.withValues(alpha: 0.6), width: 1.2),
            ),
          ),
          Container(
            width: side * 0.19,
            height: side * 0.19,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isDark ? const Color(0xFF14141A) : const Color(0xFF2A2A30),
            ),
          ),
          Container(
            width: side * 0.07,
            height: side * 0.07,
            decoration: const BoxDecoration(
                shape: BoxShape.circle, color: Color(0xFF0B0B0E)),
          ),
        ],
      )),
    );
  }

  // ── Cassette: fixed shell, spinning reels ─────────────────────────────────
  Widget _cassette() {
    final w = side;
    final h = side * 0.66;
    final reelD = h * 0.42;
    final windowY = h * 0.5;
    return Center(
      child: Container(
        width: w,
        height: h,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(side * 0.07),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isDark
                ? [const Color(0xFF3A3A42), const Color(0xFF26262C)]
                : [const Color(0xFF50505A), const Color(0xFF34343C)],
          ),
          border: Border.all(
              color: Colors.white.withValues(alpha: 0.10), width: 1),
          boxShadow: [
            BoxShadow(
              color: accent.withValues(alpha: 0.30),
              blurRadius: Depth.xl,
              spreadRadius: 1,
            ),
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.5 : 0.26),
              blurRadius: Depth.md,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Stack(
          children: [
            // Label strip at the top.
            Positioned(
              left: w * 0.1,
              right: w * 0.1,
              top: h * 0.1,
              height: h * 0.2,
              child: Container(
                decoration: BoxDecoration(
                  color: Color.alphaBlend(
                      accent.withValues(alpha: 0.35), Colors.white),
                  borderRadius: BorderRadius.circular(side * 0.015),
                ),
                child: Center(
                  child: Container(
                    height: 2,
                    width: w * 0.5,
                    color: Colors.black.withValues(alpha: 0.25),
                  ),
                ),
              ),
            ),
            // Tape window with the two reels.
            Positioned(
              left: w * 0.14,
              right: w * 0.14,
              top: windowY,
              height: reelD * 1.4,
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(side * 0.03),
                  border: Border.all(
                      color: Colors.white.withValues(alpha: 0.08), width: 1),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    _reel(reelD),
                    _reel(reelD),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _reel(double d) => _rotate(SizedBox(
        width: d,
        height: d,
        child: CustomPaint(
          painter: _ReelPainter(
              tape: const Color(0xFF1C1C22), hub: accent),
        ),
      ));

  // ── Halo: a glowing rotating ring hugging the album art ───────────────────
  Widget _halo() {
    final artD = side * 0.6;
    return Stack(
      alignment: Alignment.center,
      children: [
        _rotate(Container(
          width: side,
          height: side,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: SweepGradient(
              colors: [
                accent.withValues(alpha: 0.0),
                accent,
                Color.lerp(accent, Colors.white, 0.6)!,
                accent,
                accent.withValues(alpha: 0.0),
              ],
              stops: const [0.0, 0.3, 0.5, 0.7, 1.0],
            ),
          ),
        )),
        // Punch the centre out so only a glowing annulus shows.
        Container(
          width: side * 0.74,
          height: side * 0.74,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: scheme.surface,
            boxShadow: [
              BoxShadow(
                  color: accent.withValues(alpha: 0.5),
                  blurRadius: Depth.lg,
                  spreadRadius: -6),
            ],
          ),
        ),
        Container(
          width: artD,
          height: artD,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: scheme.surfaceContainerHighest,
            border: Border.all(
                color: Colors.white.withValues(alpha: isDark ? 0.12 : 0.30),
                width: 1.4),
            boxShadow: [
              BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.4 : 0.18),
                  blurRadius: Depth.md,
                  offset: const Offset(0, 8)),
            ],
          ),
          child: ClipOval(child: Center(child: artBuilder(artD, accent))),
        ),
      ],
    );
  }
}

/// Classic turntable: a spinning black record under a tonearm that drops onto
/// it while playing and lifts away to rest when paused.
class _ClassicVinyl extends StatefulWidget {
  const _ClassicVinyl({
    required this.side,
    required this.accent,
    required this.isDark,
    required this.spin,
    required this.playing,
    required this.artBuilder,
    this.progress,
  });

  final ValueListenable<double>? progress;

  final double side;
  final Color accent;
  final bool isDark;
  final Animation<double> spin;
  final bool playing;
  final Widget Function(double diameter, [Color? noteColor]) artBuilder;

  @override
  State<_ClassicVinyl> createState() => _ClassicVinylState();
}

class _ClassicVinylState extends State<_ClassicVinyl>
    with SingleTickerProviderStateMixin {
  // 0 = tonearm resting on the record (playing), 1 = lifted away (paused).
  AnimationController? _armMade;
  AnimationController get _arm =>
      _armMade ??= (AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 650),
    value: widget.playing ? 0.0 : 1.0,
  ));
  late final Animation<double> _lift =
      CurvedAnimation(parent: _arm, curve: Curves.easeInOut);

  @override
  void didUpdateWidget(covariant _ClassicVinyl old) {
    super.didUpdateWidget(old);
    if (widget.playing != old.playing) {
      widget.playing ? _arm.reverse() : _arm.forward();
    }
  }

  @override
  void dispose() {
    _armMade?.dispose(); // never made → nothing to stop
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final side = widget.side;
    final accent = widget.accent;
    final isDark = widget.isDark;
    final rd = side * 0.62;
    final labelD = rd * 0.46;

    final record = Container(
      width: rd,
      height: rd,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: const RadialGradient(
          center: Alignment(-0.3, -0.4),
          radius: 1.0,
          colors: [Color(0xFF262630), Color(0xFF141418), Color(0xFF0A0A0C)],
          stops: [0.0, 0.6, 1.0],
        ),
        border: Border.all(
            color: Colors.white.withValues(alpha: 0.06), width: 1.4),
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: 0.30),
            blurRadius: Depth.xl,
            spreadRadius: 1,
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.55 : 0.30),
            blurRadius: Depth.lg,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          // Grooves.
          SizedBox(
            width: rd,
            height: rd,
            child: CustomPaint(
              painter: _GroovePainter(
                color: Colors.white.withValues(alpha: 0.06),
                innerFrac: labelD / rd * 1.12,
              ),
            ),
          ),
          // Glossy specular sweep — two bright glints that ride round with the
          // vinyl so the spin is clearly visible on the black surface.
          Container(
            width: rd,
            height: rd,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: SweepGradient(
                colors: [
                  Colors.transparent,
                  Colors.white.withValues(alpha: 0.0),
                  Colors.white.withValues(alpha: 0.16),
                  Colors.white.withValues(alpha: 0.0),
                  Colors.transparent,
                  Colors.white.withValues(alpha: 0.0),
                  Colors.white.withValues(alpha: 0.09),
                  Colors.white.withValues(alpha: 0.0),
                  Colors.transparent,
                ],
                stops: const [0.0, 0.10, 0.14, 0.18, 0.5, 0.60, 0.64, 0.68, 1.0],
              ),
            ),
          ),
          // Diagonal sheen.
          Container(
            width: rd,
            height: rd,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Colors.white.withValues(alpha: 0.06),
                  Colors.transparent,
                  Colors.black.withValues(alpha: 0.18),
                ],
                stops: const [0.0, 0.5, 1.0],
              ),
            ),
          ),
          // Centre label with art.
          Container(
            width: labelD,
            height: labelD,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                center: const Alignment(-0.25, -0.3),
                colors: [
                  Color.alphaBlend(accent.withValues(alpha: 0.55),
                      const Color(0xFF20202B)),
                  Color.alphaBlend(accent.withValues(alpha: 0.42),
                      const Color(0xFF101017)),
                ],
              ),
              border: Border.all(
                  color: Colors.white.withValues(alpha: 0.12), width: 1),
            ),
            child: ClipOval(
              child: Center(
                  child: widget.artBuilder(labelD * 0.82, Colors.transparent))),
          ),
          // Spindle hole.
          Container(
            width: rd * 0.045,
            height: rd * 0.045,
            decoration: const BoxDecoration(
                shape: BoxShape.circle, color: Color(0xFF060608)),
          ),
        ],
      ),
    );

    // Sized to the full [side] (not just the record) so the tonearm is drawn
    // at the same scale as the picker thumbnail and its rest pose clears the
    // record completely when paused.
    return SizedBox(
      width: side,
      height: side,
      child: Stack(
      alignment: Alignment.center,
      clipBehavior: Clip.none,
      children: [
        AnimatedBuilder(
          animation: widget.spin,
          builder: (_, child) => Transform.rotate(
              angle: widget.spin.value * 2 * math.pi, child: child),
          child: record,
        ),
        // Tonearm — fixed save for the lift swing around its pivot.
        Positioned.fill(
          child: AnimatedBuilder(
            // Like a real turntable, the resting arm creeps from the outer
            // groove (song start) toward the centre (song end).
            animation: Listenable.merge(
                [_lift, widget.progress ?? playProgressNotifier]),
            builder: (_, _) => Transform.rotate(
              angle: -_lift.value * 1.25 +
                  (1 - _lift.value) *
                      (0.12 -
                          0.24 *
                              (widget.progress ?? playProgressNotifier)
                                  .value
                                  .clamp(0.0, 1.0)),
              // Must match the painter's pivot (0.89, 0.17) in -1..1 space.
              alignment: const Alignment(0.78, -0.66),
              child: CustomPaint(
                // Light mode: darker brushed steel so the arm reads against a
                // pale page; dark mode keeps the bright chrome.
                painter: _TonearmPainter(
                  metal: isDark
                      ? const Color(0xFFEAEBF1)
                      : const Color(0xFF9EA1AD),
                  joint: isDark
                      ? const Color(0xFF9A9CA8)
                      : const Color(0xFF5E616C),
                  accent: accent,
                  edge: isDark
                      ? Colors.black.withValues(alpha: 0.35)
                      : const Color(0xFF3F424C).withValues(alpha: 0.55),
                ),
              ),
            ),
          ),
        ),
      ],
      ),
    );
  }
}

// ── Painters ────────────────────────────────────────────────────────────────

class _GroovePainter extends CustomPainter {
  _GroovePainter({required this.color, this.innerFrac = 0.3});
  final Color color;
  final double innerFrac;

  @override
  void paint(Canvas c, Size s) {
    const rings = 16;
    final ctr = Offset(s.width / 2, s.height / 2);
    final r = s.width / 2;
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.7
      ..color = color;
    for (int i = 0; i < rings; i++) {
      final t = rings == 1 ? 0.0 : i / (rings - 1);
      final rr = r * (innerFrac + (0.97 - innerFrac) * t);
      if (rr > 0) c.drawCircle(ctr, rr, p);
    }
  }

  @override
  bool shouldRepaint(covariant _GroovePainter o) =>
      o.color != color || o.innerFrac != innerFrac;
}

class _ReelPainter extends CustomPainter {
  _ReelPainter({required this.tape, required this.hub});
  final Color tape;
  final Color hub;

  @override
  void paint(Canvas c, Size s) {
    final ctr = Offset(s.width / 2, s.height / 2);
    final r = s.width / 2;
    c.drawCircle(ctr, r, Paint()..color = tape);
    c.drawCircle(
        ctr, r * 0.9, Paint()..color = const Color(0xFF2A2A32));
    c.drawCircle(ctr, r * 0.42, Paint()..color = hub);
    final spoke = Paint()
      ..color = tape
      ..strokeWidth = r * 0.14
      ..strokeCap = StrokeCap.round;
    for (int i = 0; i < 6; i++) {
      final a = i * math.pi / 3;
      final dir = Offset(math.cos(a), math.sin(a));
      c.drawLine(ctr + dir * (r * 0.12), ctr + dir * (r * 0.42), spoke);
    }
    c.drawCircle(ctr, r * 0.1, Paint()..color = tape);
  }

  @override
  bool shouldRepaint(covariant _ReelPainter o) =>
      o.tape != tape || o.hub != hub;
}

class _TonearmPainter extends CustomPainter {
  _TonearmPainter({
    required this.metal,
    required this.joint,
    required this.accent,
    this.edge = const Color(0x59000000),
  });
  final Color metal;
  final Color joint;
  final Color accent;
  // Outline + soft cast shadow so the arm stands out on any background.
  final Color edge;

  @override
  void paint(Canvas c, Size s) {
    final side = s.width;
    // Pivot sits a little below the top edge so neither the base nor the
    // counterweight (which points up when the arm rests) reaches the player's
    // header icons above the disc.
    final pivot = Offset(side * 0.89, side * 0.17);
    final head = Offset(side * 0.43, side * 0.30);
    final d = head - pivot;
    final len = d.distance;
    final u = len == 0 ? const Offset(0, 0) : d / len;

    // Cast shadow, then a thin dark outline under every metal part.
    final sh = Offset(side * 0.012, side * 0.022);
    final shadow = Paint()
      ..color = edge.withValues(alpha: edge.a * 0.5)
      ..strokeWidth = side * 0.04
      ..strokeCap = StrokeCap.round
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, side * 0.012);
    c.drawLine(pivot + sh, head + sh, shadow);
    c.drawCircle(pivot + sh, side * 0.085, shadow..style = PaintingStyle.fill);
    final rim = side * 0.012;
    final outline = Paint()
      ..color = edge
      ..strokeWidth = side * 0.035 + rim
      ..strokeCap = StrokeCap.round;
    c.drawLine(pivot, head, outline);
    c.drawCircle(pivot, side * 0.085 + rim / 2, Paint()..color = edge);
    c.drawCircle(head, side * 0.042 + rim / 2, Paint()..color = edge);
    // Arm shaft.
    c.drawLine(
      pivot,
      head,
      Paint()
        ..color = metal
        ..strokeWidth = side * 0.035
        ..strokeCap = StrokeCap.round,
    );
    // Counterweight stub behind the pivot.
    final back = pivot - u * (side * 0.10);
    c.drawLine(
      pivot,
      back,
      Paint()
        ..color = joint
        ..strokeWidth = side * 0.06
        ..strokeCap = StrokeCap.round,
    );
    // Pivot base.
    c.drawCircle(pivot, side * 0.085, Paint()..color = metal);
    c.drawCircle(pivot, side * 0.05, Paint()..color = joint);
    c.drawCircle(pivot, side * 0.022, Paint()..color = accent);
    // Headshell.
    c.drawCircle(head, side * 0.042, Paint()..color = metal);
    final perp = Offset(-u.dy, u.dx);
    c.drawLine(
      head + perp * (side * 0.045),
      head - perp * (side * 0.045),
      Paint()
        ..color = edge
        ..strokeWidth = side * 0.03 + rim
        ..strokeCap = StrokeCap.round,
    );
    c.drawLine(
      head + perp * (side * 0.045),
      head - perp * (side * 0.045),
      Paint()
        ..color = metal
        ..strokeWidth = side * 0.03
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _TonearmPainter o) =>
      o.metal != metal ||
      o.joint != joint ||
      o.accent != accent ||
      o.edge != edge;
}

/// Pulse: a calm centre coin with sonar rings that emanate only while playing.
class _PulseDisc extends StatefulWidget {
  const _PulseDisc({
    required this.side,
    required this.accent,
    required this.scheme,
    required this.isDark,
    required this.playing,
    required this.artBuilder,
  });

  final double side;
  final Color accent;
  final ColorScheme scheme;
  final bool isDark;
  final bool playing;
  final Widget Function(double diameter, [Color? noteColor]) artBuilder;

  @override
  State<_PulseDisc> createState() => _PulseDiscState();
}

class _PulseDiscState extends State<_PulseDisc>
    with SingleTickerProviderStateMixin {
  AnimationController? _cMade;
  AnimationController get _c =>
      _cMade ??= (AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1800)));

  @override
  void initState() {
    super.initState();
    if (widget.playing) _c.repeat();
  }

  @override
  void didUpdateWidget(covariant _PulseDisc old) {
    super.didUpdateWidget(old);
    if (widget.playing && !_c.isAnimating) {
      _c.repeat();
    } else if (!widget.playing && _c.isAnimating) {
      _c.stop();
    }
  }

  @override
  void dispose() {
    _cMade?.dispose(); // never made → nothing to stop
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final side = widget.side;
    final accent = widget.accent;
    final artD = side * 0.5;
    return SizedBox(
      width: side,
      height: side,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: AnimatedOpacity(
              opacity: widget.playing ? 1 : 0,
              duration: Motion.standard,
              child: AnimatedBuilder(
                animation: _c,
                builder: (_, _) => CustomPaint(
                  painter: _PulseRingsPainter(
                      progress: _c.value, accent: accent, innerFrac: 0.5),
                ),
              ),
            ),
          ),
          Container(
            width: artD,
            height: artD,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                center: const Alignment(-0.3, -0.4),
                radius: 0.95,
                colors: [
                  Color.lerp(accent, Colors.white, 0.45)!,
                  accent,
                  Color.lerp(accent, Colors.black, 0.35)!,
                ],
                stops: const [0.0, 0.55, 1.0],
              ),
              border: Border.all(
                  color: Colors.white.withValues(alpha: widget.isDark ? 0.14 : 0.4),
                  width: 1.4),
              boxShadow: [
                BoxShadow(
                    color: accent.withValues(alpha: widget.playing ? 0.5 : 0.3),
                    blurRadius: Depth.xl,
                    spreadRadius: 1),
              ],
            ),
            child: ClipOval(child: Center(child: widget.artBuilder(artD * 0.9))),
          ),
        ],
      ),
    );
  }
}

class _PulseRingsPainter extends CustomPainter {
  _PulseRingsPainter(
      {required this.progress, required this.accent, required this.innerFrac});
  final double progress;
  final Color accent;
  final double innerFrac;
  static const int _n = 3;

  @override
  void paint(Canvas c, Size s) {
    final ctr = Offset(s.width / 2, s.height / 2);
    final rMax = s.width / 2;
    for (int i = 0; i < _n; i++) {
      final t = (progress + i / _n) % 1.0;
      final r = rMax * (innerFrac + (1.0 - innerFrac) * t);
      final op = (1.0 - t) * 0.5;
      if (op <= 0) continue;
      c.drawCircle(
        ctr,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = rMax * 0.02 * (1.0 - t * 0.5)
          ..color = accent.withValues(alpha: op),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _PulseRingsPainter o) =>
      o.progress != progress ||
      o.accent != accent ||
      o.innerFrac != innerFrac;
}

/// Heartbeat: a glossy heart that beats a gentle lub-dub while the song plays,
/// sending soft heart-shaped echoes outward; it rests still when paused.
class _HeartbeatDisc extends StatefulWidget {
  const _HeartbeatDisc({
    required this.side,
    required this.accent,
    required this.isDark,
    required this.playing,
    required this.artBuilder,
  });

  final double side;
  final Color accent;
  final bool isDark;
  final bool playing;
  final Widget Function(double diameter, [Color? noteColor]) artBuilder;

  @override
  State<_HeartbeatDisc> createState() => _HeartbeatDiscState();
}

class _HeartbeatDiscState extends State<_HeartbeatDisc>
    with SingleTickerProviderStateMixin {
  // ~70 bpm — a resting heart, calm rather than frantic.
  AnimationController? _cMade;
  AnimationController get _c =>
      _cMade ??= (AnimationController(
      vsync: this, duration: const Duration(milliseconds: 860)));

  @override
  void initState() {
    super.initState();
    if (widget.playing) _c.repeat();
  }

  @override
  void didUpdateWidget(covariant _HeartbeatDisc old) {
    super.didUpdateWidget(old);
    if (widget.playing && !_c.isAnimating) {
      _c.repeat();
    } else if (!widget.playing && _c.isAnimating) {
      _c.stop();
    }
  }

  @override
  void dispose() {
    _cMade?.dispose(); // never made → nothing to stop
    super.dispose();
  }

  // Two quick bumps per cycle: lub (strong) then dub (softer).
  static double _beat(double t) {
    double g(double m, double w) => math.exp(-math.pow((t - m) / w, 2));
    return g(0.10, 0.055) + 0.6 * g(0.30, 0.055);
  }

  @override
  Widget build(BuildContext context) {
    final side = widget.side;
    final accent = widget.accent;
    final hs = side * 0.80;
    final artD = hs * 0.40;
    return SizedBox(
      width: side,
      height: side,
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, child) {
          final t = _c.value;
          final b = widget.playing ? _beat(t) : 0.0;
          return Stack(
            alignment: Alignment.center,
            clipBehavior: Clip.none,
            children: [
              if (widget.playing)
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _HeartEchoPainter(
                          progress: t, accent: accent, baseFrac: 0.80),
                    ),
                  ),
                ),
              Transform.scale(scale: 1.0 + 0.07 * b, child: child),
            ],
          );
        },
        child: SizedBox(
          width: hs,
          height: hs,
          child: Stack(
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _HeartPainter(accent: accent, isDark: widget.isDark),
                ),
              ),
              Positioned(
                left: (hs - artD) / 2,
                top: hs * 0.43 - artD / 2,
                child: Container(
                  width: artD,
                  height: artD,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Color.lerp(accent, Colors.black, 0.35),
                    border: Border.all(
                        color: Colors.white.withValues(alpha: 0.30), width: 1.2),
                    boxShadow: [
                      BoxShadow(
                          color: Colors.black.withValues(alpha: 0.25),
                          blurRadius: Depth.sm,
                          offset: const Offset(0, 3)),
                    ],
                  ),
                  child: ClipOval(
                      child: Center(child: widget.artBuilder(artD * 0.92))),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Heart outline in a unit box, scaled to [s].
Path _heartPath(Size s, {double inset = 0}) {
  final w = s.width - inset * 2, h = s.height - inset * 2;
  Offset p(double x, double y) => Offset(inset + x * w, inset + y * h);
  final a = p(0.5, 0.94);
  final path = Path()..moveTo(a.dx, a.dy);
  void cub(double x1, double y1, double x2, double y2, double x3, double y3) {
    final c1 = p(x1, y1), c2 = p(x2, y2), e = p(x3, y3);
    path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, e.dx, e.dy);
  }

  cub(0.14, 0.68, 0.0, 0.46, 0.0, 0.30);
  cub(0.0, 0.13, 0.13, 0.04, 0.28, 0.04);
  cub(0.39, 0.04, 0.47, 0.11, 0.5, 0.20);
  cub(0.53, 0.11, 0.61, 0.04, 0.72, 0.04);
  cub(0.87, 0.04, 1.0, 0.13, 1.0, 0.30);
  cub(1.0, 0.46, 0.86, 0.68, 0.5, 0.94);
  return path..close();
}

class _HeartPainter extends CustomPainter {
  _HeartPainter({required this.accent, required this.isDark});
  final Color accent;
  final bool isDark;

  @override
  void paint(Canvas c, Size s) {
    final path = _heartPath(s);
    c.drawShadow(path, accent.withValues(alpha: 0.9), s.width * 0.06, false);
    final rect = Offset.zero & s;
    c.drawPath(
      path,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.35, -0.45),
          radius: 1.05,
          colors: [
            Color.lerp(accent, Colors.white, 0.50)!,
            accent,
            Color.lerp(accent, Colors.black, 0.45)!,
          ],
          stops: const [0.0, 0.5, 1.0],
        ).createShader(rect),
    );
    // Glossy highlight on the upper-left lobe.
    c.save();
    c.clipPath(path);
    c.drawOval(
      Rect.fromLTWH(s.width * 0.10, s.height * 0.08, s.width * 0.30,
          s.height * 0.18),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.white.withValues(alpha: 0.45),
            Colors.white.withValues(alpha: 0.0),
          ],
        ).createShader(Rect.fromLTWH(
            s.width * 0.10, s.height * 0.08, s.width * 0.30, s.height * 0.18)),
    );
    c.restore();
    c.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = Colors.white.withValues(alpha: isDark ? 0.16 : 0.38),
    );
  }

  @override
  bool shouldRepaint(covariant _HeartPainter o) =>
      o.accent != accent || o.isDark != isDark;
}

class _HeartEchoPainter extends CustomPainter {
  _HeartEchoPainter(
      {required this.progress, required this.accent, required this.baseFrac});
  final double progress;
  final Color accent;
  final double baseFrac;

  @override
  void paint(Canvas c, Size s) {
    // One echo per beat, starting on the "lub".
    final t = ((progress - 0.10) % 1.0);
    final op = (1.0 - t) * 0.45;
    if (op <= 0.01) return;
    final f = baseFrac + (1.0 - baseFrac) * 0.95 * t;
    final hs = s.width * f;
    c.save();
    c.translate((s.width - hs) / 2, (s.height - hs) / 2);
    c.drawPath(
      _heartPath(Size(hs, hs)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = s.width * 0.012 * (1.0 - t * 0.5)
        ..color = accent.withValues(alpha: op),
    );
    c.restore();
  }

  @override
  bool shouldRepaint(covariant _HeartEchoPainter o) =>
      o.progress != progress || o.accent != accent || o.baseFrac != baseFrac;
}

/// Equalizer: the art sits in a coin ringed by radial level bars that dance
/// while playing (and slowly turn with the disc), settling to calm stubs when
/// paused.
class _EqualizerDisc extends StatefulWidget {
  const _EqualizerDisc({
    required this.side,
    required this.accent,
    required this.isDark,
    required this.spin,
    required this.playing,
    required this.artBuilder,
  });

  final double side;
  final Color accent;
  final bool isDark;
  final Animation<double> spin;
  final bool playing;
  final Widget Function(double diameter, [Color? noteColor]) artBuilder;

  @override
  State<_EqualizerDisc> createState() => _EqualizerDiscState();
}

class _EqualizerDiscState extends State<_EqualizerDisc>
    with SingleTickerProviderStateMixin {
  AnimationController? _cMade;
  AnimationController get _c =>
      _cMade ??= (AnimationController(
      vsync: this, duration: const Duration(seconds: 4)));

  @override
  void initState() {
    super.initState();
    if (widget.playing) _c.repeat();
  }

  @override
  void didUpdateWidget(covariant _EqualizerDisc old) {
    super.didUpdateWidget(old);
    if (widget.playing && !_c.isAnimating) {
      _c.repeat();
    } else if (!widget.playing && _c.isAnimating) {
      _c.stop();
    }
  }

  @override
  void dispose() {
    _cMade?.dispose(); // never made → nothing to stop
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final side = widget.side;
    final accent = widget.accent;
    final artD = side * 0.54;
    return SizedBox(
      width: side,
      height: side,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: widget.playing ? 1.0 : 0.0),
                duration: Motion.slow,
                curve: Curves.easeOutCubic,
                builder: (_, energy, _) => AnimatedBuilder(
                  animation: Listenable.merge([_c, widget.spin]),
                  builder: (_, _) => CustomPaint(
                    painter: _EqRingPainter(
                      time: _c.value,
                      turn: widget.spin.value,
                      energy: energy,
                      accent: accent,
                      innerFrac: 0.62,
                    ),
                  ),
                ),
              ),
            ),
          ),
          Container(
            width: artD,
            height: artD,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                center: const Alignment(-0.3, -0.4),
                radius: 0.95,
                colors: [
                  Color.lerp(accent, Colors.white, 0.40)!,
                  accent,
                  Color.lerp(accent, Colors.black, 0.40)!,
                ],
                stops: const [0.0, 0.55, 1.0],
              ),
              border: Border.all(
                  color:
                      Colors.white.withValues(alpha: widget.isDark ? 0.14 : 0.4),
                  width: 1.4),
              boxShadow: [
                BoxShadow(
                    color: accent.withValues(alpha: widget.playing ? 0.45 : 0.25),
                    blurRadius: Depth.xl,
                    spreadRadius: 1),
              ],
            ),
            child: ClipOval(child: Center(child: widget.artBuilder(artD * 0.9))),
          ),
        ],
      ),
    );
  }
}

class _EqRingPainter extends CustomPainter {
  _EqRingPainter({
    required this.time,
    required this.turn,
    required this.energy,
    required this.accent,
    required this.innerFrac,
  });
  final double time; // 0..1 looping
  final double turn; // disc spin 0..1
  final double energy; // 0 paused .. 1 playing
  final Color accent;
  final double innerFrac;
  static const int _n = 44;

  @override
  void paint(Canvas c, Size s) {
    final ctr = Offset(s.width / 2, s.height / 2);
    final rMax = s.width / 2;
    final r0 = rMax * innerFrac;
    final room = rMax * 0.97 - r0;
    final hot = Color.lerp(accent, Colors.white, 0.45)!;
    final p = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = rMax * 2 * math.pi * innerFrac / _n * 0.48;
    final ph = time * 2 * math.pi;
    for (int i = 0; i < _n; i++) {
      // Loop-safe "random" levels: integer-frequency sines of the cycle.
      final lvl = (0.5 +
                  0.30 * math.sin(ph * 3 + i * 1.7) +
                  0.20 * math.sin(ph * 5 + i * 0.9 + 1.3) +
                  0.15 * math.sin(ph * 2 - i * 2.3))
              .clamp(0.0, 1.0)
              .toDouble();
      final h = room * (0.10 + 0.90 * lvl * energy);
      final a = (i / _n + turn) * 2 * math.pi - math.pi / 2;
      final dir = Offset(math.cos(a), math.sin(a));
      final start = ctr + dir * (r0 + p.strokeWidth * 0.6);
      p.color = Color.lerp(accent, hot, lvl * energy)!
          .withValues(alpha: 0.45 + 0.5 * (energy * lvl + (1 - energy) * 0.2));
      c.drawLine(start, start + dir * h, p);
    }
  }

  @override
  bool shouldRepaint(covariant _EqRingPainter o) =>
      o.time != time ||
      o.turn != turn ||
      o.energy != energy ||
      o.accent != accent ||
      o.innerFrac != innerFrac;
}

// ── Style picker ──────────────────────────────────────────────────────────

/// Bottom sheet letting the user pick (and live-preview) the disc style.
///
/// [art] / [spin] / [playing] come from the player, so every sample shows
/// the song playing now and the chosen one turns with the music.
Future<void> showPlayerStyleSheet(BuildContext context,
    {required Color accent,
    Widget Function(double diameter, [Color? noteColor])? art,
    Animation<double>? spin,
    bool playing = true,
    bool together = false}) {
  final scheme = Theme.of(context).colorScheme;
  return showAdaptiveSheet<void>(
    context: context,
    isScrollControlled: true,
    useRootNavigator: true,
    backgroundColor: scheme.surface,
    constraints: const BoxConstraints(maxWidth: 640),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
    ),
    builder: (_) => _PlayerStyleSheet(
        accent: accent,
        art: art,
        spin: spin,
        playing: playing,
        together: together),
  );
}

class _PlayerStyleSheet extends StatefulWidget {
  const _PlayerStyleSheet(
      {required this.accent,
      this.art,
      this.spin,
      this.playing = true,
      this.together = false});
  final Color accent;
  final bool together;
  final Widget Function(double diameter, [Color? noteColor])? art;
  final Animation<double>? spin;
  final bool playing;
  @override
  State<_PlayerStyleSheet> createState() => _PlayerStyleSheetState();
}

class _PlayerStyleSheetState extends State<_PlayerStyleSheet> {
  static const _still = AlwaysStoppedAnimation<double>(0.0);

  /// The sample under the mouse (desktop) — it turns, to preview the motion.
  PlayerDiscStyle? _hovered;

  /// The sample being held — shown big over the sheet until let go.
  PlayerDiscStyle? _trying;

  Widget _smartRow(String title, String sub, bool on,
      ValueChanged<bool> onChanged, ColorScheme scheme) {
    return InkWell(
      borderRadius: BorderRadius.circular(Radii.md),
      onTap: () => onChanged(!on),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface)),
                  Text(sub,
                      style: TextStyle(
                          fontSize: 11.5, color: scheme.onSurfaceVariant)),
                ]),
          ),
          Switch(
            value: on,
            activeTrackColor: widget.accent,
            onChanged: onChanged,
          ),
        ]),
      ),
    );
  }

  Widget _smart(ColorScheme scheme) {
    final c = PlayerStyleController.instance;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 18),
      Text('Smart looks',
          style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: scheme.onSurfaceVariant)),
      const SizedBox(height: 4),
      _smartRow(
          'Duet when listening together',
          'Your person on the second record, back to your look after.',
          c.duetTogether,
          c.setDuetTogether,
          scheme),
      _smartRow(
          'New look each song',
          c.newLook && [for (final s in PlayerDiscStyle.values) if (c.isFav(s)) s].length >= 2
              ? 'Each song draws one of your ♡ looks.'
              : 'Each song gets another look — ♡ two or more to choose from.',
          c.newLook,
          c.setNewLook,
          scheme),
      _smartRow(
          'Match my day',
          'Sunset in the evening, Aura late at night, Boombox on weekend afternoons.',
          c.matchDay,
          c.setMatchDay,
          scheme),
    ]);
  }

  Widget _tryOverlay(ColorScheme scheme, bool isDark) {
    final st = _trying;
    return IgnorePointer(
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 180),
        child: st == null
            ? const SizedBox.shrink()
            : Container(
                key: ValueKey(st),
                color: scheme.surface.withValues(alpha: 0.92),
                alignment: Alignment.center,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  SizedBox(
                    width: 230,
                    height: 230,
                    child: PlayerDisc(
                      style: st,
                      side: 230,
                      accent: widget.accent,
                      scheme: scheme,
                      isDark: isDark,
                      spin: widget.spin ?? _still,
                      playing: widget.playing,
                      artBuilder: widget.art ?? _note,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(st.label,
                      style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: scheme.onSurface)),
                  const SizedBox(height: 4),
                  Text('Let go to keep yours · tap it to apply',
                      style: TextStyle(
                          fontSize: 12.5, color: scheme.onSurfaceVariant)),
                ]),
              ),
      ),
    );
  }

  Widget _note(double d, [Color? c]) => Center(
        child: Icon(Icons.music_note_rounded,
            size: d * 0.42, color: c ?? Colors.white.withValues(alpha: 0.9)),
      );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    return AnimatedBuilder(
      animation: PlayerStyleController.instance,
      builder: (context, _) {
        final ctl = PlayerStyleController.instance;
        final current = ctl.style;
        final shown = ctl.shownFor(together: widget.together);
        final why = ctl.reasonFor(together: widget.together);
        return ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.86),
          child: SafeArea(
          top: false,
          child: Stack(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Row(
                  children: [
                    Icon(Icons.album_rounded, color: widget.accent),
                    const SizedBox(width: 8),
                    Text('Player style',
                        style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface)),
                  ],
                ),
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Tap to apply · hold to try · ♡ your favourites',
                    style:
                        TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
                  ),
                ),
                const SizedBox(height: 12),
                // Colours: from the song's cover, or always my theme.
                _ColourChoice(
                  coverOn: PlayerStyleController.instance.coverColours,
                  accent: widget.accent,
                  onChanged: PlayerStyleController.instance.setCoverColours,
                ),
                // The player is showing another look right now — say why.
                if (why != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Row(children: [
                      Icon(Icons.auto_awesome_rounded,
                          size: 15, color: widget.accent),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text('Showing ${shown.label} · $why',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: scheme.onSurfaceVariant)),
                      ),
                    ]),
                  ),
                const SizedBox(height: 14),
                Flexible(
                  child: CustomScrollView(
                    shrinkWrap: true,
                    slivers: [
                      SliverGrid(
                        gridDelegate:
                            const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 190,
                          mainAxisSpacing: 14,
                          crossAxisSpacing: 14,
                          childAspectRatio: 0.82,
                        ),
                        delegate: SliverChildListDelegate([
                          for (final st in PlayerDiscStyle.values)
                            _styleCard(st, st == current, scheme, isDark),
                        ]),
                      ),
                      SliverToBoxAdapter(child: _smart(scheme)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Positioned.fill(child: _tryOverlay(scheme, isDark)),
          ]),
        ),
        );
      },
    );
  }

  Widget _styleCard(PlayerDiscStyle st, bool selected, ColorScheme scheme,
      bool isDark) {
    final accent = widget.accent;
    final locked = PlayerStyleController.instance.isLocked(st);
    // The chosen sample (and the one hovered) turns with the music.
    final moving = !locked && (selected || _hovered == st);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = st),
      onExit: (_) {
        if (_hovered == st) setState(() => _hovered = null);
      },
      child: GestureDetector(
      onTap: () {
        if (locked) {
          // A toast sits above the sheet / card (a snackbar hid behind it).
          final d = PlayerStyleController.instance.streakDays;
          showToast(
              context,
              d > 0
                  ? '$d of ${PlayerStyleController.anniversaryDays} days in tune 🔥 Keep listening together in Our Space'
                  : 'Reach a ${PlayerStyleController.anniversaryDays}-day streak in Our Space to unlock this disc 🔥',
              duration: const Duration(seconds: 3));
          return;
        }
        PlayerStyleController.instance.setStyle(st);
      },
      // Hold to try it big; let go and nothing changes.
      onLongPressStart: (_) => setState(() => _trying = st),
      onLongPressEnd: (_) => setState(() => _trying = null),
      onLongPressCancel: () => setState(() => _trying = null),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(Radii.xl),
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.alphaBlend(
                  accent.withValues(alpha: isDark ? 0.20 : 0.12),
                  scheme.surfaceContainerHighest),
              scheme.surface,
            ],
          ),
          border: Border.all(
            color: selected
                ? accent
                : scheme.outlineVariant.withValues(alpha: 0.4),
            width: selected ? 2 : 1,
          ),
          boxShadow: selected
              ? [
                  BoxShadow(
                      color: accent.withValues(alpha: 0.3),
                      blurRadius: Depth.md,
                      spreadRadius: 1),
                ]
              : null,
        ),
        child: Column(
          children: [
            Expanded(
              child: Stack(
                children: [
                  Center(
                    child: Opacity(
                      opacity: locked ? 0.45 : 1.0,
                      child: SizedBox(
                        width: 108,
                        height: 108,
                        child: PlayerDisc(
                          style: st,
                          side: 108,
                          accent: accent,
                          scheme: scheme,
                          isDark: isDark,
                          spin: moving ? (widget.spin ?? _still) : _still,
                          playing: moving ? widget.playing : true,
                          // The song playing now, so you see YOUR song in
                          // each look (a note while nothing plays).
                          artBuilder: locked ? _note : (widget.art ?? _note),
                        ),
                      ),
                    ),
                  ),
                  if (!locked)
                    Positioned(
                      top: 4,
                      right: 4,
                      child: IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: PlayerStyleController.instance.isFav(st)
                            ? 'Remove from favourites'
                            : 'Favourite',
                        onPressed: () =>
                            PlayerStyleController.instance.toggleFav(st),
                        icon: Icon(
                          PlayerStyleController.instance.isFav(st)
                              ? Icons.favorite_rounded
                              : Icons.favorite_border_rounded,
                          size: 18,
                          color: PlayerStyleController.instance.isFav(st)
                              ? widget.accent
                              : scheme.onSurfaceVariant
                                  .withValues(alpha: 0.6),
                        ),
                      ),
                    ),
                  if (locked)
                    Positioned(
                      top: 10,
                      right: 10,
                      child: Container(
                        padding: const EdgeInsets.all(5),
                        decoration: BoxDecoration(
                          color: scheme.surface.withValues(alpha: 0.85),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(Icons.lock_rounded,
                            size: 14, color: scheme.onSurfaceVariant),
                      ),
                    ),
                  if (selected)
                    Positioned(
                      top: 10,
                      left: 10,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: accent,
                          borderRadius: BorderRadius.circular(Radii.xl),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.check_rounded,
                                size: 14, color: readableOn(accent)),
                            SizedBox(width: 4),
                            Text('Applied',
                                style: TextStyle(
                                    color: readableOn(accent),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700)),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.only(bottom: locked ? 6 : 12, top: 2),
              child: Text(
                st.label,
                style: TextStyle(
                    fontWeight:
                        selected ? FontWeight.w700 : FontWeight.w600,
                    color: scheme.onSurface),
              ),
            ),
            if (locked)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
                child: Builder(builder: (_) {
                  // How close the bond is: "12 of 30 days" + a thin bar.
                  const goal = PlayerStyleController.anniversaryDays;
                  final d = PlayerStyleController.instance.streakDays
                      .clamp(0, goal);
                  return Column(children: [
                    Text(d > 0 ? '$d of $goal days' : '$goal-day streak',
                        style: TextStyle(
                            fontSize: 10.5,
                            color: scheme.onSurfaceVariant)),
                    if (d > 0) ...[
                      const SizedBox(height: 4),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: LinearProgressIndicator(
                          value: d / goal,
                          minHeight: 3,
                          color: kAnniversaryGold,
                          backgroundColor: kAnniversaryGold
                              .withValues(alpha: 0.2),
                        ),
                      ),
                    ],
                  ]);
                }),
              ),
          ],
        ),
      ),
      ),
    );
  }
}

/// "Colours: Cover | My theme" — two soft pills, the chosen one filled.
class _ColourChoice extends StatelessWidget {
  const _ColourChoice(
      {required this.coverOn, required this.accent, required this.onChanged});
  final bool coverOn;
  final Color accent;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget pill(bool cover, IconData icon, String label) {
      final on = coverOn == cover;
      return Expanded(
        child: GestureDetector(
          onTap: () => onChanged(cover),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 10),
            decoration: BoxDecoration(
              color: on
                  ? accent.withValues(alpha: 0.14)
                  : scheme.surfaceContainerHighest.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                  color: on
                      ? accent.withValues(alpha: 0.55)
                      : scheme.outlineVariant.withValues(alpha: 0.5)),
            ),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, size: 16, color: on ? accent : scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Flexible(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: on ? FontWeight.w800 : FontWeight.w600,
                        color: on ? scheme.onSurface : scheme.onSurfaceVariant)),
              ),
            ]),
          ),
        ),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Colours',
          style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: scheme.onSurfaceVariant)),
      const SizedBox(height: 6),
      Row(children: [
        pill(true, Icons.palette_rounded, 'From the cover'),
        const SizedBox(width: 8),
        pill(false, Icons.brush_rounded, 'My theme'),
      ]),
      const SizedBox(height: 4),
      Text(
          coverOn
              ? 'Now Playing glows in each song cover\'s colour.'
              : 'Now Playing keeps your theme colour — covers still show.',
          style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant)),
    ]);
  }
}
