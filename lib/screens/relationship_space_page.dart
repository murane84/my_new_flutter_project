import 'dart:convert';
import 'dart:async';
import 'dart:io' show Directory, File, Platform;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:coin_core/coin_core.dart' show ParsedMessage;
import 'package:file_picker/file_picker.dart';
import 'package:open_filex/open_filex.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:emoji_picker_flutter/emoji_picker_flutter.dart';
import 'package:record/record.dart';
import 'package:just_audio/just_audio.dart' as ja;

import 'api_service.dart';
import 'music/player_disc_style.dart' show PlayerStyleController;
import 'home_page.dart'
    show playbackBus, playlistNotifier, playLoadedSongByTitle;
import 'live_session_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderSubscription;
import '../state/playback_state.dart' show LiveSession, liveSessionProvider, providerContainer;
import '../services/space_copy_store.dart';
import '../services/live_session_service.dart' show LiveTrack, activeLiveSession;
import 'token_helper.dart' show getToken, mediaAuthHeaders;
import '../services/now_playing_presence.dart';
import '../services/chat_cache_store.dart';
import '../services/steady_listening.dart';
import '../services/personal_days.dart';
import 'spinning_vinyl_ring.dart';
import '../utils/one_at_a_time.dart';
import '../utils/toast_helper.dart';
import '../utils/text_draft.dart';
import '../utils/voice_rec.dart';
import '../utils/time_utils.dart' show parseServerTime;
import '../services/heart_lock.dart';
import '../services/wallet_lock.dart';
import '../services/plan_limits.dart';
import 'chat/heart_message.dart' show HeartMood, showHeartGenie, heartOpensLabel;
import '../utils/avatar_widget.dart';
import '../utils/popup_shell.dart';
import '../utils/chat_background.dart';
import '../utils/net_image.dart';
import '../widgets/quick_double_tap.dart';
import '../widgets/avatar_flight.dart';
import '../widgets/calm_gif.dart';
import '../widgets/glimpse_video.dart';
import '../utils/app_config.dart';
import '../services/media_store.dart';
import '../services/wallet_forward.dart';
import '../e2ee/seal_media.dart';
import '../utils/romantic_pattern.dart';
import '../services/wallpapers_service.dart';
import '../widgets/wallpaper_gallery.dart';
import '../widgets/aluta_watermark.dart';
import '../widgets/aluta_doodle_wallpaper.dart';
import '../utils/file_bytes.dart';
import '../services/notif_service.dart'
    show syncDiaryReminders, cancelDiaryReminder, PlanReminder;
import 'package:video_player/video_player.dart';
import '../widgets/genie_menu.dart';
import '../widgets/book_tick.dart';
import '../widgets/shared_harmony.dart';
import '../theme/aluta_palette.dart';
import '../utils/readable.dart';
import 'chat/song_cache.dart';
import '../widgets/listen_presence_gate.dart';
import '../widgets/tune_in_ask.dart';
import '../widgets/playing_bars.dart';
import '../widgets/liquid_choice.dart';
import '../widgets/now_glow.dart';
import '../widgets/photo_viewer.dart';
import '../services/track_title.dart'
    show
        cleanTrackName,
        displayTitleForPath,
        displayArtistForPath,
        displayLabelForPath;
import '../services/song_names.dart';
import '../widgets/song_art.dart';
import '../utils/marquee_text.dart';
import '../services/contact_names.dart';
import '../widgets/keepsake_photo.dart';
import '../widgets/heart_burst.dart';
import '../utils/prefs_now.dart';
import '../services/haptics.dart';
import '../widgets/edge_scroll_row.dart';
import '../widgets/section_switch.dart';
import '../utils/motion.dart';
import '../utils/radii.dart';
import '../widgets/skeleton.dart';
import '../utils/emoji_field.dart'
    show emojiFloats, showFloatingCard, emojiSuffixButton;
import '../utils/adaptive_sheet.dart';
import '../utils/depth.dart';
import 'our_wallet_screen.dart';
import '../widgets/ozily_refresh.dart';
import '../widgets/list_edge_fade.dart';

part 'space/space_moment_composer.dart'; // moment composer + add-to-playlist sheet
part 'space/space_edit_sheet.dart'; // edit-space sheet + wallpaper picker
part 'space/space_diary.dart'; // diary composer, paper/dog-ear painters, pressable button
part 'space/space_moment_detail.dart'; // moment comments, memory detail sheet, moment video player
part 'space/space_capsules.dart'; // time capsules, dedications, press-play countdown, voice player
part 'space/space_mixtape.dart'; // mixtape screen
part 'space/space_love_letters.dart'; // love letters: secret hearts shelf
part 'space/space_page_helpers_1.dart'; // _RelationshipSpacePageState helpers (30 methods)
part 'space/space_page_helpers_2.dart'; // _RelationshipSpacePageState helpers (15 methods)
part 'space/space_page_helpers_3.dart'; // _RelationshipSpacePageState helpers (23 methods)
part 'space/space_page_helpers_4.dart'; // _RelationshipSpacePageState helpers (36 methods)
part 'space/space_dashboard_layout.dart'; // compact sticky hero + responsive dashboard
part 'space/space_words.dart'; // "this month in your words" card

/// "Our Space" — a bond rendered as a *place*, not a chat thread. Opening a
/// pinned Space shows the story of that connection: who you are together, how
/// long you've been close, your shared song, and the moments you've kept.
///
/// Deliberately calm and read-mostly. It never polls or holds a socket — it
/// fetches the Space once on open (and again only after an edit / pull), so it
/// costs nothing while it sits in the background (efficiency mandate).

// ── theme presets (curated, never a raw colour wheel) ────────────────────────
const Map<String, Color> kSpacePalette = {
  // NOTE: keys are stored on the Space row, so existing keys must never change.
  // New colours are added by appending fresh keys only.
  'red': Color(0xFFD90429),
  'coral': Color(0xFFFF5A5F),
  'sunset': Color(0xFFFB7185),
  'rose': Color(0xFFFF4D8D),
  'magenta': Color(0xFFEC4899),
  'fuchsia': Color(0xFFD946EF),
  'orchid': Color(0xFFA855F7),
  'violet': Color(0xFF8E7CFF),
  'grape': Color(0xFF9333EA),
  'indigo': Color(0xFF6366F1),
  'cobalt': Color(0xFF2563EB),
  'ocean': Color(0xFF37B0E6),
  'sky': Color(0xFF38BDF8),
  'cyan': Color(0xFF06B6D4),
  'teal': Color(0xFF1FB6A6),
  'emerald': Color(0xFF10B981),
  'forest': Color(0xFF39B54A),
  'lime': Color(0xFF84CC16),
  'gold': Color(0xFFEAB308),
  'amber': Color(0xFFF59E0B),
  'ember': Color(0xFFFF8A3D),
  'slate': Color(0xFF64748B),
  'neon_pink': Color(0xFFFF2E88),
  'neon_purple': Color(0xFFB026FF),
  'neon_blue': Color(0xFF2D7DFF),
  'neon_cyan': Color(0xFF17E9E0),
  'neon_green': Color(0xFF2BE86B),
  'neon_lime': Color(0xFFC6FF00),
  'neon_yellow': Color(0xFFFFE500),
  'neon_orange': Color(0xFFFF7A00),
  // — appended batch: softer pastels + richer mids for more variety —
  'crimson': Color(0xFFE11D48),
  'punch': Color(0xFFF43F5E),
  'blush': Color(0xFFFDA4AF),
  'peach': Color(0xFFFFB4A2),
  'apricot': Color(0xFFFFB877),
  'marigold': Color(0xFFF6A609),
  'honey': Color(0xFFFFD166),
  'mint': Color(0xFF6EE7B7),
  'sea': Color(0xFF2DD4BF),
  'aqua': Color(0xFF22D3EE),
  'azure': Color(0xFF3B82F6),
  'denim': Color(0xFF4F6FE5),
  'periwinkle': Color(0xFF9DA8FF),
  'lavender': Color(0xFFC4B5FD),
  'plum': Color(0xFF8B5CF6),
  'mauve': Color(0xFFC084FC),
  'bubblegum': Color(0xFFFF7AC6),
  'flamingo': Color(0xFFFF6FA3),
  'moss': Color(0xFF5FA14A),
  'olive': Color(0xFF9EB23B),
  'graphite': Color(0xFF475569),
  'steel': Color(0xFF7C8AA0),
  // — appended: rounds every family of the shared Aluta palette to six —
  'petal': Color(0xFFF9A8D4),
  'pistachio': Color(0xFFA3E635),
  'mustard': Color(0xFFCA8A04),
  'sun': Color(0xFFFACC15),
  'butter': Color(0xFFFDE68A),
  'terracotta': Color(0xFFC2410C),
  'rust': Color(0xFFEA580C),
  'charcoal': Color(0xFF334155),
  'mocha': Color(0xFF8D6E63),
  'sand': Color(0xFFC2A27A),
  'neon_red': Color(0xFFFF073A),
  'neon_magenta': Color(0xFFFF00E5),
  'neon_violet': Color(0xFF7A00FF),
  'neon_mint': Color(0xFF00FFC6),
};

// The earned "In tune" accent — a warm anniversary gold, surfaced as a theme
// swatch once the bond crosses the 7-day streak (§5.7).
const Color kInTuneAccent = Color(0xFFE6B84C);

Color spaceThemeColor(String? key) {
  if (key == 'in_tune') return kInTuneAccent;
  return kSpacePalette[key] ?? const Color(0xFFFF5A5F);
}

// The matched fixed size of the two hero stat chips. Both share this exact size
// so they read as a pair, and it's kept a touch under the avatar cluster's
// height (~58px) so the two photos remain the banner's anchor.

// Diary reactions: the quick presets shown first; "More…" opens the full emoji
// keyboard so any emoji can be used. Both partners can react to any entry.
const List<String> _kQuickReactions = ['❤️', '👍', '😂', '😮', '😢', '🙏'];
// Bodies longer than this are collapsed in the diary list; a "Read more" opens
// the full memory in its own card.
const int _kMemoryPreviewChars = 240;

/// Resolve a (possibly relative) avatar path to a full URL against [apiBase].
String? resolveAvatarUrl(String? raw, String apiBase) {
  final s = raw?.toString() ?? '';
  if (s.isEmpty) return null;
  return s.startsWith('http') ? s : '$apiBase$s';
}

/// An author's profile photo in a small rounded badge (a white rim + soft
/// shadow), like the avatars in the hero — falls back to coloured initials when
/// there's no photo.
/// The diary typefaces, using only built-in font families (no assets). The
/// stored KEY is the author's choice; both partners see each memory in its
/// author's "hand", so each keeps a unique touch in the shared notebook.
/// (Web renders all four; Android/desktop map serif/mono and fall back for
/// handwriting — it degrades to the default rather than breaking.)
const List<(String, String)> kDiaryFonts = [
  ('', 'Classic'),
  ('serif', 'Serif'),
  ('typewriter', 'Typewriter'),
  ('handwriting', 'Handwriting'),
];

/// Map a stored diary font key to a Flutter font-family string (null = default).
String? diaryFontFamily(String? key) {
  switch ((key ?? '').toLowerCase()) {
    case 'serif':
      return 'serif';
    case 'typewriter':
      return 'monospace';
    case 'handwriting':
      return 'cursive';
    default:
      return null;
  }
}

/// The author's profile photo in a rounded badge — NAME-FREE by design (the
/// diary shows only the face, never "You"/a username, on memories, comments and
/// reactions), so the notebook stays personal without labels everywhere.
Widget diaryAuthorBadge({
  required String name,
  String? imageUrl,
  double radius = 14,
}) {
  return Container(
    padding: const EdgeInsets.all(1.5),
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: Colors.white,
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.14),
          blurRadius: Depth.xs,
          offset: const Offset(0, 2),
        ),
      ],
    ),
    child: InitialsAvatar(
      name: name.isEmpty ? '?' : name,
      radius: radius,
      imageUrl: (imageUrl != null && imageUrl.isNotEmpty) ? imageUrl : null,
    ),
  );
}

