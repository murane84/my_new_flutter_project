import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData;
import 'package:shared_preferences/shared_preferences.dart';

import '../data/glow_cards.dart';
import '../services/aluta_mood.dart';
import '../services/song_insights.dart';
import '../services/account_prefs.dart';
import 'heart_burst.dart';
import 'section_switch.dart';
import '../screens/api_service.dart';
import '../screens/stories/quick_status_sheet.dart';
import '../services/haptics.dart';
import 'slide_track.dart';
import '../utils/motion.dart';
import '../utils/smooth_wheel.dart';
import '../utils/radii.dart';
import '../utils/depth.dart';

int _glowDaySeed() {
  final d = DateTime.now();
  return d.year * 1000 + d.difference(DateTime(d.year)).inDays;
}

/// Today's glow — chosen once per day (by the time of day and the feeling
/// you last gave a song when first asked), then kept all day so the morning
/// card and the feed always agree.
String? _glowTodayDay;
GlowCard? _glowTodayCard;
const _glowTodayKey = 'glow_today_v1'; // "y-m-d|cardId"

/// Restore today's pick saved by an earlier session (call before showing).
Future<void> loadGlowToday() async {
  try {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_glowTodayKey);
    if (raw == null) return;
    final parts = raw.split('|');
    if (parts.length != 2 || parts[0] != _glowDayKey()) return;
    for (final c in glowCards) {
      if (c.id == parts[1]) {
        _glowTodayDay = parts[0];
        _glowTodayCard = c;
      }
    }
  } catch (_) {}
}

String _glowDayKey() {
  final d = DateTime.now();
  return '${d.year}-${d.month}-${d.day}';
}

GlowCard glowToday() {
  final day = _glowDayKey();
  if (_glowTodayDay == day && _glowTodayCard != null) return _glowTodayCard!;
  final c = _pickGlowToday();
  _glowTodayDay = day;
  _glowTodayCard = c;
  SharedPreferences.getInstance()
      .then((p) => p.setString(_glowTodayKey, '$day|${c.id}'))
      .catchError((_) => false);
  return c;
}

GlowCard _pickGlowToday() {
  final f = SongInsights.instance.lastFeel;
  final byFeel = switch (f) {
    SongFeel.missing => ['missing', 'steady'],
    SongFeel.love => ['admire', 'close'],
    SongFeel.hyped => ['new', 'team'],
    SongFeel.calm => ['calm'],
    SongFeel.hurting => ['repair', 'calm'],
    null => <String>[],
  };
  final byMoment = switch (AlutaMood.moment) {
    AlutaMoment.dawn || AlutaMoment.morning => ['gratitude', 'new'],
    AlutaMoment.afternoon => ['team', 'close'],
    AlutaMoment.evening => ['close', 'repair'],
    AlutaMoment.night => ['calm', 'steady'],
  };
  final want = [...byFeel, ...byMoment];
  final pool = glowCards
      .where((c) => c.kind != GlowKind.healthy && c.tags.any(want.contains))
      .toList();
  final list = pool.isEmpty ? glowCards : pool;
  return list[_glowDaySeed() % list.length];
}

/// "For you two" — the SAME together/insight card on both partners' phones
/// today (seeded by the pair + the date). Null without a partner.
GlowCard? glowForUs() {
  final pair = SongBridge.instance.pairSeed?.call();
  if (pair == null) return null;
  final pool = glowCards
      .where((c) => c.kind == GlowKind.together || c.kind == GlowKind.insight)
      .toList();
  return pool[(pair + _glowDaySeed() * 31) % pool.length];
}

/// GLOW — the third friend-page layer: a calm feed of love writing, research
/// -inspired insights, small things to try together, and healthy-love care.
/// A "Today's glow" card leads (picked by the date, the time of day and the
/// feeling you last gave a song), then the rest of the pack, shuffled fresh
/// each day. Save ♡ what speaks to you; send any card to your partner.
/// Bundled and on-device — no server. Encouragement, not therapy.
/// From this width Glow lays out as a menu column beside its cards.
const double kGlowWideMin = 760;
const double kGlowMenuWidth = 250;

/// Bumped by Home when the lit Glow pill is tapped again → back to the top.
final ValueNotifier<int> glowScrollTopRequest = ValueNotifier<int>(0);

class GlowFeed extends StatefulWidget {
  const GlowFeed({super.key});

  @override
  State<GlowFeed> createState() => _GlowFeedState();
}

enum _Filter { all, quotes, insights, together, healthy, saved }

class _GlowFeedState extends State<GlowFeed> {
  static const _savedKey = 'glow_saved_v1';
  Set<String> _saved = {};
  _Filter _filter = _Filter.all;
  final ScrollController _scroll = SmoothWheelController();