/// A compact "N minutes/hours/days ago" for diary timestamps.
String _diaryAgo(DateTime dt) {
  final d = DateTime.now().difference(dt.toLocal());
  if (d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes}m';
  if (d.inHours < 24) return '${d.inHours}h';
  if (d.inDays < 7) return '${d.inDays}d';
  return DateFormat('MMM d').format(dt.toLocal());
}

/// Pick a reaction emoji: a row of quick presets, or "More…" for the full
/// emoji keyboard. Returns the chosen glyph, or null if dismissed.
Future<String?> pickDiaryReaction(BuildContext context, Color accent) {
  final scheme = Theme.of(context).colorScheme;
  // Desktop / wide web: the same picker as a card floating where I clicked
  // (like every emoji picker there); phones keep the sheet.
  if (emojiFloats(context)) {
    return showFloatingCard<String>(context,
        width: 340,
        height: 400,
        builder: (ctx) => _diaryReactionBody(ctx, accent, grabber: false));
  }
  return showAdaptiveSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: scheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
    ),
    builder: (ctx) => _diaryReactionBody(ctx, accent, grabber: true),
  );
}

Widget _diaryReactionBody(BuildContext ctx, Color accent,
    {required bool grabber}) {
  final scheme = Theme.of(ctx).colorScheme;
      var showAll = false;
      return StatefulBuilder(
        builder: (ctx, setS) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (grabber) ...[
              const SizedBox(height: 10),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                    color: scheme.outlineVariant,
                    borderRadius: BorderRadius.circular(2)),
              ),
              ],
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('React',
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                          color: scheme.onSurface)),
                ),
              ),
              if (!showAll) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final em in _kQuickReactions)
                        InkWell(
                          onTap: () {
                            // A heart → the heart fountain, from the tap.
                            // Its fountain (hearts: the full show).
                            HeartBurst.react(ctx, em);
                            Navigator.pop(ctx, em);
                          },
                          borderRadius: BorderRadius.circular(Radii.lg),
                          child: Container(
                            padding: const EdgeInsets.all(8),
                            child: Text(em, style: const TextStyle(fontSize: 28)),
                          ),
                        ),
                    ],
                  ),
                ),
                TextButton.icon(
                  onPressed: () => setS(() => showAll = true),
                  style: TextButton.styleFrom(foregroundColor: accent),
                  icon: const Icon(Icons.add_reaction_outlined, size: 18),
                  label: const Text('More emoji'),
                ),
                const SizedBox(height: 6),
              ] else
                SizedBox(
                  height: 280,
                  child: EmojiPicker(
                    onEmojiSelected: (cat, emoji) =>
                        Navigator.pop(ctx, emoji.emoji),
                    config: Config(
                      height: 280,
                      emojiViewConfig: EmojiViewConfig(
                        emojiSizeMax: 26,
                        columns: 8,
                        backgroundColor: scheme.surface,
                        buttonMode: ButtonMode.MATERIAL,
                      ),
                      categoryViewConfig: CategoryViewConfig(
                        backgroundColor: scheme.surfaceContainerHighest,
                        indicatorColor: accent,
                        iconColor: scheme.onSurfaceVariant,
                        iconColorSelected: accent,
                        dividerColor: scheme.outlineVariant.withAlpha(80),
                      ),
                      bottomActionBarConfig: BottomActionBarConfig(
                        backgroundColor: scheme.surfaceContainerHighest,
                        buttonColor: scheme.surfaceContainerHighest,
                        buttonIconColor: accent,
                      ),
                      searchViewConfig: SearchViewConfig(
                        backgroundColor: scheme.surfaceContainerHighest,
                        buttonIconColor: accent,
                        hintText: 'Search emoji',
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
}

/// Our Space's writing fields get an emoji button on desktop (no emoji key
/// there); phones have one on their keyboard.
Widget? spaceEmojiButton(BuildContext context, TextEditingController c) =>
    emojiFloats(context) ? emojiSuffixButton(context, c) : null;

/// The reaction strip for a diary entry: a chip per emoji (with its count,
/// highlighted when I'm one of the reactors) plus a "React" button. [onToggle]
/// adds/removes my reaction of that emoji; [onAdd] opens the picker.
Widget diaryReactionRow({
  required ColorScheme scheme,
  required Color accent,
  required Map<String, dynamic> entry,
  required void Function(String emoji) onToggle,
  required VoidCallback onAdd,
}) {
  final reactions = ((entry['reactions'] as List?) ?? const [])
      .whereType<Map>()
      .toList();
  final mine = ((entry['my_reactions'] as List?) ?? const [])
      .map((e) => e.toString())
      .toSet();
  Widget chip(String emoji, int count, bool isMine) => InkWell(
        onTap: () => onToggle(emoji),
        borderRadius: BorderRadius.circular(Radii.xl),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(
            color: isMine
                ? accent.withValues(alpha: 0.16)
                : scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(Radii.xl),
            border: Border.all(
                color: isMine
                    ? accent.withValues(alpha: 0.55)
                    : scheme.outlineVariant.withValues(alpha: 0.5)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(emoji, style: const TextStyle(fontSize: 14)),
              if (count > 0) ...[
                const SizedBox(width: 4),
                Text('$count',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: isMine ? accent : scheme.onSurfaceVariant)),
              ],
            ],
          ),
        ),
      );
  return Wrap(
    spacing: 6,
    runSpacing: 6,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      for (final r in reactions)
        chip(r['emoji'].toString(), (r['count'] as num?)?.toInt() ?? 0,
            mine.contains(r['emoji'].toString())),
      InkWell(
        onTap: onAdd,
        borderRadius: BorderRadius.circular(Radii.xl),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(Radii.xl),
            border: Border.all(color: accent.withValues(alpha: 0.5)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.add_reaction_outlined, size: 15, color: accent),
              const SizedBox(width: 4),
              Text('React',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: accent)),
            ],
          ),
        ),
      ),
    ],
  );
}

/// Bumped by the home socket whenever a bond action (moment, reaction, playlist
/// add, accept) arrives, so an OPEN Our Space page reloads itself and both
/// partners see the action live. It carries no payload — a bump just means
/// "something in a bond changed, re-fetch if you're showing one".
final ValueNotifier<int> spaceEventBus = ValueNotifier<int>(0);

/// Bumped when something on an Our Space page changes what Home's spaces
/// list shows (e.g. a dedication opened → the chat header's "💝 left you a
/// song" goes away). Home reloads its list.
final ValueNotifier<int> spacesListStale = ValueNotifier<int>(0);

/// Set by home to a partner's user id when "she's online now — Listen
/// together" was tapped: the Space opening for that partner starts the
/// session straight away (then clears it).
final ValueNotifier<int?> spaceAutoListen = ValueNotifier<int?>(null);

/// Derive a friendly title for a Space from its members (excluding me).
String deriveSpaceName(Map<String, dynamic> space, int? myUserId) {
  final explicit = (space['name'] ?? '').toString().trim();
  if (explicit.isNotEmpty) return explicit;
  final members = (space['members'] as List?) ?? const [];
  final others = members
      .whereType<Map>()
      .where((m) => (m['id'] as num?)?.toInt() != myUserId)
      .map((m) => ContactNames.instance.displayName(of: m, registered: (m['username'] ?? '').toString()).trim())
      .where((s) => s.isNotEmpty)
      .toList();
  if (others.isEmpty) return 'Our Space';
  if (others.length == 1) return 'You & ${others.first}';
  if (others.length == 2) return 'You, ${others[0]} & ${others[1]}';
  return 'You & ${others.length} others';
}

/// What a search can find a Space by: its title (as shown) and each
/// partner's names — saved name and username — so a Space with its own
/// name ("Me & Daddy") is still found by typing the partner's name.
/// Names only: never anything inside the Space.
String spaceSearchText(Map<String, dynamic> space, int? myUserId) {
  final parts = <String>[deriveSpaceName(space, myUserId)];
  final members = (space['members'] as List?) ?? const [];
  for (final m in members.whereType<Map>()) {
    if ((m['id'] as num?)?.toInt() == myUserId) continue;
    final user = (m['username'] ?? '').toString();
    parts.add(ContactNames.instance.displayName(of: m, registered: user));
    parts.add(user);
  }
  return parts.where((p) => p.trim().isNotEmpty).join(' · ');
}

// Our Space reads its saved copy SYNCHRONOUSLY (see utils/prefs_now.dart)
// and opens complete on the first frame — no pieces flooding in.
SharedPreferences? get _spacePrefs => prefsNow;
set _spacePrefs(SharedPreferences? p) => prefsNow ??= p;

/// Call early (home start-up) so Our Space opens complete from its saved copy.
Future<void> warmSpacePrefs() =>
    Future.wait([warmPrefsNow(), SpaceCopyStore.warm()]);

class RelationshipSpacePage extends StatefulWidget {
  final Map<String, dynamic> space; // light map from the list (id, members…)
  final String apiBase;
  final int? myUserId;
  final String? myName;      // the signed-in user's display name
  final String? myAvatarUrl; // full URL of the signed-in user's photo
  final VoidCallback? onChanged; // ask HomePage to reload its hero
  // Builds the app-wide overflow (⋮) menu so Our Space can carry the SAME
  // platform menu the home header has — a user deep in Our Space can jump to
  // Together, Groups, Friends, Profile, Sign out… without minimising first.
  // HomePage supplies this (it owns those actions); null → the ⋮ is hidden.
  final WidgetBuilder? mainMenuBuilder;
  // Opened from "our day" → Choose our song: the add-a-song sheet opens as
  // soon as the Space has loaded.
  final bool startWithSong;
  /// Open straight on this section (e.g. 'wallet' from a notification).
  final String? startSection;

  /// Files shared into Aluta from another app: the moment composer opens
  /// with them, to pin.
  final List<String>? sharedFiles;

  const RelationshipSpacePage({
    super.key,
    required this.space,
    required this.apiBase,
    this.myUserId,
    this.myName,
    this.myAvatarUrl,
    this.onChanged,
    this.mainMenuBuilder,
    this.startWithSong = false,
    this.startSection,
    this.sharedFiles,
  });

  @override
  State<RelationshipSpacePage> createState() => _RelationshipSpacePageState();
}

class _RelationshipSpacePageState extends State<RelationshipSpacePage> {
  late Map<String, dynamic> _space = Map<String, dynamic>.from(widget.space);
  // Listen Together starting / ending: the hero switches between the invite
  // and "listening together now".
  ProviderSubscription<LiveSession>? _liveSub;
  // The bond's "In tune" streak (§5.7), fetched alongside the space.
  Map<String, dynamic>? _streak;
  // The most recent FINISHED month that has shared content (from GET /recaps):
  // what the Monthly Mixtape dashboard card offers to open. Null = nothing yet.
  Map<String, dynamic>? _recapReady;
  // Preset ids that ship a landscape (wide) companion — used to swap in the
  // wide wallpaper on desktop/wide screens instead of tiling the portrait.
  final Set<String> _wideWallpaperIds = {};

  int get _id => (_space['id'] as num).toInt();
  // Settings preview a theme live on the whole page until Save / Back.
  String? _previewTheme;
  Color get _accent {
    final c = spaceThemeColor(_previewTheme ?? _space['theme'] as String?);
    // Light mode: a very pale theme (butter, petal…) would vanish as words
    // and icons on the light cards — deepen it a touch (as the app accent
    // does). Dark mode keeps the exact colour.
    final light =
        !mounted || Theme.of(context).brightness == Brightness.light;
    return light && c.computeLuminance() > 0.55
        ? Color.lerp(c, Colors.black, 0.28)!
        : c;
  }

  bool _nudging = false;
  // "Bring them along": my partner runs an older Aluta → one invite per
  // version (server checks bond + mutual + once). Null = nothing to show.
  Map<String, dynamic>? _partnerApp;
  bool _bringing = false;
  // Settings open in place, right under the pinned hero.
  bool _settingsOpen = false;
  // "This month in your words" (space_words.dart).
  Map<String, dynamic>? _words;
  // Today's question folds to a chip once you've both answered.
  bool _qExpanded = false;
  // Drawer: sections with nothing in them yet sit behind "More…".
  bool _drawerMore = false;

  // ── "New" dots: what each section held when you last looked (per Space,
  // on this device). A section whose count grew since then shows a dot.
  Map<String, int> _seenCounts = {};
  bool _seenLoaded = false;
  String get _seenKey => 'space_seen_v1_$_id';

  // ── Card order on the phone dashboard (long-press to drag), per Space.
  static const List<String> kDefaultCardOrder = [
    'listen', 'question', 'streak', 'recap', 'plan'
  ];
  List<String> _cardOrder = List.of(kDefaultCardOrder);
  String get _orderKey => 'space_order_v1_$_id';

  // The month whose mixtape was last played here (its card then quietens).
  String? _recapPlayed;
  String get _recapPlayedKey => 'space_recap_played_v1_$_id';

  Future<void> _markRecapPlayed(String month) async {
    setState(() => _recapPlayed = month);
    try {
      (_spacePrefs ?? await SharedPreferences.getInstance())
          .setString(_recapPlayedKey, month);
    } catch (_) {}
  }

  bool _cachePainted = false;
  bool _localPainted = false;

  /// First frame: the saved space (diary, moments, playlist…), the In-tune
  /// streak, the recap card and my card order / "seen" dots — all at once.
  void _paintCachedSync() {
    final prefs = _spacePrefs;
    if (prefs == null) return;
    try {
      // The Space's own file, read into memory when Home started.
      final kept = SpaceCopyStore.peek(_fullCacheKey);
      final raw = kept == null ? prefs.getString(_fullCacheKey) : null;
      final c = kept ??
          (raw == null
              ? null
              : (jsonDecode(raw) as Map).cast<String, dynamic>());
      if (c != null) {
        _applyCached(c);
        _cachePainted = true;
      }
    } catch (_) {}
    try {
      _applyLocal(prefs.getString(_seenKey), prefs.getStringList(_orderKey));
      _recapPlayed = prefs.getString(_recapPlayedKey);
      _localPainted = true;
    } catch (_) {}
  }

  static String _today() {
    final n = DateTime.now();
    return '${n.year}-${n.month}-${n.day}';
  }

  void _applyCached(Map<String, dynamic> c) {
    final st = c.remove('__streak');
    final rc = c.remove('__recap');
    // A copy saved on an earlier day: its "today" parts (the question, the
    // days-in-tune count) are yesterday's — showing them and then swapping
    // made the page jump. Those wait for today's answer instead.
    final fromToday = c.remove('__day') == _today();
    if (!fromToday) {
      c.remove('question');
    }
    if (fromToday && st is Map) _streak = st.cast<String, dynamic>();
    _space = {..._space, ...c};
    if (rc is Map) _recapReady = rc.cast<String, dynamic>();
  }

  void _applyLocal(String? raw, List<String>? order) {
    if (raw != null) {
      _seenCounts = (jsonDecode(raw) as Map)
          .map((k, v) => MapEntry(k.toString(), (v as num).toInt()));
    }
    _seenLoaded = true;
    if (order != null) {
      _cardOrder = [
        ...order.where(kDefaultCardOrder.contains),
        ...kDefaultCardOrder.where((k) => !order.contains(k)),
      ];
    }
  }