  void _toTop() {
    if (_scroll.hasClients) {
      _scroll.animateTo(0,
          duration: Motion.slow,
          curve: Curves.easeOutCubic);
    }
  }

  @override
  void dispose() {
    glowScrollTopRequest.removeListener(_toTop);
    _scroll.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    glowScrollTopRequest.addListener(_toTop);
    SharedPreferences.getInstance().then((p) {
      if (!mounted) return;
      setState(() => _saved = (p.getStringList(_savedKey) ?? const []).toSet());
    }).catchError((_) {});
    Future.wait([SongInsights.instance.load(), loadGlowToday()]).then((_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _toggleSave(GlowCard c) async {
    Haptics.selectionClick();
    if (!_saved.contains(c.id)) HeartBurst.fromTap(context);
    setState(() {
      if (!_saved.remove(c.id)) _saved.add(c.id);
    });
    try {
      final p = await SharedPreferences.getInstance();
      await p.setStringList(_savedKey, _saved.toList());
    } catch (_) {}
    AccountPrefs.touch();
  }

  String _shareText(GlowCard c) => glowShareText(c);

  /// A Glow card → my text status, on Glow's own warm rose → gold, so my
  /// circle gets the words that moved me today. One tap; "Your story" shows
  /// Posting… → Posted ✓ like every post.
  Future<void> _shareAsStatus(GlowCard c) async {
    Haptics.selectionClick();
    final pick = await pickStatusColours(context,
        kind: QuickStatusKind.text, text: _shareText(c));
    if (pick == null || !mounted) return;
    final m = ScaffoldMessenger.maybeOf(context);
    m?.showSnackBar(const SnackBar(
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: 2),
        content: Text('Posting as your status…')));
    final res = await ApiService().createStory(
        kind: 'text',
        caption: pick.text,
        background: pick.background);
    if (!mounted) return;
    m?.hideCurrentSnackBar();
    m?.showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(res != null
            ? 'Posted ✓ — it’s on “Your story” in Circle'
            : 'Couldn’t post it — check your connection and try again')));
  }