  Future<void> _loadLocalPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _spacePrefs ??= prefs;
      final raw = prefs.getString(_seenKey);
      final order = prefs.getStringList(_orderKey);
      final played = prefs.getString(_recapPlayedKey);
      if (!mounted) return;
      setState(() {
        _recapPlayed = played;
        if (raw != null) {
          _seenCounts = (jsonDecode(raw) as Map)
              .map((k, v) => MapEntry(k.toString(), (v as num).toInt()));
        }
        _seenLoaded = true;
        if (order != null) {
          // Keep known cards only, and add any new ones at the end.
          _cardOrder = [
            ...order.where(kDefaultCardOrder.contains),
            ...kDefaultCardOrder.where((k) => !order.contains(k)),
          ];
        }
      });
    } catch (_) {
      if (mounted) setState(() => _seenLoaded = true);
    }
  }

  /// Everything a section holds (not just what's waiting), for "new" dots.
  int? _totalCount(String key) {
    switch (key) {
      case 'capsule':
        return ((_space['capsules'] as List?) ?? const []).length;
      case 'moments':
        return ((_space['moment_count'] as num?)?.toInt() ??
                ((_space['moments'] as List?) ?? const []).length) +
            ((_space['dedications'] as List?) ?? const []).length;
      default:
        return _sectionCount(key);
    }
  }

  bool _hasNew(String key) {
    if (!_seenLoaded) return false;
    final now = _totalCount(key);
    if (now == null) return false;
    final seen = _seenCounts[key];
    if (seen == null) {
      // First look on this device: this is the baseline, not "new".
      _seenCounts[key] = now;
      _saveSeenSoon();
      return false;
    }
    return now > seen;
  }

  void _markSeen(String? key) {
    if (key == null) return;
    final now = _totalCount(key);
    if (now == null || _seenCounts[key] == now) return;
    _seenCounts[key] = now;
    _saveSeenSoon();
  }

  Timer? _seenSave;
  void _saveSeenSoon() {
    _seenSave?.cancel();
    _seenSave = Timer(const Duration(milliseconds: 400), () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_seenKey, jsonEncode(_seenCounts));
      } catch (_) {}
    });
  }

  bool get _anyNew => _visibleSections().any((s) => _hasNew(s.$1));

  Future<void> _saveCardOrder(List<String> order) async {
    setState(() => _cardOrder = order);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_orderKey, order);
    } catch (_) {}
  }
  // Today's "Us" question: inline text answer + submit guard.
  final TextEditingController _qAnswerCtrl = TextEditingController();
  // The streak card's invite brings you here: the card, then its field.
  final GlobalKey _qCardKey = GlobalKey();
  final FocusNode _qFocus = FocusNode();
  bool _qSubmitting = false;

  // A stable key per feature tile, so its on-screen centre can anchor the
  // open/close animation of its floating card (the card grows FROM and is
  // absorbed BACK TO its own tile).
  final GlobalKey _kPlaylist = GlobalKey();
  final GlobalKey _kMoments = GlobalKey();
  final GlobalKey _kDiary = GlobalKey();
  final GlobalKey _kCapsule = GlobalKey();

  // A feature opens as a FULL PAGE below the Our Space header (the header +
  // minimize stay on top). null = the tile dashboard; otherwise one of
  // 'playlist' | 'moments' | 'diary' | 'song'. On wide screens a left sidebar
  // lets you jump between sections without returning to the dashboard.
  String? _section;
  // The dashboard cards' icon and name, by the section's title (the glide
  // into a section's header and back).
  final Map<String, BuildContext> _tileIconCtx = {};
  final Map<String, BuildContext> _tileNameCtx = {};
  String? _shownSection; // what the last build showed (for the glide home)
  // This build brings the dashboard back: its cards come in with the icon
  // gliding home (see FlightReveal.awaitHome), as the chat list does.
  bool _homeBound = false;

  static Rect? _rectIn(BuildContext? c) {
    if (c == null || !c.mounted) return null;
    final b = c.findRenderObject();
    if (b is! RenderBox || !b.hasSize || !b.attached) return null;
    return b.localToGlobal(Offset.zero) & b.size;
  }

  (IconData, String)? _sectionLook(String key) {
    for (final s in _visibleSections()) {
      if (s.$1 == key) return (s.$2, s.$3);
    }
    return null;
  }

  Widget _flyIcon(IconData i) => Icon(i, color: _accent, size: 20);
  /// ([size]: 16 as in a section's header, 15 as on its card.)
  Widget _flyTitle(String t, {double size = 16}) => Text(t,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
          fontWeight: FontWeight.w800,
          fontSize: size,
          color: Theme.of(context).colorScheme.onSurface));

  /// From the dashboard into a section: its card's icon and name glide
  /// into the section's header.
  void _glideIn(String key) {
    final look = _sectionLook(key);
    if (look == null) return;
    final icon = _rectIn(_tileIconCtx[look.$2]);
    if (icon == null) return;
    PanelFlight.fly(context, icon, _flyIcon(look.$1),
        nameFrom: _rectIn(_tileNameCtx[look.$2]),
        name: _flyTitle(look.$2),
        place: 'space');
  }

  /// …and back to its card on the dashboard.
  void _glideHome(String key) {
    final look = _sectionLook(key);
    if (look == null) return;
    PanelFlight.flyHome(context, 'space/${look.$2}',
        faceTo: () => _rectIn(_tileIconCtx[look.$2]),
        face: _flyIcon(look.$1),
        nameTo: () => _rectIn(_tileNameCtx[look.$2]),
        name: _flyTitle(look.$2, size: 15),
        place: 'space',
        tag: look.$2);
  }
  // Per-moment keys so a diary entry can glide back to the exact Pinned moment
  // it grew from; _highlightMomentId briefly glows that card on arrival.
  final Map<int, GlobalKey> _momentKeys = {};
  // The Pinned moments list (built lazily: a moment far down has no card
  // yet, so a jump to it scrolls down until it's built — see _jumpToMoment).
  final ScrollController _momentsScroll = ScrollController();
  int? _highlightMomentId;
  // On narrow screens the section list lives in a left drawer that slides in
  // over the content; this tracks whether it's showing.
  bool _navDrawerOpen = false;
  // The in-page "how this works" guide for the OPEN section (one at a time).
  bool _guideOpen = false;
  // Drives the book's page-turn between memories (adjacent pages peek like a
  // real book at viewportFraction < 1).
  final PageController _diaryPageCtrl = PageController(viewportFraction: 0.92);
  // The page currently centred — powers the prev/next arrows + the dots.
  int _diaryPage = 0;

  @override
  void initState() {
    super.initState();
    // Paint the saved copy (space + streak + recap + card order) before the
    // first frame, then refresh everything in ONE update.
    _paintCachedSync();
    _load().then((_) {
      if (widget.startWithSong && mounted) _addToPlaylist();
      final shared = widget.sharedFiles;
      if (shared != null && shared.isNotEmpty && mounted) {
        _sendMoment(initialFiles: shared);
      }
      final start = widget.startSection;
      if (start != null &&
          mounted &&
          _visibleSections().any((s) => s.$1 == start)) {
        // Opened straight into it (a notification…): the page itself is
        // still arriving, so nothing glides.
        _goSection(start, glide: false);
      }
    });
    if (!_localPainted) _loadLocalPrefs();
    // Repaint when the partner starts/stops/changes what they're playing, so the
    // "tune in together" card appears and clears live.
    NowPlayingPresence.instance.addListener(_onPresence);
    SteadyListening.instance.addListener(_onPresence);
    _liveSub = providerContainer.listen<LiveSession>(liveSessionProvider,
        (_, _) {
      if (mounted) setState(() {});
    });
    // Reload when a bond action lands over the socket, so an action one partner
    // takes shows up on the other's open page without a manual refresh.
    spaceEventBus.addListener(_onSpaceEvent);
    _loadWideWallpaperIds();
  }

  // Which gallery presets have a landscape companion, so a wide screen shows a
  // real landscape wallpaper rather than a tiled portrait. Cheap + cached.
  Future<void> _loadWideWallpaperIds() async {
    try {
      final presets = await WallpapersService.instance.load();
      if (!mounted) return;
      final ids = <String>{
        for (final p in presets)
          if ((p.wideUrl ?? '').isNotEmpty) p.id,
      };
      if (ids.isNotEmpty) setState(() => _wideWallpaperIds.addAll(ids));
    } catch (_) {}
  }

  @override
  void dispose() {
    NowPlayingPresence.instance.removeListener(_onPresence);
    SteadyListening.instance.removeListener(_onPresence);
    _liveSub?.close();
    spaceEventBus.removeListener(_onSpaceEvent);
    _diaryPageCtrl.dispose();
    _momentsScroll.dispose();
    _qAnswerCtrl.dispose();
    _qFocus.dispose();
    // Flush the "seen" counts now rather than losing a pending save.
    if (_seenSave?.isActive ?? false) {
      _seenSave!.cancel();
      final snapshot = jsonEncode(_seenCounts);
      final key = _seenKey;
      SharedPreferences.getInstance()
          .then((p) => p.setString(key, snapshot))
          .catchError((_) => false);
    }
    super.dispose();
  }

  void _onPresence() {
    if (mounted) setState(() {});
  }

  // A burst of live events (diary, comments, reactions…) shares one reload.
  final OneAtATime _eventLoad = OneAtATime();

  void _onSpaceEvent() {
    if (mounted) _eventLoad(_load);
  }

  // Love letters shelf (space/space_love_letters.dart) — loaded once per visit.
  Future<List<Map<String, dynamic>>>? _lettersFuture;

  int? get _partnerId {
    final o = _others;
    return o.isNotEmpty ? (o.first['id'] as num?)?.toInt() : null;
  }

  String get _fullCacheKey => 'space_full_${_id}_v1';

  Future<void> _load({bool keepCurrent = false}) async {
    // Cache-first: paint the last full copy (diary, moments, playlist…)
    // instantly so the page never opens empty or waits on the server, then
    // refresh in the background. Local-first: the device holds the data.
    //
    // keepCurrent: set right after saving settings. The page already shows the
    // freshly-saved theme/wallpaper from the optimistic update, so we skip the
    // cache-paint — repainting from the stale cached copy would flip the page
    // back to the OLD theme/wallpaper for a moment until the network refresh
    // lands (the "few seconds then it changes" delay). Go straight to refresh.
    if (!keepCurrent && !_cachePainted) {
      try {
        final prefs = await SharedPreferences.getInstance();
        _spacePrefs ??= prefs;
        final kept = await SpaceCopyStore.read(_fullCacheKey);
        final raw = kept == null ? prefs.getString(_fullCacheKey) : null;
        final cached = kept ??
            (raw == null
                ? null
                : (jsonDecode(raw) as Map).cast<String, dynamic>());
        if (cached != null && mounted) {
          setState(() => _applyCached(cached));
        }
      } catch (_) {}
    }
    _cachePainted = false; // later reloads (events, saves) take this path
    _loadPartnerApp();
    _warmLetters(); // love letters load alongside, ready when the shelf opens
    // The space, the In-tune streak and the recap card in PARALLEL, applied
    // in ONE update — so nothing trickles in card by card after opening.
    final pid = _partnerId;
    final got = await Future.wait<Object?>([
      ApiService().getSpace(_id),
      if (pid != null) ApiService().getStreak(_id).catchError((_) => null),
      if (pid != null) ApiService().listRecaps(_id).catchError((_) => null),
      if (pid != null) ApiService().getSpaceWords(_id).catchError((_) => null),
    ]);
    if (!mounted) return;
    final full = got[0] as Map<String, dynamic>?;
    final streak = pid != null ? got[1] as Map<String, dynamic>? : null;
    final recaps = pid != null ? got[2] as Map<String, dynamic>? : null;
    final words = pid != null ? got[3] as Map<String, dynamic>? : null;
    if (full != null) {
      setState(() {
        _space = full;
        if (words != null) _words = words;
        if (streak != null) _streak = streak;
        if (pid != null) {
          _recapReady =
              (recaps?['latest_ready'] as Map?)?.cast<String, dynamic>();
        }
      });
      try {
        final keep = <String, dynamic>{...full};
        final st = _streak;
        if (st != null) {
          keep['__streak'] = {...st}..remove('new_unlocks');
        }
        if (_recapReady != null) keep['__recap'] = _recapReady;
        keep['__day'] = _today(); // whose "today" this copy is
        // The Space's own file: written once a burst of live updates
        // settles, and only the parts that changed (SpaceCopyStore).
        SpaceCopyStore.write(_fullCacheKey, keep);
      } catch (_) {}
      // Cache any shared crate audio so Listen Together quick-starts.
      _prefetchPlaylistAudio();
      if (streak != null) {
        _afterStreak(streak);
      } else if (pid == null && _partnerId != null) {
        // The light map had no members yet — fetch the bond cards now.
        _fetchStreak();
        _fetchRecap();
      }
      // Arrived from "she's online now · Listen together" → start it.
      final auto = spaceAutoListen.value;
      if (auto != null && auto == _partnerId) {
        spaceAutoListen.value = null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _listenTogether(skipGate: true);
        });
      }
    }
    // Reconcile the device's pinned-plan reminders with the current diary.
    _syncReminders();
  }

  // ── Our Diary (shared notebook) accessors ─────────────────────────────────
  List<Map<String, dynamic>> get _diary => ((_space['diary'] as List?) ?? const [])
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList();
  List<Map<String, dynamic>> get _plans =>
      _diary.where((e) => (e['kind'] ?? '').toString() == 'plan').toList();
  List<Map<String, dynamic>> get _memories =>
      _diary.where((e) => (e['kind'] ?? '').toString() != 'plan').toList();

  List<Map<String, dynamic>> get _others {
    final members = (_space['members'] as List?) ?? const [];
    return members
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .where((m) => (m['id'] as num?)?.toInt() != widget.myUserId)
        .toList();
  }

  /// The partner by the name saved in MY phone book (else their Aluta name,
  /// else [fallback]). Every partner mention in Our Space goes through this.
  String _partnerShown([String fallback = 'your partner']) {
    if (_others.isEmpty) return fallback;
    final o = _others.first;
    final reg = (o['username'] ?? '').toString().trim();
    return ContactNames.instance
        .displayName(of: o, registered: reg.isEmpty ? fallback : reg);
  }

  /// Anyone in this Space by id, as I know them (phone-book name first).
  String _personShown(Object? userId, Object? registered,
      {String fallback = 'Your partner'}) {
    final reg = (registered ?? '').toString().trim();
    return ContactNames.instance.displayName(
        userId: userId, registered: reg.isEmpty ? fallback : reg);
  }

  // ── actions ────────────────────────────────────────────────────────────────
  /// Start a private 1:1 Listen Together with this bond's partner: pick the song
  /// (what's playing now, else choose one), then open the live session as host —
  /// the partner gets the "listen together" invite. Plays the bond a song in
  /// sync, exactly as the button promises.
  Future<void> _listenTogether({bool skipGate = false}) async {
    // Already listening together: every "Listen together" goes back in.
    if (_togetherNow) {
      _openTogether();
      return;
    }
    if (_others.isEmpty) {
      showToast(context, 'This space has no one to listen with yet.',
          type: ToastType.info);
      return;
    }
    final pid = _partnerId;
    // Partner is already playing something → ASK to join THEIR song; don't
    // start mine at them. (Starting my own only when they're not listening.)
    final theirs = pid == null ? null : NowPlayingPresence.instance.trackFor(pid);
    if (pid != null && theirs != null) {
      final t = (theirs['title'] ?? '').toString().trim();
      final a = (theirs['artist'] ?? '').toString().trim();
      await askToTuneIn(
        context,
        friendId: pid,
        name: ContactNames.instance.displayName(
            of: _others.first,
            registered: (_others.first['username'] ?? '').toString()),
        avatar: _others.first['avatar_url'] as String?,
        title: a.isNotEmpty ? '$t — $a' : t,
      );
      return;
    }
    // Is the partner here? Offline → offer "notify me" instead of
    // broadcasting into an empty room.
    if (!skipGate && pid != null) {
      final go = await listenTogetherGate(context,
          friendId: pid,
          name: ContactNames.instance.displayName(
              of: _others.first,
              registered: (_others.first['username'] ?? '').toString()));
      if (!go || !mounted) return;
    }
    // The opening song: what's already playing (one tap), else pick one.
    final playing = playbackBus.isPlaying?.call() ?? false;
    final curPath = playbackBus.currentPath?.call();
    String? path;
    int startPos = 0;
    if (playing && curPath != null && curPath.isNotEmpty) {
      path = curPath;
      startPos = playbackBus.currentPositionMs?.call() ?? 0;
    } else {
      path = await _pickSong();
    }
    if (path == null || !mounted) return;
    await _hostSession(path, startPos, gated: true);
  }

  /// The song's name as the playlist shows it (tidied, your edits first).
  String _songTitle(String path) {
    final a = displayArtistForPath(path);
    final t = displayTitleForPath(path);
    return a.isEmpty ? t : '$t — $a';
  }

  /// The bare file name (older capsules were labelled with it).
  String _fileTitle(String path) {
    final name = path.split(RegExp(r'[\\/]+')).last;
    return name.replaceAll(RegExp(r'\.[^.]+$'), '');
  }

  Future<String?> _pickSong() async {
    final paths = List<String>.from(playlistNotifier.value);
    final curPath = playbackBus.currentPath?.call();
    if (paths.isEmpty) {
      showToast(context, 'Open the music player and load some songs first.',
          type: ToastType.info);
      return null;
    }
    final scheme = Theme.of(context).colorScheme;
    final maxH = MediaQuery.of(context).size.height * 0.55;
    return showAdaptiveSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      // No theme outline — this sheet draws its own card.
      shape: const RoundedRectangleBorder(),
      builder: (ctx) => Container(
        margin: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(Radii.xl),
          border: Border.all(color: _accent.withValues(alpha: 0.22)),
          boxShadow: [
            BoxShadow(
                color: Colors.black.withValues(alpha: 0.28),
                blurRadius: Depth.lg,
                offset: const Offset(0, 8)),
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
                      color: scheme.outlineVariant,
                      borderRadius: BorderRadius.circular(2))),
              const SizedBox(height: 12),
              Row(children: [
                Container(
                  width: 38,
                  height: 38,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(Radii.md),
                  ),
                  child: Icon(Icons.headphones_rounded,
                      color: _accent, size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Play together',
                          style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 16,
                              color: scheme.onSurface)),
                      Text('Pick a track you\'ll both hear in sync',
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ),
              ]),
              const SizedBox(height: 10),
              Flexible(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxH),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: paths.length,
                    itemBuilder: (c, i) {
                      final t = displayTitleForPath(paths[i]);
                      final a = displayArtistForPath(paths[i]);
                      final isNow = paths[i] == curPath &&
                          (playbackBus.isPlaying?.call() ?? false);
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Material(
                          color: scheme.surfaceContainerHighest
                              .withValues(alpha: 0.5),
                          borderRadius: BorderRadius.circular(Radii.lg),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(Radii.lg),
                            onTap: () => Navigator.pop(ctx, paths[i]),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 10),
                              child: Row(children: [
                                Container(
                                  width: 40,
                                  height: 40,
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: isNow
                                        ? _accent
                                        : _accent.withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(Radii.md),
                                  ),
                                  // The song playing right now dances;
                                  // the others show their cover, the same
                                  // picture as in the playlist.
                                  child: isNow
                                      ? const PlayingBars(
                                          color: Colors.white, scale: 0.75)
                                      : SongArt(
                                          path: paths[i],
                                          title: t,
                                          artist: a,
                                          size: 40,
                                          radius: Radii.md,
                                          fallback: Icon(
                                              Icons.music_note_rounded,
                                              color: _accent,
                                              size: 19),
                                        ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(t,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600,
                                              color: scheme.onSurface)),
                                      if (a.isNotEmpty)
                                        Text(a,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                                fontSize: 12,
                                                color:
                                                    scheme.onSurfaceVariant)),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Icon(Icons.play_circle_fill_rounded,
                                    color: _accent, size: 26),
                              ]),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: 6),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _sendMoment({List<String> initialFiles = const []}) async {
    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (_) => _MomentComposer(accent: _accent, initialFiles: initialFiles),
    );
    if (result == null) return;
    if (!mounted) return;
    // "Dedicate" routes to the full dedication composer (song + mood + voice),
    // reachable from this one composer now.
    if (result['_dedicate'] == true) {
      await _composeDedication();
      return;
    }
    // Multi-photo: upload each image and pin one moment per photo, all sharing
    // the same caption.
    final items = result['_items'];
    if (items is List && items.isNotEmpty) {
      showToast(context, 'Uploading ${items.length} photo'
          '${items.length == 1 ? '' : 's'}…', type: ToastType.info);
      final caption = result['caption'] as String?;
      var ok = 0;
      for (final it in items) {
        final m = it as Map;
        final b = m['bytes'];
        if (b is! List<int>) continue;
        // 🔒 Locked on this phone when both of you can open it.
        String? url;
        try {
          url = await ApiService().uploadSpaceMedia(_id, b,
              filename: (m['filename'] ?? 'photo').toString(),
              mime: (m['mime'] ?? 'image/jpeg').toString(),
              kind: 'image');
        } catch (_) {}
        if (!mounted) return;
        if (url == null) continue;
        final saved = await ApiService().addMoment(
          _id,
          kind: 'photo',
          ref: url,
          caption: caption,
        );
        if (saved != null) ok++;
      }
      if (!mounted) return;
      if (ok > 0) {
        showToast(context,
            ok == 1 ? 'Moment pinned 💛' : '$ok moments pinned 💛',
            type: ToastType.success);
        _load();
        widget.onChanged?.call();
      } else {
        showToast(context, 'Could not save those photos',
            type: ToastType.error);
      }
      return;
    }
    String? ref = result['ref'] as String?;
    final bytes = result['_bytes'];
    if (bytes is List<int>) {
      showToast(context, 'Uploading…', type: ToastType.info);
      final mime = (result['_mime'] ?? '').toString();
      // 🔒 Locked on this phone when both of you can open it.
      String? url;
      try {
        url = await ApiService().uploadSpaceMedia(_id, bytes,
            filename: (result['_filename'] ?? 'moment').toString(),
            mime: mime,
            kind: mime.startsWith('image/')
                ? 'image'
                : mime.startsWith('video/')
                    ? 'video'
                    : mime.startsWith('audio/')
                        ? 'audio'
                        : 'file');
      } catch (_) {}
      if (!mounted) return;
      if (url == null) {
        showToast(context, 'Upload failed — try again', type: ToastType.error);
        return;
      }
      ref = url;
    }
    final saved = await ApiService().addMoment(
      _id,
      kind: (result['kind'] ?? 'note').toString(),
      ref: ref,
      caption: result['caption'] as String?,
    );
    if (!mounted) return;
    if (saved != null) {
      showToast(context, 'Moment pinned 💛', type: ToastType.success);
      _load();
      widget.onChanged?.call();
    } else {
      showToast(context, 'Could not save that moment', type: ToastType.error);
    }
  }

  /// "Thinking of you 💭" — the lightest touch across the bond. One tap fires a
  /// warm ping (socket + push) to the partner. No thread, no payload; just "I'm
  /// here". Debounced so a double-tap can't double-ping.
  Future<void> _nudge() async {
    if (_nudging) return;
    if (_partnerId == null) {
      showToast(context, 'No one to nudge in this space yet.',
          type: ToastType.info);
      return;
    }
    // A bond they haven't accepted yet never buzzes them (server agrees).
    final st = (_space['status'] ?? 'active').toString();
    if (st == 'pending_partner' || st == 'partner_left') {
      showToast(
          context,
          st == 'partner_left'
              ? 'They’ve unpinned this Space — nudges are paused'
              : 'Nudges start once they accept your bond 💞',
          type: ToastType.info);
      return;
    }
    setState(() => _nudging = true);
    var res = await ApiService().nudgePartner(_id);
    // One quiet retry: a blip (server restarting after a deploy, a flaky
    // connection) shouldn't cost the gesture.
    if (!res.ok && res.retry && mounted) {
      await Future.delayed(const Duration(milliseconds: 1200));
      if (mounted) res = await ApiService().nudgePartner(_id);
    }
    if (!mounted) return;
    setState(() => _nudging = false);
    showToast(
      context,
      res.ok ? 'Sent 💭 they will feel it' : res.msg,
      type: res.ok ? ToastType.success : ToastType.error,
    );
  }

  Future<void> _loadPartnerApp() async {
    if (_partnerId == null) return;
    final r = await ApiService().getPartnerApp(_id);
    if (!mounted || r == null) return;
    setState(() => _partnerApp = r['behind'] == true ? r : null);
  }

  /// Send my partner a personal "come join me on Aluta X" card.
  Future<void> _bringAlong() async {
    if (_bringing) return;
    setState(() => _bringing = true);
    final res = await ApiService().sendUpdateNudge(_id);
    if (!mounted) return;
    // They updated since this card was drawn: the server says they're on
    // the newest now — the card goes, and the toast says so warmly.
    final caughtUp = !res.ok && res.msg.contains('already on the newest');
    setState(() {
      _bringing = false;
      if (res.ok) _partnerApp = {...?_partnerApp, 'nudged': true};
      if (caughtUp) _partnerApp = null;
    });
    showToast(
      context,
      res.ok
          ? 'Sent 💞 they’ll see it on their phone'
          : caughtUp
              ? '$_partnerFirstName is on the newest Ozily now 💞'
              : res.msg,
      type: res.ok || caughtUp ? ToastType.success : ToastType.info,
    );
  }

  /// The "bring them along" banner: only while my partner is on an older
  /// Aluta. After the invite it stays as a quiet "invited" note until they
  /// arrive (then it's gone).
  Widget _bringAlongBanner(ColorScheme scheme) {
    final a = _partnerApp;
    if (a == null || _partnerId == null) return const SizedBox.shrink();
    final name = _partnerFirstName;
    final mine = (a['partner_version'] ?? '').toString();
    final latest = (a['latest'] ?? '').toString();
    final sent = a['nudged'] == true;
    final note = (a['note'] ?? '').toString().trim();
    final ink = readableOn(_accent);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
        decoration: _auraCard(scheme, tint: 0.12),
        child: Row(
          children: [
            const Text('💞', style: TextStyle(fontSize: 24)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      sent
                          ? 'Invited $name to Ozily $latest'
                          : '$name is still on Ozily $mine',
                      style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 14.5,
                          color: scheme.onSurface)),
                  const SizedBox(height: 2),
                  Text(
                      sent
                          ? 'You’ll hear the moment they arrive ✨'
                          : note.isEmpty
                              ? 'Bring them along to $latest'
                              : 'Bring them along — $note',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12.5, color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
            if (!sent) ...[
              const SizedBox(width: 8),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: _accent,
                  foregroundColor: ink,
                  shape: const StadiumBorder(),
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: _bringing ? null : _bringAlong,
                child: Text(_bringing ? 'Sending…' : 'Invite'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ── our playlist (shared crate) ─────────────────────────────────────────────
  /// Add a song to the shared crate: pick from your loaded library (title
  /// auto-filled) or type one by hand. Both partners see whatever lands here.
  Future<void> _addToPlaylist() async {
    if (_partnerId == null) {
      showToast(context, 'No one to build a playlist with yet.',
          type: ToastType.info);
      return;
    }
    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (_) => _PlaylistAddSheet(accent: _accent),
    );
    if (result == null) return;
    final ref = (result['ref'] ?? '').toString();
    String? audioUrl;
    // If the adder has the actual file, upload its bytes (ephemeral) so the
    // partner's device can cache it and EITHER of us can start a Listen
    // Together from a local copy — no fresh byte-streaming per session.
    if (!kIsWeb && ref.isNotEmpty) {
      try {
        final bytes = await readFileBytes(ref);
        if (bytes.isNotEmpty) {
          if (mounted) {
            showToast(context, 'Sharing the song with your partner…',
                type: ToastType.info);
          }
          // 🔒 Locked for the two of you when both Aluta can open it.
          audioUrl = await ApiService().uploadSpaceMedia(
            _id,
            bytes,
            filename: ref.split(RegExp(r'[\\/]+')).last,
            mime: _audioMimeFor(ref),
            kind: 'song',
            ephemeral: true,
          );
        }
      } catch (_) {}
    }
    final saved = await ApiService().addTrack(
      _id,
      title: (result['title'] ?? '').toString(),
      artist: result['artist'] as String?,
      ref: result['ref'] as String?,
      audioUrl: audioUrl,
    );
    if (!mounted) return;
    if (saved != null) {
      showToast(context, 'Added to your playlist 🎶', type: ToastType.success);
      _load();
      _prefetchPlaylistAudio();
    } else {
      showToast(context, 'Could not add that track', type: ToastType.error);
    }
  }

  /// The header's settings button: settings open in place under the pinned
  /// hero (the dashboard's cards make way); tapping it again closes them.
  Future<void> _editSpace() async {
    Haptics.tab();
    setState(() {
      _settingsOpen = !_settingsOpen;
      _section = null;
      _navDrawerOpen = false;
    });
  }

  /// From the drawer / rail: open settings (never toggles closed).
  void _openSettings() => setState(() {
        if (!_settingsOpen) Haptics.tab();
        _settingsOpen = true;
        _section = null;
        _navDrawerOpen = false;
        _guideOpen = false;
      });

  /// Back to the dashboard cards.
  void _goOverview() => setState(() {
        if (_section != null || _settingsOpen) Haptics.tab();
        _markSeen(_section);
        _settingsOpen = false;
        _section = null;
        _navDrawerOpen = false;
        _guideOpen = false;
      });

  void _openNavDrawer() => setState(() => _navDrawerOpen = true);

  void _toggleDrawerMore() => setState(() => _drawerMore = !_drawerMore);

  /// The phone drawer over [content] (the same rail as wide screens): slides
  /// in from the left over a scrim; tap out, its hide button or a swipe left
  /// closes it. Shared by the dashboard and the sections.
  Widget _withNavDrawer(ColorScheme scheme, Widget content, double maxWidth) {
    final drawerW = (maxWidth * 0.74).clamp(230.0, 330.0);
    return Stack(
      children: [
        Positioned.fill(child: content),
        // Swipe in from the left edge to open (as swiping left closes it).
        if (!_navDrawerOpen)
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: 18,
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragUpdate: (d) {
                if (d.delta.dx > 4) _openNavDrawer();
              },
            ),
          ),
        Positioned.fill(
          child: IgnorePointer(
            ignoring: !_navDrawerOpen,
            child: GestureDetector(
              onTap: () => setState(() => _navDrawerOpen = false),
              onHorizontalDragEnd: (d) {
                if ((d.primaryVelocity ?? 0) < 0) {
                  setState(() => _navDrawerOpen = false);
                }
              },
              child: AnimatedOpacity(
                opacity: _navDrawerOpen ? 1 : 0,
                duration: Motion.standard,
                child: Container(color: Colors.black.withValues(alpha: 0.4)),
              ),
            ),
          ),
        ),
        AnimatedPositioned(
          duration: Motion.emphasized,
          curve: Curves.easeOutCubic,
          top: 0,
          bottom: 0,
          width: drawerW,
          left: _navDrawerOpen ? 0 : -(drawerW + 24),
          child: GestureDetector(
            onHorizontalDragEnd: (d) {
              if ((d.primaryVelocity ?? 0) < 0) {
                setState(() => _navDrawerOpen = false);
              }
            },
            child: _sectionSidebar(
              scheme,
              onClose: () => setState(() => _navDrawerOpen = false),
            ),
          ),
        ),
      ],
    );
  }

  Widget _settingsPanel() => _EditSpaceSheet(
        key: const ValueKey('space-settings'),
        initialName: deriveSpaceName(_space, widget.myUserId),
        initialTheme: (_space['theme'] as String?) ?? 'coral',
        initialPrimary: _space['is_primary'] == true,
        spaceId: _id,
        initialBackgroundUrl: _space['background_url'] as String?,
        initialBackgroundStyle: _space['background_style'] as String?,
        apiBase: widget.apiBase,
        inTuneUnlocked: _hasStreakUnlock('theme_in_tune'),
        onSpaceUpdated: (m) {
          if (mounted) setState(() => _space = {..._space, ...m});
        },
        onDone: _onSettingsDone,
        onPreviewTheme: (k) => setState(() => _previewTheme = k),
      );

  // The settings return 'saved' (name/theme/hero changed), 'unpin' (the user
  // chose Unpin from inside settings), or null (back).
  Future<void> _onSettingsDone(String? result) async {
    if (!mounted) return;
    setState(() {
      _settingsOpen = false;
      // Saved: the server copy now carries it. Back: the old colour returns.
      if (result == 'saved' && _previewTheme != null) {
        _space = {..._space, 'theme': _previewTheme};
      }
      _previewTheme = null;
    });
    if (result == 'saved') {
      await _load(keepCurrent: true);
      widget.onChanged?.call();
    } else if (result == 'unpin') {
      // Unpin now lives inside settings; run the same confirm-and-remove flow.
      await _unpin();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Back on the dashboard from a section: its icon and name glide home.
    final was = _shownSection;
    _shownSection = _section;
    _homeBound = was != null &&
        _section == null &&
        !_settingsOpen &&
        !(MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    if (was != null && _section == null && !_settingsOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _homeBound = false;
        if (mounted && _section == null) _glideHome(was);
      });
    }
    final title = deriveSpaceName(_space, widget.myUserId);
    final moments = ((_space['moments'] as List?) ?? const [])
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();

    // Back (Android system back button OR the edge-swipe-back gesture) should
    // step BACK THROUGH Our Space's own layers first — close an open nav drawer,
    // then a section → the dashboard — and only dismiss the whole page once
    // we're already on the dashboard. Without this, an edge swipe inside a
    // section popped the entire popup straight back to Harmony/Circle.
    final shell = AppPopupShell(
      title: 'Our Space',
      icon: Icons.favorite_rounded,
      // The couple's own colour on the title (the ribbon look).
      titleTint:
          spaceThemeColor(_previewTheme ?? _space['theme'] as String?),
      // Our Space takes the WHOLE screen — an immersive, focused surface for the
      // couple, not a card floating over the app. The minimize control (below)
      // + the minimize-down animation bring you back out.
      fullScreen: true,
      // The dismiss control reads as "minimize" (paired with the minimize-down
      // exit animation), so ducking out to Circle feels like tucking the page
      // away rather than closing it.
      closeIcon: Icons.close_fullscreen_rounded,
      closeTooltip: 'Minimize',
      // A soft ambient backdrop (theme-tinted wash + corner glows) so the hero
      // and tiles float on atmosphere instead of a flat white sheet.
      backdrop: _pageBackdrop(scheme),
      // Header controls rendered as raised 3D chips to match the page's depth.
      raisedActions: true,
      // Wider than the default popup so the two-column (summary rail + content)
      // layout has real room on desktop/web/tablet. Narrow screens still get a
      // near-full-width card and the single-column stack.
      desktopMaxWidth: 1140,
      // The default close chip is suppressed; Minimize lives inside the grouped
      // cluster below so the top-right reads as ONE connected control.
      showClose: false,
      headerAction: _headerCluster(scheme),
      // A section takes over the body as a full page BELOW this header (the
      // "Our Space" title + minimize stay visible); its own back arrow returns.
      // The two views cross-fade while the incoming one gently RISES and the
      // outgoing one SETTLES — so opening/closing a section eases in and out
      // instead of snapping, without the tile-anchored zoom (which read as too
      // busy for an in-body switch).
      // Overview, the sections and Settings are one row of places (the
      // rail's order), so every move between them — not only section to
      // section — plays Aluta's chosen transition from the right side.
      builder: (context, isWide) => SectionSwitch(
        forward: _placeForward(),
        child: _section == null
            ? OzilyRefresh(
                key: const ValueKey('dashboard'),
                onRefresh: _load,
                child: FlightReveal(
                  place: 'space',
                  enabled: false,
                  awaitHome: _homeBound,
                  rise: 0,
                  child: _spaceDashboard(scheme, title, moments),
                ),
              )
            : Padding(
                key: const ValueKey('section'),
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
                // As a chat: the section shows in step with its card's icon
                // and name gliding into its header, and fades away as they
                // glide home.
                child: FlightReveal(
                    place: 'space', child: _sectionScaffold(scheme)),
              ),
      ),
    );

    return PopScope(
      // Only let the route itself pop when we're already at the top level (the
      // dashboard, no drawer showing). Otherwise we intercept back and unwind
      // one layer at a time below.
      canPop: _section == null && !_navDrawerOpen && !_settingsOpen,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (_settingsOpen) {
          setState(() => _settingsOpen = false);
        } else if (_navDrawerOpen) {
          setState(() => _navDrawerOpen = false);
        } else if (_section != null) {
          // Return to the Our Space dashboard instead of closing the page — the
          // section genies back into the tile it came from.
          setState(() {
            _markSeen(_section);
            _section = null;
          });
        }
      },
      // Shared Harmony: if my partner has Together, our Space is in
      // Harmony for me too (this page only).
      child: SharedHarmony(
        // A 1:1 bond only (a group Space has no single "partner").
        ownerId: _others.length == 1 ? _partnerId : null,
        ownerName: _partnerShown(''),
        child: shell,
      ),
    );
  }

  /// A custom PHOTO background. On a portrait-ish area it fills with cover; on
  /// a WIDER-than-tall area (desktop/tablet) a single portrait can't cover the
  /// width, so it scales to full height and TILES horizontally — no blank space.
  /// A soft scrim keeps the hero, tiles and text readable over any photo.
  // Memoize the on-device lookup per background URL so rebuilds (resize,
  // setState) reuse the same Future instead of re-hitting disk/network.
  String? _bgFutureUrl;
  Future<File?>? _bgFuture;
  /// From a diary entry grown out of a kept moment: hop to the Pinned moments
  /// wall and glide to that very moment, with a brief glow so it's easy to spot.
  void _jumpToMoment(int momentId) {
    final order = _visibleSections().map((s) => s.$1).toList();
    _sectionFrom = _section == null ? -1 : order.indexOf(_section!);
    if (_section != 'moments') Haptics.tab();
    setState(() {
      _section = 'moments';
      _navDrawerOpen = false;
    });
    // Wait out the section transition, glide the card on screen, and only
    // then let it breathe once (the same "here it is" as everywhere).
    Future.delayed(const Duration(milliseconds: 320), () async {
      if (!mounted) return;
      var ctx = _momentKeys[momentId]?.currentContext;
      // Not built yet (further down the lazy list): step down until it is.
      for (var i = 0;
          i < 40 &&
              (ctx == null || !ctx.mounted) &&
              _momentsScroll.hasClients &&
              _momentsScroll.offset < _momentsScroll.position.maxScrollExtent;
          i++) {
        final p = _momentsScroll.position;
        _momentsScroll.jumpTo(
            (p.pixels + p.viewportDimension).clamp(0.0, p.maxScrollExtent));
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;
        ctx = _momentKeys[momentId]?.currentContext;
      }
      if (ctx != null && ctx.mounted) {
        await Scrollable.ensureVisible(
          ctx,
          duration: Motion.slow,
          curve: Curves.easeOutCubic,
          alignment: 0.12,
        );
      }
      if (!mounted) return;
      setState(() => _highlightMomentId = momentId);
      Future.delayed(const Duration(milliseconds: 1800), () {
        if (mounted && _highlightMomentId == momentId) {
          setState(() => _highlightMomentId = null);
        }
      });
    });
  }
  void _openDiary([Offset? origin]) => _goSection('diary');

  // The place of the section I came from (which side the next one enters).
  int _sectionFrom = -1;

  // Overview (-1) · sections (0…) · Settings (last): which way the page
  // last moved. Updated only when the place changes, so rebuilds during a
  // transition never flip its direction halfway.
  int _shownPlace = -1;
  bool _shownForward = true;
  bool _placeForward() {
    final place = _settingsOpen
        ? 999
        : _section == null
            ? -1
            : _visibleSections().map((s) => s.$1).toList().indexOf(_section!);
    if (place != _shownPlace) {
      _shownForward = place > _shownPlace;
      _shownPlace = place;
    }
    return _shownForward;
  }

  void _goSection(String key, {bool glide = true}) {
    if (key != _section) Haptics.tab();
    if (glide && _section == null && !_settingsOpen) _glideIn(key);
    // Which way the new section comes from: its place vs. the one I'm on.
    final order = _visibleSections().map((s) => s.$1).toList();
    _sectionFrom = _section == null ? -1 : order.indexOf(_section!);
    setState(() {
        _markSeen(_section);
        _markSeen(key);
        _section = key;
        _navDrawerOpen = false;
        _guideOpen = false;
        _settingsOpen = false;
      });
  }

  // ── Section navigation (master–detail) ────────────────────────────────────
  /// The sections available for this Space (playlist + diary only when paired).
  List<(String, IconData, String)> _visibleSections() {
    final pair = _partnerId != null;
    return [
      if (pair) ('playlist', Icons.queue_music_rounded, 'Our Playlist'),
      ('moments', Icons.favorite_rounded, 'Pinned moments'),
      if (pair) ('diary', Icons.menu_book_rounded, 'Our Diary'),
      if (pair) ('capsule', Icons.card_giftcard_rounded, 'Love capsule'),
      if (pair) ('letters', Icons.mark_email_unread_rounded, 'Love letters'),
      // The two of you's shared money record (always on for a bond).
      if (pair)
        ('wallet', Icons.account_balance_wallet_rounded, 'Our Wallet Diary'),
    ];
  }

  /// Wide: a persistent left rail beside the content. Narrow: the content full
  /// width with a left DRAWER (the same rail) that slides in over it — opened by
  /// the header's list button, dismissed by tapping out, its minimize button, or
  /// a swipe to the left.
  Widget _sectionScaffold(ColorScheme scheme) {
    // Fixed NOW: while closing, this page keeps rebuilding as it fades out —
    // reading the live _section there (already null) broke the fade.
    final sec = _section;
    if (sec == null) return const SizedBox.shrink();
    final order = _visibleSections().map((s) => s.$1).toList();
    return LayoutBuilder(
      builder: (ctx, c) {
        final wide = c.maxWidth >= 720;
        // Section → section: Aluta's chosen transition (Appearance →
        // Section transitions), from the side the new one sits on — like
        // Circle, Glow and Harmony · Circle · Glow.
        final rawContent = SectionSwitch(
          forward: order.indexOf(sec) >= _sectionFrom,
          child: KeyedSubtree(
            key: ValueKey('space-sec-$sec'),
            child: _sectionContent(
              scheme,
              wide,
              sec,
              onMenu: wide ? null : () => setState(() => _navDrawerOpen = true),
            ),
          ),
        );
        // Keep rawContent as a STABLE first child of the Stack whether the
        // guide is open or not — toggling only adds/removes the overlay layer.
        // (Conditionally wrapping remounted the subtree, which broke the diary
        // PageView and left a blank page after closing the guide.)
        final content = Stack(children: [
          rawContent,
          if (_guideOpen && _section != null)
            Positioned.fill(
                child: _sectionGuideOverlay(scheme, sec)),
        ]);
        if (wide) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: 214, child: _sectionSidebar(scheme)),
              const SizedBox(width: 12),
              Expanded(child: content),
            ],
          );
        }
        return _withNavDrawer(scheme, content, c.maxWidth);
      },
    );
  }

  /// A section's chrome: header (optional list button + back to dashboard +
  /// icon + title), a scrolling body, and an optional footer bar.
  /// The little "?" in a section header that opens that section's in-page guide.
  Widget _guideButton(ColorScheme scheme) {
    return IconButton(
      tooltip: 'How this works',
      visualDensity: VisualDensity.compact,
      icon: Icon(Icons.help_outline_rounded, size: 20, color: _accent),
      onPressed: () => setState(() => _guideOpen = true),
    );
  }

  /// Per-section guide copy: (title, tagline, steps[icon, head, body]). Add a
  /// case here whenever a new feature section is introduced — the "?" button and
  /// the overlay come for free from _sectionPanel / _sectionScaffold.
  (String, String, List<(IconData, String, String)>) _sectionGuideData(
      String section) {
    switch (section) {
      case 'playlist':
        return (
          'Our Playlist',
          'Your shared soundtrack — and a way to listen as one.',
          [
            (Icons.auto_awesome_rounded, 'Your song, up top',
                'The card at the top shows your current song, days-in-a-song and your streak — the heartbeat of the bond.'),
            (Icons.add_rounded, 'Add songs together',
                'Tap “Add song” to drop a track into your shared crate. Both of you see everything that lands here.'),
            (Icons.play_arrow_rounded, 'Listen together',
                'Tap “Listen together” to play a song in sync — the other person hears it too, and either of you can pause or skip.'),
            (Icons.favorite_rounded, 'It grows on its own',
                'Songs you dedicate or keep from a chat quietly flow in here, memo’d with the moment.'),
          ],
        );
      case 'moments':
        return (
          'Pinned moments',
          'A private wall for the little things worth keeping.',
          [
            (Icons.add_a_photo_rounded, 'Pin anything',
                'Tap “Send a moment” to pin a photo, video, voice note, file, song or a note — just the two of you.'),
            (Icons.emoji_emotions_rounded, 'React & comment',
                'React with any emoji and leave comments on a moment, exactly like the diary.'),
            (Icons.title_rounded, 'Captions sit on the media',
                'Add a line and it floats, bold, over the bottom of the photo or video.'),
            (Icons.menu_book_rounded, 'Carry it to the diary',
                'Tap “Write about this in Our Diary” to grow a moment into a full memory — its photo links back here.'),
            (Icons.card_giftcard_rounded, 'Dedications live here',
                'A dedication (a song + a mood + a voice note) shows up right in this same feed.'),
          ],
        );
      case 'diary':
        return (
          'Our Diary',
          'A shared notebook — memories behind you, plans ahead.',
          [
            (Icons.edit_rounded, 'Write a memory or a plan',
                'Tap “Write in our diary”. A plan can carry a date and a gentle reminder.'),
            (Icons.brush_rounded, 'Your own handwriting',
                'Pick a font for your memories — each person’s entries keep their own hand on the shared page.'),
            (Icons.swipe_rounded, 'Turn the pages',
                'Swipe, or tap the folded dog-ear corner, to move between memories.'),
            (Icons.forum_rounded, 'React & discuss',
                'Both of you can react and comment on any entry.'),
            (Icons.push_pin_rounded, 'Kept from a moment',
                'A memory grown from a pinned moment shows its photo at the top — tap it to jump back to the moment.'),
          ],
        );
      case 'capsule':
        return (
          'Love capsule',
          'A song + a message, sealed until a moment you choose.',
          [
            (Icons.schedule_send_rounded, 'Seal a surprise',
                'Tap “Seal a capsule”: pick a song, write a message, and choose the date and time it unlocks.'),
            (Icons.headphones_rounded, 'Two modes',
                '“Just a message”, or “Listen together” — which opens into a 3-2-1 press-play when it unlocks.'),
            (Icons.lock_clock_rounded, 'Sealed until then',
                'The song and message stay hidden — both of you only see a countdown.'),
            (Icons.notifications_active_rounded, 'Opens right on time',
                'You both get a ping the moment it unlocks. Then tap “Open the capsule”.'),
            (Icons.close_rounded, 'Change your mind',
                'The sender can cancel a capsule any time before it unlocks.'),
          ],
        );
      case 'letters':
        return (
          'Love letters',
          'Every secret heart you\'ve traded, kept to reread.',
          [
            (Icons.favorite_rounded, 'Send one from chat',
                'Tap the ♡ in the composer, pick a mood, write your note. They hold the heart to open it.'),
            (Icons.hourglass_top_rounded, 'Seal it for later',
                'Choose “Open anytime” → a moment (tonight, a birthday…). It stays sealed — even to you — until then.'),
            (Icons.lock_rounded, 'Private by default',
                'With “Lock secret hearts” on, opening asks for your fingerprint, face or PIN, and open letters reseal on their own.'),
            (Icons.mark_email_read_rounded, 'Know it landed',
                'Under a heart you sent you\'ll see “Opened 💗” the moment they open it.'),
          ],
        );
      case 'wallet':
        return (
          'Our Wallet Diary',
          'Shared money, kept straight — between the two of you.',
          [
            (Icons.add_rounded, 'Record it together',
                'Tap “Add entry”: a contribution, an expense, something one of you paid from your own pocket, a refund, a loan or a repayment.'),
            (Icons.account_balance_wallet_rounded, 'Always in balance',
                'The card at the top shows what the pot holds, what came in and what was spent — and who owes what.'),
            (Icons.verified_outlined, 'Nothing put on you without a ✓',
                'An entry that says one of you owes the pot waits for that person to confirm it.'),
            (Icons.edit_rounded, 'Fix, never erase',
                'Tap an entry you added to correct or cancel it. The old one stays in the history, crossed out.'),
            (Icons.lock_rounded, 'Locked to the two of you',
                'Amounts and notes are locked on your phone before they leave it — not even Ozily can read them.'),
          ],
        );
      default:
        return (
          'This section',
          'A quick guide to getting the most from it.',
          const [],
        );
    }
  }

  /// The in-page guide overlay for [section]: a card over the section body with
  /// a title + close (X); dismiss by the X, tapping the dimmed backdrop, or a
  /// swipe DOWN (mobile). Reused by every section via _sectionScaffold.
  Widget _sectionGuideOverlay(ColorScheme scheme, String section) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final (title, tagline, steps) = _sectionGuideData(section);
    void close() => setState(() => _guideOpen = false);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: close, // tap the dimmed backdrop to dismiss
      child: Container(
        color: Colors.black.withValues(alpha: 0.45),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(14),
        child: GestureDetector(
          onTap: () {}, // swallow taps inside the card
          onVerticalDragEnd: (d) {
            if ((d.primaryVelocity ?? 0) > 180) close(); // swipe down to close
          },
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 520,
              maxHeight: MediaQuery.of(context).size.height * 0.74,
            ),
            child: Container(
              decoration: BoxDecoration(
                color: isDark
                    ? scheme.surfaceContainerHigh
                    : scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(Radii.xl),
                border: Border.all(color: _accent.withValues(alpha: 0.30)),
                boxShadow: [
                  BoxShadow(
                      color: Colors.black.withValues(alpha: 0.28),
                      blurRadius: Depth.lg,
                      offset: const Offset(0, 10)),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Drag handle (also a swipe-down affordance on mobile).
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                          color: scheme.outlineVariant,
                          borderRadius: BorderRadius.circular(2)),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 8, 4),
                    child: Row(
                      children: [
                        Icon(Icons.lightbulb_rounded,
                            size: 20, color: _accent),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(title,
                                  style: TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 16.5,
                                      color: scheme.onSurface)),
                              const SizedBox(height: 1),
                              Text(tagline,
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: scheme.onSurfaceVariant)),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close',
                          icon: Icon(Icons.close_rounded,
                              color: scheme.onSurfaceVariant),
                          onPressed: close,
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: scheme.outlineVariant),
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                      itemCount: steps.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                      itemBuilder: (ctx, i) {
                        final (icon, head, body) = steps[i];
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                color: _accent.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(Radii.md),
                              ),
                              child: Icon(icon, size: 18, color: _accent),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(head,
                                      style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 13.5,
                                          color: scheme.onSurface)),
                                  const SizedBox(height: 2),
                                  Text(body,
                                      style: TextStyle(
                                          fontSize: 12.5,
                                          height: 1.35,
                                          color: scheme.onSurfaceVariant)),
                                ],
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                            backgroundColor: _accent,
                            foregroundColor: readableOn(_accent)),
                        onPressed: close,
                        child: const Text('Got it'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ── Our Diary — the full-page book ────────────────────────────────────────
  /// The diary as a book: a slim back bar, then the memories as ruled-paper
  /// pages you turn one at a time, and a "write" button. Plans sit behind a
  /// small chip so the book stays about memories.
  Widget _diaryBookView(ColorScheme scheme, bool isWide,
      {VoidCallback? onMenu}) {
    // Read like a journal: oldest memory first, newest last.
    final mems = List<Map<String, dynamic>>.from(_memories)
      ..sort((a, b) => (a['created_at'] ?? '')
          .toString()
          .compareTo((b['created_at'] ?? '').toString()));
    return Column(
      children: [
        // (List button on narrow) + back to the dashboard + title + page count.
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 2, 2, 8),
          child: Row(
            children: [
              // ONE segmented nav control (sections | back on narrow, just back
              // on wide) instead of two separate chips crowding the corner.
              _diaryNavCluster(scheme, onMenu),
              const SizedBox(width: 10),
              // Its card's icon glides in here (its name differs: no name).
              AvatarFlightTarget(
                  place: 'space',
                  faceSize: null,
                  tag: 'Our Diary',
                  child: Icon(Icons.menu_book_rounded, color: _accent, size: 20)),
              const SizedBox(width: 6),
              // Just "Diary" here — "Our Diary" reads awkwardly right beneath the
              // "Our Space" app header.
              Text('Diary',
                  style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 16,
                      color: scheme.onSurface)),
              const Spacer(),
              if (_plans.isNotEmpty) ...[
                _diaryPlansStrip(scheme, compact: !isWide),
                const SizedBox(width: 8),
              ],
              _guideButton(scheme),
              // Page count is already shown by the dots below — no separate label.
            ],
          ),
        ),
        Expanded(
          child: mems.isEmpty
              ? SingleChildScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  child: _diaryEmpty(scheme))
              : Stack(
                  children: [
                    Positioned.fill(
                      // Let a mouse/trackpad DRAG turn pages on desktop, just
                      // like a finger swipe on mobile (PageView ignores mouse
                      // drag by default).
                      child: ScrollConfiguration(
                        behavior: ScrollConfiguration.of(context).copyWith(
                          dragDevices: const {
                            PointerDeviceKind.touch,
                            PointerDeviceKind.mouse,
                            PointerDeviceKind.trackpad,
                            PointerDeviceKind.stylus,
                          },
                        ),
                        child: PageView.builder(
                        controller: _diaryPageCtrl,
                        itemCount: mems.length,
                        onPageChanged: (i) =>
                            setState(() => _diaryPage = i),
                        itemBuilder: (ctx, i) => AnimatedBuilder(
                          animation: _diaryPageCtrl,
                          builder: (ctx, child) {
                            // Turning-page depth: the centred page is full size,
                            // neighbours shrink slightly like leaves of a book.
                            // Read safely: while the section changes the
                            // controller can briefly have no single position
                            // (.position would throw → a grey error box).
                            double t = 0;
                            final ps = _diaryPageCtrl.positions;
                            if (ps.length == 1) {
                              final pos = ps.first;
                              if (pos.hasContentDimensions &&
                                  pos.hasPixels &&
                                  pos.viewportDimension > 0) {
                                final pg = _diaryPageCtrl.page;
                                if (pg != null && pg.isFinite) t = pg - i;
                              }
                            }
                            final scale =
                                (1 - (t.abs() * 0.10)).clamp(0.88, 1.0);
                            return Center(
                              child:
                                  Transform.scale(scale: scale, child: child),
                            );
                          },
                          child: _memoryBookPage(
                              scheme, mems[i], i, mems.length),
                        ),
                        ),
                      ),
                    ),
                    // Page turning now lives on the page itself as a DOG-EAR
                    // corner you tap or drag (see _memoryBookPage) — more
                    // book-like, and it never covers the writing.
                  ],
                ),
        ),
        // Page dots — which page you're on, and how many there are.
        if (mems.length > 1)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (int i = 0; i < mems.length; i++)
                  AnimatedContainer(
                    duration: Motion.quick,
                    curve: Curves.easeOut,
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    width: i == _diaryPage ? 18 : 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: i == _diaryPage
                          ? _accent
                          : _accent.withValues(alpha: 0.3),
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
              ],
            ),
          ),
        // Consistent with every other section's footer action.
        _footerBar(_footerPrimary(
            'Write in our diary', Icons.edit_rounded, _addDiaryEntry)),
      ],
    );
  }

  /// The section header's single segmented nav control, shared by every Our
  /// Space section (Diary, Pinned moments, Playlist, …): on narrow screens it
  /// holds [sections | back] as one connected pill; on wide screens (no drawer)
  /// it's just [back]. One unit reads calmer than two separate floating chips.
  Widget _diaryNavCluster(ColorScheme scheme, VoidCallback? onMenu) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    Widget seg(IconData icon, String tip, VoidCallback onTap) => Tooltip(
          message: tip,
          child: InkResponse(
            onTap: onTap,
            radius: 26,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Icon(icon, size: 20, color: _accent),
            ),
          ),
        );
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.lg),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: isDark
              ? [scheme.surfaceContainerHigh, scheme.surfaceContainer]
              : [Colors.white, scheme.surfaceContainerHighest],
        ),
        border: Border.all(color: _accent.withValues(alpha: 0.45)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.36 : 0.12),
            blurRadius: Depth.sm,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(Radii.lg),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (onMenu != null) ...[
              seg(Icons.view_sidebar_rounded, 'Sections', onMenu),
              Container(
                  width: 1,
                  height: 22,
                  color: _accent.withValues(alpha: 0.22)),
            ],
            // Same exit as the rail's Overview: marks the section seen.
            seg(Icons.arrow_back_rounded, 'Back', _goOverview),
          ],
        ),
      ),
    );
  }

  // ── Dedications (an in-body section, like the other tiles) ────────────────

  Future<void> _composeDedication() async {
    final created = await showAdaptiveSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (_) => _DedicateComposeSheet(spaceId: _id, accent: _accent),
    );
    if (created == true && mounted) _load();
  }

  Future<void> _composeCapsule() async {
    final created = await showAdaptiveSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (_) => _CapsuleComposeSheet(spaceId: _id, accent: _accent),
    );
    if (created == true && mounted) _load();
  }

  /// A sync-listen capsule's "press play together" — a shared 3-2-1 countdown,
  /// then the synchronized listen-together session.
  Future<void> _pressPlayTogether() async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.72),
      builder: (_) => _PressPlayCountdown(accent: _accent),
    );
    if (!mounted) return;
    await _listenTogether();
  }

  // ── "In tune" streak (§5.7) ───────────────────────────────────────────────
  Future<void> _fetchStreak() async {
    final s = await ApiService().getStreak(_id);
    if (!mounted || s == null) return;
    setState(() => _streak = s);
    _afterStreak(s);
  }

  void _afterStreak(Map<String, dynamic> s) {
    // Apply earned cosmetics: the Anniversary Vinyl disc becomes selectable in
    // the player once the bond has reached the 30-day milestone.
    if (_hasStreakUnlock('disc_anniversary')) {
      PlayerStyleController.instance.unlockAnniversary();
    }
    // How close we are, for the locked disc in Player style.
    final days = (s['current_days'] as num?)?.toInt();
    if (days != null) PlayerStyleController.instance.noteStreak(days);
    final nu = (s['new_unlocks'] as List?) ?? const [];
    if (nu.isNotEmpty) _showUnlockToast(nu);
  }

  // Ask which months have a recap; keep the most recent finished one for the
  // dashboard card ("Our <Month> is ready").
  Future<void> _fetchRecap() async {
    final r = await ApiService().listRecaps(_id);
    if (!mounted) return;
    final ready = (r?['latest_ready'] as Map?)?.cast<String, dynamic>();
    setState(() => _recapReady = ready);
  }

  // ── Today's "Us" question (hub card) ──────────────────────────────────────
  Widget _dailyQuestionCard(ColorScheme scheme) {
    final q = (_space['question'] as Map?)?.cast<String, dynamic>();
    if (q == null) return const SizedBox.shrink();
    final prompt = (q['prompt'] as Map?)?.cast<String, dynamic>() ?? const {};
    final body = (prompt['body'] ?? '').toString();
    if (body.isEmpty) return const SizedBox.shrink();
    final kind = (prompt['kind'] ?? 'text').toString();
    final answered = q['answered'] == true;
    final revealed = q['revealed'] == true;
    final partnerName = _others.isEmpty
        ? (q['partner_name'] ?? 'your partner').toString()
        : _partnerFirstName;
    final myAns = (q['my_answer'] as Map?)?.cast<String, dynamic>();
    final partnerAns = (q['partner_answer'] as Map?)?.cast<String, dynamic>();
    // Both answered (and no mood to mend): fold to a small chip so the
    // dashboard gets its room back; tap to read the answers.
    final foldMismatch = kind == 'mood' &&
        (myAns?['mood'] ?? '').toString().trim().isNotEmpty &&
        (partnerAns?['mood'] ?? '').toString().trim().isNotEmpty &&
        (myAns?['mood'] ?? '').toString().trim() !=
            (partnerAns?['mood'] ?? '').toString().trim();
    if (revealed && !_qExpanded && !foldMismatch) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Material(
          color: Color.alphaBlend(
              _accent.withValues(alpha: 0.08), scheme.surface),
          shape: StadiumBorder(
              side: BorderSide(color: _accent.withValues(alpha: 0.25))),
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: () => setState(() => _qExpanded = true),
            child: Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  Icon(Icons.check_circle_rounded, size: 18, color: _accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                        'You both answered today\'s question',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface)),
                  ),
                  Text('See answers',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: _accent)),
                  Icon(Icons.expand_more_rounded, size: 18, color: _accent),
                ],
              ),
            ),
          ),
        ),
      );
    }

    Widget content;
    if (revealed) {
      final myMood = (myAns?['mood'] ?? '').toString().trim();
      final partnerMood = (partnerAns?['mood'] ?? '').toString().trim();
      final moodMismatch = kind == 'mood' &&
          myMood.isNotEmpty &&
          partnerMood.isNotEmpty &&
          myMood != partnerMood;
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _answerBubble(scheme, 'You', myAns, kind),
          const SizedBox(height: 8),
          _answerBubble(scheme, partnerName, partnerAns, kind),
          if (moodMismatch) ...[
            const SizedBox(height: 10),
            _moodRemedyRow(scheme),
          ],
        ],
      );
    } else if (answered) {
      content = Row(
        children: [
          Icon(Icons.hourglass_top_rounded,
              size: 16, color: scheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Text('Answered — waiting for $partnerName…',
                style: TextStyle(
                    fontSize: 12.5, color: scheme.onSurfaceVariant)),
          ),
        ],
      );
    } else if (kind == 'music') {
      content = Align(
        alignment: Alignment.centerLeft,
        child: FilledButton.icon(
          style: FilledButton.styleFrom(
              backgroundColor: _accent,
              visualDensity: VisualDensity.compact),
          onPressed: _qSubmitting ? null : _answerWithSong,
          icon: const Icon(Icons.library_music_rounded, size: 18),
          label: const Text('Pick your song'),
        ),
      );
    } else if (kind == 'mood') {
      content = Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final m in _kMoods) _moodChip(scheme, m[0], m[1]),
        ],
      );
    } else {
      content = Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              controller: _qAnswerCtrl,
              focusNode: _qFocus,
              minLines: 1,
              maxLines: 3,
              maxLength: 240,
              buildCounter: (context,
                      {required int currentLength,
                      required bool isFocused,
                      int? maxLength}) =>
                  null,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                hintText: 'Your answer…',
                isDense: true,
                filled: true,
                fillColor: scheme.surface,
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(Radii.md),
                    borderSide: BorderSide.none),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
            ),
          ),
          const SizedBox(width: 8),
          // A filled round key, like every other action on the page.
          IconButton.filled(
            style: IconButton.styleFrom(
              backgroundColor: _accent,
              foregroundColor: readableOn(_accent),
              fixedSize: const Size(40, 40),
            ),
            icon: const Icon(Icons.send_rounded, size: 19),
            onPressed: _qSubmitting ? null : _submitTextAnswer,
          ),
        ],
      );
    }

    return Container(
      key: _qCardKey,
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: _auraCard(scheme),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _eyebrow(
                  kind == 'music'
                      ? Icons.music_note_rounded
                      : kind == 'mood'
                          ? Icons.mood_rounded
                          : Icons.favorite_rounded,
                  "Today's question"),
              const Spacer(),
              if (revealed)
                GestureDetector(
                  onTap: _openQuestionArchive,
                  child: Text('Past',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurfaceVariant)),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(body,
              style: TextStyle(
                  fontSize: 14.5,
                  height: 1.3,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface)),
          const SizedBox(height: 12),
          content,
        ],
      ),
    );
  }

  Future<void> _submitTextAnswer() async {
    final text = _qAnswerCtrl.text.trim();
    if (text.isEmpty) {
      showToast(context, 'Write a short answer first.', type: ToastType.info);
      return;
    }
    await _sendAnswer(answerText: text);
  }

  Future<void> _answerWithSong() async {
    final picked = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (_) => _PlaylistAddSheet(accent: _accent),
    );
    if (picked == null || !mounted) return;
    await _sendAnswer(
      trackTitle: (picked['title'] ?? '').toString(),
      trackArtist: picked['artist'] as String?,
      trackRef: picked['ref'] as String?,
    );
  }

  // Mood-variant options for the daily question (emoji + label). Stored as
  // "<emoji> <label>" so both the picker and the reveal read the same string.
  static const List<List<String>> _kMoods = [
    ['🥰', 'loved'],
    ['😊', 'happy'],
    ['😌', 'calm'],
    ['🤗', 'grateful'],
    ['🥳', 'excited'],
    ['🥺', 'missing you'],
    ['😟', 'anxious'],
    ['😔', 'low'],
    ['😤', 'frustrated'],
    ['😴', 'tired'],
  ];

  Future<void> _sendAnswer({
    String? answerText,
    String? trackTitle,
    String? trackArtist,
    String? trackRef,
    String? mood,
  }) async {
    setState(() => _qSubmitting = true);
    final res = await ApiService().answerQuestion(
      _id,
      answerText: answerText,
      trackTitle: trackTitle,
      trackArtist: trackArtist,
      trackRef: trackRef,
      mood: mood,
    );
    if (!mounted) return;
    setState(() => _qSubmitting = false);
    if (res != null) {
      setState(() {
        _space['question'] = res;
        _qAnswerCtrl.clear();
      });
      // Answering is a meaningful act — refresh the streak so it reflects today.
      if (_partnerId != null) _fetchStreak();
      showToast(
        context,
        res['revealed'] == true
            ? 'You both answered — revealed 💞'
            : 'Answer saved — waiting for your partner 💬',
        type: ToastType.success,
      );
    } else {
      showToast(context, 'Could not send your answer', type: ToastType.error);
    }
  }

  Future<void> _openQuestionArchive() async {
    final data = await ApiService().getQuestionArchive(_id);
    if (!mounted) return;
    final items = ((data?['items'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
    final scheme = Theme.of(context).colorScheme;
    await showAdaptiveSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        maxChildSize: 0.9,
        builder: (ctx, controller) => ListView(
          controller: controller,
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
          children: [
            Text('Past questions',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurface)),
            const SizedBox(height: 12),
            if (items.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Text('No answered questions yet.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: scheme.onSurfaceVariant)),
              )
            else
              for (final it in items) _archiveItem(scheme, it),
          ],
        ),
      ),
    );
  }

  // Small badge describing how a track entered the soundtrack. Manual adds get
  // no badge (the default needs no explanation).
  (IconData?, String) _sourceBadge(String source) {
    switch (source) {
      case 'dedication':
        return (Icons.favorite_rounded, 'a dedication');
      case 'question':
        return (Icons.lightbulb_rounded, 'a daily question');
      case 'listen_together':
        return (Icons.headphones_rounded, 'a listen together');
      case 'share':
        return (Icons.auto_awesome_rounded, '\u201creminds me of you\u201d');
      default:
        return (null, '');
    }
  }

  Future<void> _addDiaryEntry({Map<String, dynamic>? fromMoment}) async {
    String? seedTitle;
    String? fromThumb;
    String? fromLabel;
    int? srcId;
    String? srcRef; // the moment's raw media ref, stored for the diary thumb
    if (fromMoment != null) {
      final cap = (fromMoment['caption'] ?? '').toString().trim();
      final k = (fromMoment['kind'] ?? 'note').toString();
      seedTitle = cap.isEmpty ? null : cap;
      fromLabel = 'From ${_momentLabel(k).toLowerCase()} you kept';
      srcId = (fromMoment['id'] as num?)?.toInt();
      if (k == 'photo' || k == 'gif' || k == 'video') {
        srcRef = (fromMoment['ref'] ?? '').toString();
        if (srcRef.isEmpty) srcRef = null;
        fromThumb = srcRef == null ? null : _full(srcRef);
      }
    }
    final res = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (_) => _DiaryComposer(
        accent: _accent,
        myName: widget.myName,
        // A fresh memory keeps its words if the sheet closes (not one
        // seeded from a moment — that starts from the moment).
        draftKey: fromMoment == null ? 'diary_$_id' : null,
        seedTitle: seedTitle,
        fromMomentThumb: fromThumb,
        fromMomentLabel: fromLabel,
      ),
    );
    if (res == null) return;
    final saved = await ApiService().addDiaryEntry(
      _id,
      kind: (res['kind'] ?? 'memory').toString(),
      body: (res['body'] ?? '').toString(),
      title: res['title'] as String?,
      planDate: res['plan_date'] as String?,
      pinned: res['pinned'] == true,
      font: res['font'] as String?,
      sourceMomentId: srcId,
      sourceThumb: srcRef,
    );
    if (!mounted) return;
    if (saved != null) {
      if (fromMoment == null) TextDraft.forget('diary_$_id');
      showToast(
          context,
          fromMoment != null
              ? 'Added to Our Diary 📖 — tap its photo to revisit the moment'
              : 'Saved to your diary 📖',
          type: ToastType.success);
      await _load();
    } else {
      showToast(context, 'Could not save that entry', type: ToastType.error);
    }
  }
}