  void _send(GlowCard c) {
    final b = SongBridge.instance;
    final partner = b.partnerName?.call();
    if (partner != null && partner.isNotEmpty && b.messagePartner != null) {
      b.messagePartner!(text: _shareText(c));
      return;
    }
    Clipboard.setData(ClipboardData(text: _shareText(c)));
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text('Copied — paste it to someone you love 💞')));
  }

  // ── Daily selection ──────────────────────────────────────────────────────
  int get _daySeed => _glowDaySeed();
  GlowCard get _today => glowToday();

  List<GlowCard> get _feed {
    final today = _today;
    // A gentle, stable-per-day shuffle (no flicker on rebuild).
    final list = [...glowCards]..shuffle(math.Random(_daySeed));
    // Only "For you" shows them on top; every other filter lists them too.
    if (_filter == _Filter.all) {
      list.remove(today);
      final us = glowForUs();
      if (us != null) list.remove(us);
    }
    bool keep(GlowCard c) => switch (_filter) {
          _Filter.all => true,
          _Filter.quotes => c.kind == GlowKind.quote,
          _Filter.insights => c.kind == GlowKind.insight,
          _Filter.together => c.kind == GlowKind.together,
          _Filter.healthy => c.kind == GlowKind.healthy,
          _Filter.saved => _saved.contains(c.id),
        };
    return list.where(keep).toList();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final feed = _feed;
    final showToday = _filter == _Filter.all;
    // Wide (a computer's chat engine): Glow's menu in a column on the left,
    // the cards beside it in two columns — the room is used, not scrolled.
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= kGlowWideMin;
      final cards = _cardsView(scheme, isDark, feed, showToday,
          twoUp: wide && box.maxWidth - kGlowMenuWidth >= 640);
      if (wide) {
        return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SizedBox(width: kGlowMenuWidth, child: _sideMenu(scheme)),
          VerticalDivider(
              width: 20,
              thickness: 1,
              color: scheme.outlineVariant.withValues(alpha: 0.35)),
          Expanded(child: cards),
        ]);
      }
      // The filter chips stay pinned; only the cards scroll under them.
      return Column(children: [
        _filters(scheme),
        const SizedBox(height: 10),
        Expanded(child: cards),
      ]);
    });
  }

  /// Computers: Glow's categories as a menu column (the same choices as the
  /// phone's chips), each with a line saying what's in it.
  Widget _sideMenu(ColorScheme scheme) {
    const items = {
      _Filter.all: (Icons.auto_awesome_rounded, 'For you', "Today's glow and the rest"),
      _Filter.quotes: (Icons.format_quote_rounded, 'Quotes', 'Love, in a few words'),
      _Filter.insights: (Icons.lightbulb_rounded, 'Insights', 'What research says'),
      _Filter.together: (Icons.favorite_rounded, 'Together', 'Small things for two'),
      _Filter.healthy: (Icons.shield_rounded, 'Healthy love', 'Care for the bond'),
      _Filter.saved: (Icons.bookmark_rounded, 'Saved', 'What spoke to you'),
    };
    return ListView(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 16),
      children: [
        for (final e in items.entries)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Material(
              color: e.key == _filter
                  ? scheme.primary.withValues(alpha: 0.12)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(14),
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => _pickFilter(e.key),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                  child: Row(children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: scheme.onSurface.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: Icon(e.value.$1,
                          size: 18,
                          color: e.key == _filter
                              ? scheme.primary
                              : scheme.onSurfaceVariant),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(e.value.$2,
                              style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onSurface)),
                          const SizedBox(height: 2),
                          Text(e.value.$3,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 11.5,
                                  color: scheme.onSurfaceVariant)),
                        ],
                      ),
                    ),
                  ]),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _cardsView(ColorScheme scheme, bool isDark, List<GlowCard> feed,
      bool showToday,
      {bool twoUp = false}) {
    // Two columns when there's room: the cards alternate left and right.
    Widget cardList(List<GlowCard> cs) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final c in cs) ...[
              _card(scheme, isDark, c),
              const SizedBox(height: 10),
            ],
          ],
        );
    return Column(
      children: [
        // Changing category moves like Circle's sections: the user's chosen
        // section transition, coming from the side the new tab sits on.
        Expanded(
          child: SectionSwitch(
            forward: _filterForward,
            rippleFrom: _rippleFrom,
            child: KeyedSubtree(
              key: ValueKey('glow-${_filter.name}'),
              child: ListView(
      // Like the Circle / Harmony lists: back from a chat (or another
      // layer) lands where I'd scrolled — each category its own spot.
      key: PageStorageKey<String>('glow-list-${_filter.name}'),
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(2, 0, 2, 20),
      children: [
        if (showToday) ...[
          _todayCard(scheme, isDark, _today),
          const SizedBox(height: 14),
          if (glowForUs() case final us? when us.id != _today.id) ...[
            _forUsCard(scheme, isDark, us),
            const SizedBox(height: 14),
          ],
        ],
        if (feed.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 40),
            child: Center(
              child: Text(
                _filter == _Filter.saved
                    ? 'Tap ♡ on a card to keep it here'
                    : 'Nothing here yet',
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
            ),
          ),
        if (twoUp)
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
                child: cardList([
              for (var k = 0; k < feed.length; k += 2) feed[k],
            ])),
            const SizedBox(width: 10),
            Expanded(
                child: cardList([
              for (var k = 1; k < feed.length; k += 2) feed[k],
            ])),
          ])
        else
          for (final c in feed) ...[
            _card(scheme, isDark, c),
            const SizedBox(height: 10),
          ],
        const SizedBox(height: 8),
        _footer(scheme),
      ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Which way the last category change went (→ the new tab is further
  /// right), for the transition's direction.
  bool _filterForward = true;
  // Where a ripple starts across the top (0..1): under the tapped tab, like
  // Circle's switcher — not a fixed side.
  double? _rippleFrom;
  bool _compactTabs = false;

  void _pickFilter(_Filter f) {
    // Like Circle: the lit category again → back to For you.
    if (f == _filter) {
      if (f == _Filter.all) return;
      f = _Filter.all;
    }
    Haptics.tab();
    // The tapped tab's centre along the track: equal tabs when roomy; on a
    // phone the chosen tab is wider (flex 7 vs 3) — use the NEW layout.
    final vals = _Filter.values;
    double centre;
    if (!_compactTabs) {
      centre = (f.index + 0.5) / vals.length;
    } else {
      var before = 0.0, total = 0.0;
      for (final v in vals) {
        final w = v == f ? 7.0 : 3.0;
        if (v.index < f.index) before += w;
        total += w;
      }
      centre = (before + 3.5) / total;
    }
    setState(() {
      _filterForward = f.index > _filter.index;
      _rippleFrom = centre.clamp(0.0, 1.0);
      _filter = f;
    });
  }

  /// The categories on Aluta's one sliding bar (the same as Circle's All ·
  /// Status · Listening · Circle): a sunken track, the chosen category a lit
  /// key sliding to it. On a narrow track the chosen one opens to icon +
  /// label and the others fold to icons — all six fit, no sideways scroll.
  Widget _filters(ColorScheme scheme) {
    const tabs = {
      _Filter.all: (Icons.auto_awesome_rounded, 'For you'),
      _Filter.quotes: (Icons.format_quote_rounded, 'Quotes'),
      _Filter.insights: (Icons.lightbulb_rounded, 'Insights'),
      _Filter.together: (Icons.favorite_rounded, 'Together'),
      _Filter.healthy: (Icons.shield_rounded, 'Healthy love'),
      _Filter.saved: (Icons.bookmark_rounded, 'Saved'),
    };
    final vals = _Filter.values;
    return LayoutBuilder(builder: (context, box) {
      // Where the ripple starts (see _pickFilter) follows the same fold.
      _compactTabs = box.maxWidth / vals.length < SlideTrack.labelWidth;
      return SlideTrack(
        count: vals.length,
        selected: _filter.index,
        fold: true,
        segment: (context, i, selected, labelled, onKey) => SlideTrackSegment(
          icon: tabs[vals[i]]!.$1,
          label: tabs[vals[i]]!.$2,
          selected: selected,
          labelled: labelled,
          onKey: onKey,
          onTap: () => _pickFilter(vals[i]),
        ),
      );
    });
  }

  ({IconData icon, String label}) _kindOf(GlowKind k) => switch (k) {
        GlowKind.quote => (icon: Icons.format_quote_rounded, label: 'Quote'),
        GlowKind.insight => (icon: Icons.lightbulb_rounded, label: 'Insight'),
        GlowKind.together =>
          (icon: Icons.favorite_rounded, label: 'Try together'),
        GlowKind.healthy => (icon: Icons.shield_rounded, label: 'Healthy love'),
      };

  Widget _todayCard(ColorScheme scheme, bool isDark, GlowCard c) {
    final a = scheme.primary;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 12, 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.xl),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(a, Colors.white, isDark ? 0.0 : 0.15)!
                .withValues(alpha: isDark ? 0.55 : 0.9),
            Color.lerp(a, Colors.black, 0.25)!,
          ],
        ),
        boxShadow: [
          BoxShadow(
            color: a.withValues(alpha: 0.35),
            blurRadius: Depth.lg,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Icon(Icons.auto_awesome_rounded,
                size: 16, color: Colors.white),
            const SizedBox(width: 6),
            const Text("TODAY'S GLOW",
                style: TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    letterSpacing: 1.4,
                    fontWeight: FontWeight.w800)),
            const Spacer(),
            _iconBtn(
                _saved.contains(c.id)
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                'Save',
                Colors.white,
                () => _toggleSave(c)),
            _iconBtn(Icons.amp_stories_rounded, 'Share as status',
                Colors.white, () => _shareAsStatus(c)),
          ]),
          const SizedBox(height: 8),
          if (c.title.isNotEmpty) ...[
            Text(c.title,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
          ],
          Text(c.text,
              style: TextStyle(
                  color: Colors.white,
                  fontSize: c.kind == GlowKind.quote ? 17 : 14.5,
                  height: 1.45,
                  fontStyle: c.kind == GlowKind.quote
                      ? FontStyle.italic
                      : FontStyle.normal,
                  fontWeight: FontWeight.w500)),
          if (c.source.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(c.kind == GlowKind.quote ? '— ${c.source}' : c.source,
                style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.8),
                    fontSize: 12)),
          ],
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.tonalIcon(
              onPressed: () => _send(c),
              icon: const Icon(Icons.send_rounded, size: 16),
              label: Text(_sendLabel(c)),
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white.withValues(alpha: 0.92),
                foregroundColor: Color.lerp(a, Colors.black, 0.2),
                visualDensity: VisualDensity.compact,
                shape: const StadiumBorder(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The pair's shared card: same on both phones today.
  Widget _forUsCard(ColorScheme scheme, bool isDark, GlowCard c) {
    final p = SongBridge.instance.partnerName?.call() ?? '';
    final a = scheme.primary;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.xl),
        color: isDark ? scheme.surfaceContainerHigh : Colors.white,
        border: Border.all(color: a.withValues(alpha: 0.45), width: 1.4),
        boxShadow: [
          BoxShadow(
              color: a.withValues(alpha: 0.14),
              blurRadius: Depth.md,
              offset: const Offset(0, 5)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.favorite_rounded, size: 15, color: a),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                  p.isEmpty ? 'FOR YOU TWO TODAY' : 'FOR YOU & ${p.toUpperCase()} TODAY',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 10.5,
                      letterSpacing: 1.2,
                      fontWeight: FontWeight.w800,
                      color: a)),
            ),
            _iconBtn(
                _saved.contains(c.id)
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                'Save',
                _saved.contains(c.id) ? a : scheme.onSurfaceVariant,
                () => _toggleSave(c)),
            _iconBtn(Icons.amp_stories_rounded, 'Share as status',
                scheme.onSurfaceVariant, () => _shareAsStatus(c)),
          ]),
          if (c.title.isNotEmpty)
            Text(c.title,
                style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurface)),
          const SizedBox(height: 4),
          Text(c.text,
              style: TextStyle(
                  fontSize: 14,
                  height: 1.45,
                  color: scheme.onSurface.withValues(alpha: 0.9))),
          Row(children: [
            Expanded(
              child: Text(p.isEmpty ? 'They see this one today too' : '$p sees this one today too',
                  style: TextStyle(
                      fontSize: 11.5, color: scheme.onSurfaceVariant)),
            ),
            TextButton.icon(
              onPressed: () => _send(c),
              icon: const Icon(Icons.favorite_rounded, size: 15),
              label: Text(_sendLabel(c)),
              style: TextButton.styleFrom(
                  foregroundColor: a, visualDensity: VisualDensity.compact),
            ),
          ]),
        ],
      ),
    );
  }

  String _sendLabel(GlowCard c) {
    final p = SongBridge.instance.partnerName?.call();
    final has = p != null && p.isNotEmpty;
    if (c.kind == GlowKind.together) return has ? 'Ask $p' : 'Copy';
    return has ? 'Send to $p' : 'Copy';
  }

  Widget _iconBtn(IconData i, String tip, Color c, VoidCallback onTap) =>
      IconButton(
        tooltip: tip,
        visualDensity: VisualDensity.compact,
        icon: Icon(i, size: 20, color: c),
        onPressed: onTap,
      );

  Widget _card(ColorScheme scheme, bool isDark, GlowCard c) {
    final k = _kindOf(c.kind);
    final healthy = c.kind == GlowKind.healthy;
    final a = healthy ? const Color(0xFF26A69A) : scheme.primary;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
      decoration: BoxDecoration(
        color: isDark ? scheme.surfaceContainerHigh : Colors.white,
        borderRadius: BorderRadius.circular(Radii.xl),
        border: Border.all(color: a.withValues(alpha: isDark ? 0.3 : 0.18)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.05),
            blurRadius: Depth.sm,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(k.icon, size: 15, color: a),
            const SizedBox(width: 5),
            Text(k.label.toUpperCase(),
                style: TextStyle(
                    fontSize: 10.5,
                    letterSpacing: 1.1,
                    fontWeight: FontWeight.w800,
                    color: a)),
            const Spacer(),
            _iconBtn(
                _saved.contains(c.id)
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                'Save',
                _saved.contains(c.id) ? scheme.primary : scheme.onSurfaceVariant,
                () => _toggleSave(c)),
            _iconBtn(Icons.amp_stories_rounded, 'Share as status',
                scheme.onSurfaceVariant, () => _shareAsStatus(c)),
          ]),
          if (c.title.isNotEmpty) ...[
            Text(c.title,
                style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurface)),
            const SizedBox(height: 4),
          ],
          Text(c.text,
              style: TextStyle(
                  fontSize: c.kind == GlowKind.quote ? 15.5 : 13.5,
                  height: 1.45,
                  fontStyle: c.kind == GlowKind.quote
                      ? FontStyle.italic
                      : FontStyle.normal,
                  color: scheme.onSurface.withValues(alpha: 0.88))),
          Row(children: [
            Expanded(
              child: c.source.isEmpty
                  ? const SizedBox(height: 8)
                  : Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                          c.kind == GlowKind.quote
                              ? '— ${c.source}'
                              : c.source,
                          style: TextStyle(
                              fontSize: 11.5,
                              color: scheme.onSurfaceVariant)),
                    ),
            ),
            TextButton.icon(
              onPressed: () => _send(c),
              icon: Icon(
                  c.kind == GlowKind.together
                      ? Icons.favorite_rounded
                      : Icons.send_rounded,
                  size: 15),
              label: Text(_sendLabel(c)),
              style: TextButton.styleFrom(
                  foregroundColor: a, visualDensity: VisualDensity.compact),
            ),
          ]),
        ],
      ),
    );
  }

  Widget _footer(ColorScheme scheme) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Text(
          'Glow shares classic love writing and ideas from relationship '
          'research in our own words. It’s encouragement, not '
          'professional advice. If you ever feel unsafe, call 116 (free, '
          '24/7) or the police on 112.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
        ),
      );
}
