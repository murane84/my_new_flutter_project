import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'api_service.dart';
import '../e2ee/seal_media.dart';
import '../e2ee/seal_ingress.dart';
import 'chat_page.dart';
import '../services/contact_names.dart';
import '../utils/avatar_widget.dart';
import '../utils/readable.dart';
import '../utils/time_utils.dart' show parseServerTime;
import '../utils/prefs_now.dart';
import '../widgets/genie_menu.dart';
import '../widgets/edge_scroll_row.dart';
import '../widgets/slide_track.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import '../utils/motion.dart';
import '../utils/search_match.dart';
import '../utils/radii.dart';
import '../utils/depth.dart';

/// Global search across my chats: the PEOPLE and GROUPS whose names match
/// first ("Chats"), then the MESSAGES grouped by chat (best matches first,
/// the term highlighted), and the automatic jam / poll lines last
/// ("Activity", folded). A tapped hit opens in the normal chat panel and
/// lands on the message.
class MessageSearchScreen extends StatefulWidget {
  /// Home passes this so a tapped hit opens in the normal chat panel (same
  /// header as the chat list) and lands with the jump rings. Without it the
  /// thread is pushed as its own page.
  final void Function(Map<String, dynamic> hit)? onOpen;

  /// My friends and groups (Home's lists) for the "Chats" strip, and how to
  /// open each in the chat panel.
  final List<Map<String, dynamic>> people;
  final List<Map<String, dynamic>> groups;
  final void Function(Map<String, dynamic> friend)? onOpenChat;
  final void Function(Map<String, dynamic> group)? onOpenGroup;

  /// A server-relative avatar path → full URL.
  final String? Function(dynamic rel)? avatarOf;

  /// Me (a group hit I sent reads "You: …").
  final int? myUserId;

  /// My Spaces, matched by name in their own group (never by what's inside
  /// them). Opening one goes through its usual lock ([onOpenSpace]);
  /// [spaceLockNote] says what that will ask for (null = open now).
  final List<Map<String, dynamic>> spaces;
  final String Function(Map<String, dynamic> space)? spaceNameOf;
  /// What else a Space can be found by (its partners' names); defaults to
  /// [spaceNameOf].
  final String Function(Map<String, dynamic> space)? spaceSearchOf;
  final void Function(Map<String, dynamic> space)? onOpenSpace;
  final String? Function()? spaceLockNote;

  /// Words already typed elsewhere (a column filter's "Search all messages
  /// for '…' ›"): the box opens with them and searches at once.
  final String? initialQuery;

  const MessageSearchScreen({
    super.key,
    this.onOpen,
    this.people = const [],
    this.groups = const [],
    this.onOpenChat,
    this.onOpenGroup,
    this.avatarOf,
    this.myUserId,
    this.initialQuery,
    this.spaces = const [],
    this.spaceNameOf,
    this.spaceSearchOf,
    this.onOpenSpace,
    this.spaceLockNote,
  });

  @override
  State<MessageSearchScreen> createState() => _MessageSearchScreenState();
}

/// One chat's matches.
class _Hits {
  _Hits(this.key);
  final String key; // 'g<cid>' / 's<friendId>'
  final List<Map<String, dynamic>> items = [];
  int best = 0; // best match score
}

class _MessageSearchScreenState extends State<MessageSearchScreen> {
  final _ctrl = TextEditingController();
  Timer? _debounce;
  List<Map<String, dynamic>> _results = const [];
  bool _loading = false;
  String _lastTerm = '';
  // Chats whose "Show all" is open; the folded Activity section.
  final Set<String> _expanded = {};
  bool _activityOpen = false;

  // ── Stage 2: browse by kind + filters + recent + keys ──
  String? _kind; // media · link · voice · song · file
  String? _sender; // 'me' | 'others'
  Map<String, dynamic>? _inChat; // {'group': bool, 'id': int, 'name': str}
  int? _sinceDays; // 7 · 30 · 90 · 365
  // Or a period of my own (Today is one too): whole days, start..end.
  DateTimeRange? _range;
  // Only group chats ('group') or only direct chats ('dm'); a picked chat
  // (_inChat) replaces it.
  String? _chatKind;
  List<String> _recent = const [];
  static const _kRecent = 'msg_search_recent_v1';
  // Keyboard: the highlighted hit (↑ ↓ Enter) in what's on screen.
  int _cursor = -1;
  String _sig = '';
  List<Map<String, dynamic>> _flat = const [];

  bool get _filtered =>
      _kind != null ||
      _sender != null ||
      _inChat != null ||
      _chatKind != null ||
      _sinceDays != null ||
      _range != null;

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  @override
  void initState() {
    super.initState();
    _recent = prefsNow?.getStringList(_kRecent) ?? const [];
    final start = widget.initialQuery?.trim() ?? '';
    if (start.isNotEmpty) {
      _ctrl.text = start;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _run(start);
      });
    }
  }

  void _remember(String term) {
    final t = term.trim();
    if (t.length < 2) return;
    final next = [t, ..._recent.where((e) => e.toLowerCase() != t.toLowerCase())]
        .take(8)
        .toList();
    _recent = next;
    prefsNow?.setStringList(_kRecent, next);
  }

  void _clearRecent() {
    setState(() => _recent = const []);
    prefsNow?.remove(_kRecent);
  }

  void _setFilter(VoidCallback change) {
    setState(change);
    _run(_ctrl.text);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  void _onChanged(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () => _run(v));
  }

  // ── Day words: "jana", "wiki iliyopita", "Novemba", "yesterday"… ───────
  // Typed beside other words ("jana rambirambi"), a day word becomes the
  // date filter (its chip lights up, the word leaves the box), so the
  // search looks for the rest within that time. On its own it's left as
  // typed — "leo" could be the start of a name.

  static const _monthsSw = [
    'januari', 'februari', 'machi', 'aprili', 'mei', 'juni',
    'julai', 'agosti', 'septemba', 'oktoba', 'novemba', 'desemba',
  ];
  static const _monthsEn = [
    'january', 'february', 'march', 'april', '', 'june', // "may" is a word
    'july', 'august', 'september', 'october', 'november', 'december',
  ];

  /// The range a day phrase means, from today.
  static DateTimeRange? _dayRange(String phrase) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    DateTimeRange day(DateTime d) => DateTimeRange(start: d, end: d);
    final monday = today.subtract(Duration(days: today.weekday - 1));
    switch (phrase) {
      case 'leo':
      case 'today':
        return day(today);
      case 'jana':
      case 'yesterday':
        return day(today.subtract(const Duration(days: 1)));
      case 'juzi':
        return day(today.subtract(const Duration(days: 2)));
      case 'wiki hii':
      case 'this week':
        return DateTimeRange(start: monday, end: today);
      case 'wiki iliyopita':
      case 'last week':
        return DateTimeRange(
            start: monday.subtract(const Duration(days: 7)),
            end: monday.subtract(const Duration(days: 1)));
      case 'mwezi huu':
      case 'this month':
        return DateTimeRange(
            start: DateTime(today.year, today.month), end: today);
      case 'mwezi uliopita':
      case 'last month':
        final first = DateTime(today.year, today.month - 1);
        return DateTimeRange(
            start: first,
            end: DateTime(today.year, today.month)
                .subtract(const Duration(days: 1)));
    }
    var m = _monthsSw.indexOf(phrase);
    if (m < 0) m = phrase.isEmpty ? -1 : _monthsEn.indexOf(phrase);
    if (m < 0) return null;
    // That month this year — or last year's, when it hasn't come yet.
    var year = today.year;
    if (m + 1 > today.month) year--;
    final start = DateTime(year, m + 1);
    final endOfMonth =
        DateTime(year, m + 2).subtract(const Duration(days: 1));
    return DateTimeRange(
        start: start, end: endOfMonth.isAfter(today) ? today : endOfMonth);
  }

  /// A day phrase among other words → (its range, the words left), or null.
  static (DateTimeRange, String)? _takeDayWords(String text) {
    final words = text.trim().split(RegExp(r'\s+'));
    if (words.length < 2) return null;
    for (final len in const [2, 1]) {
      for (var i = 0; i + len <= words.length; i++) {
        final phrase = words.sublist(i, i + len).join(' ').toLowerCase();
        final r = _dayRange(phrase);
        if (r == null) continue;
        final rest = [...words.sublist(0, i), ...words.sublist(i + len)]
            .join(' ')
            .trim();
        if (rest.length < 2) return null;
        return (r, rest);
      }
    }
    return null;
  }

  Future<void> _run(String typed) async {
    var term = typed;
    // A day word beside other words → the date filter.
    final day = _takeDayWords(term);
    if (day != null) {
      term = day.$2;
      _ctrl.value = TextEditingValue(
          text: term, selection: TextSelection.collapsed(offset: term.length));
      _range = day.$1;
      _sinceDays = null;
    }
    final q = term.trim();
    if (q.length < 2 && _kind == null) {
      setState(() {
        _results = const [];
        _loading = false;
        _lastTerm = q;
        _expanded.clear();
        _activityOpen = false;
      });
      return;
    }
    // The previous results STAY while the new ones load (a thin line on
    // top says it's working) — no blank flash on every key.
    setState(() {
      _loading = true;
      _lastTerm = q;
    });
    final sig = '$q|$_kind|$_sender|${_inChat?['id']}|$_chatKind|'
        '$_sinceDays|${_range?.start}|${_range?.end}';
    _sig = sig;
    final res = await ApiService().searchMessages(q,
        limit: 100,
        kind: _kind,
        sender: _sender,
        conversationId:
            _inChat?['group'] == true ? _inChat!['id'] as int : null,
        friendId: _inChat != null && _inChat!['group'] != true
            ? _inChat!['id'] as int
            : null,
        chatKind: _inChat == null ? _chatKind : null,
        sinceDays: _range == null ? _sinceDays : null,
        // Whole local days: from the first day's start to the day after
        // the last one.
        since: _range == null ? null : _day(_range!.start),
        until: _range == null
            ? null
            : _day(_range!.end).add(const Duration(days: 1)));
    if (!mounted || q != _lastTerm || sig != _sig) return;
    // 🔒 End-to-end encrypted chats: the server holds only sealed copies, so
    // their words are found here, in this device's own copy of each chat.
    final mine = await _sealedHits(q);
    if (!mounted || q != _lastTerm || sig != _sig) return;
    // A sealed photo / file the server found (by kind) carries no name or
    // caption — this device's own copy replaces it; one this device never
    // opened shows as just its kind.
    for (final r in res) {
      if (r['media_mime'] == SealMedia.uploadMime) {
        r['media_name'] = '';
        r['media_mime'] = '';
      }
    }
    if (mine.isNotEmpty) {
      final ours = {for (final r in mine) r['id']?.toString()};
      res.removeWhere((r) => ours.contains(r['id']?.toString()));
      res.addAll(mine);
      res.sort((a, b) => (b['timestamp'] ?? '')
          .toString()
          .compareTo((a['timestamp'] ?? '').toString()));
    }
    // The same filters checked here too, so they hold even against a server
    // that doesn't know them yet: only group / direct chats, and the period.
    final from = _range == null ? null : _day(_range!.start);
    final to = _range == null
        ? null
        : _day(_range!.end).add(const Duration(days: 1));
    final kept = res.where((r) {
      // The server's own flag: a 1:1 chat can carry a conversation id too.
      final isGroup = r['is_group'] == true;
      if (_inChat == null && _chatKind == 'group' && !isGroup) return false;
      if (_inChat == null && _chatKind == 'dm' && isGroup) return false;
      if (from != null) {
        final raw = r['timestamp']?.toString();
        if (raw == null || raw.isEmpty) return false;
        final t = parseServerTime(raw).toLocal();
        if (t.isBefore(from) || !t.isBefore(to!)) return false;
      }
      return true;
    }).toList();
    setState(() {
      _cursor = -1;
      _results = kept;
      _loading = false;
      _expanded.clear();
      _activityOpen = false;
    });
  }

  /// This device's chats, read once per search screen (chat id → messages).
  Map<String, List<Map<String, dynamic>>>? _myChats;

  /// 🔒 Sealed 1:1 and group messages that match [q], shaped like the
  /// server's results (the server can't read them). Hearts stay out, as
  /// their words are private even here.
  Future<List<Map<String, dynamic>>> _sealedHits(String q) async {
    // Words, or a kind to browse (sealed photos, videos, voice notes and
    // files too — their names and captions are only on this device).
    if (q.length < 2 && _kind == null) return const [];
    final me = await SealIngress.myUid();
    if (me == null) return const [];
    final prefs = await warmPrefsNow();
    if (prefs == null) return const [];
    final chats = _myChats ??= () {
      final out = <String, List<Map<String, dynamic>>>{};
      final prefix = 'chat_cache_${me}_';
      for (final key in prefs.getKeys()) {
        if (!key.startsWith(prefix)) continue;
        final fid = key.substring(prefix.length);
        // A 1:1 ("<friend id>") or a group ("g<conversation id>").
        final group = fid.startsWith('g');
        if (int.tryParse(group ? fid.substring(1) : fid) == null) continue;
        try {
          final list = jsonDecode(prefs.getString(key) ?? '[]') as List;
          out[fid] = [
            for (final m in list)
              if (m is Map &&
                  m[group ? 'e2ee_group' : 'e2ee'] != null &&
                  m['is_deleted'] != true &&
                  m['seal_state'] == null &&
                  m['message_type'] != 'heart')
                Map<String, dynamic>.from(m)
          ];
        } catch (_) {}
      }
      return out;
    }();
    final only = _inChat?['id']?.toString();
    final since = _sinceDays == null || _range != null
        ? null
        : DateTime.now().subtract(Duration(days: _sinceDays!));
    final k = q.toLowerCase();
    final hits = <Map<String, dynamic>>[];
    for (final e in chats.entries) {
      final group = e.key.startsWith('g');
      if (only != null &&
          e.key != (_inChat?['group'] == true ? 'g$only' : only)) {
        continue;
      }
      if (only == null && _chatKind == 'group' && !group) continue;
      if (only == null && _chatKind == 'dm' && group) continue;
      final gid = group ? int.parse(e.key.substring(1)) : 0;
      final f = group
          ? widget.groups.firstWhere((g) => '${g['id']}' == '$gid',
              orElse: () => const <String, dynamic>{})
          : widget.people.firstWhere((p) => p['id']?.toString() == e.key,
              orElse: () => const <String, dynamic>{});
      for (final m in e.value) {
        final c = (m['content'] ?? '').toString();
        final type = (m['message_type'] ?? 'text').toString();
        // A shared location / contact keeps JSON in its words: not a hit.
        if (type == 'location' || type == 'contact') continue;
        final media =
            const ['image', 'video', 'audio', 'file', 'song'].contains(type);
        final name = media ? (m['media_name'] ?? '').toString() : '';
        if (k.length >= 2 &&
            !c.toLowerCase().contains(k) &&
            !name.toLowerCase().contains(k)) {
          continue;
        }
        final ok = switch (_kind) {
          null => true,
          'link' => !media &&
              (c.contains('http://') ||
                  c.contains('https://') ||
                  c.contains('www.')),
          'media' => type == 'image' || type == 'video',
          'voice' => type == 'audio',
          'file' => type == 'file',
          'song' => type == 'song',
          _ => false,
        };
        if (!ok) continue;
        final fromMe = m['sender_id']?.toString() == '$me';
        if (_sender == 'me' && !fromMe) continue;
        if (_sender == 'others' && fromMe) continue;
        final raw = m['timestamp']?.toString();
        if (since != null &&
            (raw == null ||
                raw.isEmpty ||
                parseServerTime(raw).toLocal().isBefore(since))) {
          continue;
        }
        hits.add({
          'id': m['id'],
          'content': c,
          'timestamp': raw,
          'sender_id': m['sender_id'],
          'message_type': media ? type : 'text',
          'media_name': name,
          'media_mime': media ? (m['media_mime'] ?? '').toString() : '',
          'sender_name': fromMe
              ? ''
              : group
                  ? ((m['sender'] as Map?)?['username'] ?? '').toString()
                  : (f['username'] ?? '').toString(),
          if (group) ...{
            'is_group': true,
            'conversation_id': gid,
            'group_title': (f['title'] ?? 'Group').toString(),
            'group_avatar': (f['avatar_url'] ?? '').toString(),
          } else ...{
            'is_group': false,
            'conversation_id': m['conversation_id'],
            'friend_id': int.parse(e.key),
            'friend_name': (f['username'] ?? 'Chat').toString(),
            'friend_avatar': (f['avatar_url'] ?? '').toString(),
          },
        });
      }
    }
    return hits;
  }

  // ── Ranking ─────────────────────────────────────────────────────────────

  /// 3 = the whole word, 2 = a word starts with it, 1 = inside a word.
  int _score(String text, String q) {
    final t = text.toLowerCase(), k = q.toLowerCase();
    final e = RegExp.escape(k);
    if (RegExp('(^|[^\\p{L}\\p{N}])$e(\$|[^\\p{L}\\p{N}])', unicode: true)
        .hasMatch(t)) {
      return 3;
    }
    if (RegExp('(^|[^\\p{L}\\p{N}])$e', unicode: true).hasMatch(t)) return 2;
    return t.contains(k) ? 1 : 0;
  }

  /// Automatic lines (jam polls, "… won — now playing for the group").
  bool _isActivity(Map<String, dynamic> r) {
    if ((r['message_type'] ?? '').toString() == 'poll') return true;
    final c = (r['content'] ?? '').toString();
    return c.startsWith('🏆') && c.contains('now playing for the group');
  }

  String _keyOf(Map<String, dynamic> r) => r['is_group'] == true
      ? 'g${r['conversation_id']}'
      : 's${r['friend_id']}';

  /// The name I know a chat by (my saved name for a friend).
  String _chatName(Map<String, dynamic> r) {
    if (r['is_group'] == true) {
      return (r['group_title'] ?? 'Group').toString();
    }
    final id = r['friend_id']?.toString();
    final f = widget.people.firstWhere((p) => p['id']?.toString() == id,
        orElse: () => const <String, dynamic>{});
    final registered = (r['friend_name'] ?? 'Chat').toString();
    return f.isEmpty
        ? registered
        : ContactNames.instance.displayName(of: f, registered: registered);
  }

  // ── Chats strip: people + groups whose names match ──────────────────────

  List<(Map<String, dynamic>, String, bool)> _chatMatches(String q) {
    if (q.length < 2) return const [];
    final out = <(Map<String, dynamic>, String, bool, int)>[];
    // "In group chats" / "In direct chats" / one chat narrow these too.
    final people = _inChat != null || _chatKind == 'group'
        ? const <Map<String, dynamic>>[]
        : widget.people;
    final groups = _inChat != null || _chatKind == 'dm'
        ? const <Map<String, dynamic>>[]
        : widget.groups;
    for (final f in people) {
      final reg = (f['username'] ?? '').toString();
      final shown = ContactNames.instance.displayName(of: f, registered: reg);
      var sc = _score(shown, q) > _score(reg, q)
          ? _score(shown, q)
          : _score(reg, q);
      // Forgiving last: "nema" / "anesius m" still find the person.
      if (sc == 0 && (looseMatch(shown, q) || looseMatch(reg, q))) sc = 1;
      if (sc > 0) out.add((f, shown, false, sc));
    }
    for (final g in groups) {
      final t = (g['title'] ?? '').toString();
      var sc = _score(t, q);
      if (sc == 0 && looseMatch(t, q)) sc = 1;
      if (sc > 0) out.add((g, t, true, sc));
    }
    out.sort((a, b) => b.$4.compareTo(a.$4));
    return [for (final o in out.take(12)) (o.$1, o.$2, o.$3)];
  }

  // ── Friendly time ───────────────────────────────────────────────────────

  static const _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  static const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  String _when(String? iso) {
    final raw = iso ?? '';
    if (raw.isEmpty) return '';
    final DateTime d;
    try {
      // Server time → this phone's local time (same reading as the chats).
      d = parseServerTime(raw).toLocal();
    } catch (_) {
      return '';
    }
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(d.year, d.month, d.day);
    final ago = today.difference(day).inDays;
    if (ago == 0) {
      return '${d.hour.toString().padLeft(2, '0')}:'
          '${d.minute.toString().padLeft(2, '0')}';
    }
    if (ago == 1) return 'Yesterday';
    if (ago < 7) return _days[d.weekday - 1];
    final md = '${d.day} ${_months[d.month - 1]}';
    return d.year == now.year ? md : '$md ${d.year}';
  }

  // ── Opening ─────────────────────────────────────────────────────────────

  void _openChat(Map<String, dynamic> c, bool isGroup) {
    _remember(_ctrl.text);
    FocusScope.of(context).unfocus();
    Navigator.of(context).pop();
    if (isGroup) {
      widget.onOpenGroup?.call(c);
    } else {
      widget.onOpenChat?.call(c);
    }
  }

  void _openSpace(Map<String, dynamic> s) {
    _remember(_ctrl.text);
    FocusScope.of(context).unfocus();
    Navigator.of(context).pop();
    widget.onOpenSpace?.call(s);
  }

  // ── Spaces: my Spaces whose names match (names only) ─────────────────────

  List<(Map<String, dynamic>, String)> _spaceMatches(String q) {
    // Narrowed to one chat, a kind of chat or a kind of message: no Spaces.
    if (q.length < 2 ||
        widget.spaceNameOf == null ||
        _inChat != null ||
        _chatKind != null ||
        _kind != null) {
      return const [];
    }
    final out = <(Map<String, dynamic>, String, int)>[];
    for (final s in widget.spaces) {
      final name = widget.spaceNameOf!(s);
      final also = widget.spaceSearchOf?.call(s) ?? name;
      var sc = _score(name, q);
      if (sc == 0) sc = _score(also, q);
      if (sc == 0 && looseMatch(also, q)) sc = 1;
      if (sc > 0) out.add((s, name, sc));
    }
    out.sort((a, b) => b.$3.compareTo(a.$3));
    return [for (final o in out.take(6)) (o.$1, o.$2)];
  }

  Widget _spacesSection(ColorScheme scheme, String q) {
    final m = _spaceMatches(q);
    if (m.isEmpty) return const SizedBox.shrink();
    final lock = widget.spaceLockNote?.call();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _sectionLabel(scheme, 'Spaces', trailing: '· ${m.length}'),
      for (final (s, name) in m)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: Material(
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(Radii.lg),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => _openSpace(s),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                child: Row(children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFFF48FB1), Color(0xFFC2185B)],
                      ),
                    ),
                    child: const Icon(Icons.favorite_rounded,
                        size: 17, color: Colors.white),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _highlight(name, q, scheme,
                              maxLines: 1,
                              base: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onSurface)),
                          if (lock != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Row(children: [
                                Icon(Icons.lock_rounded,
                                    size: 12,
                                    color: scheme.onSurfaceVariant),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(lock,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          fontSize: 11.5,
                                          color: scheme.onSurfaceVariant)),
                                ),
                              ]),
                            ),
                        ]),
                  ),
                  Text('Open ›',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: accentInk(scheme))),
                ]),
              ),
            ),
          ),
        ),
    ]);
  }

  void _open(Map<String, dynamic> r) {
    _remember(_ctrl.text);
    if (widget.onOpen != null) {
      FocusScope.of(context).unfocus();
      Navigator.of(context).pop();
      widget.onOpen!(r);
      return;
    }
    final scheme = Theme.of(context).colorScheme;
    final jumpId = r['id']?.toString();
    final isGroup = r['is_group'] == true;
    Widget page;
    if (isGroup) {
      page = ChatPage(
        friendName: (r['group_title'] ?? 'Group').toString(),
        textColor: scheme.onSurface,
        isGroup: true,
        conversationId: (r['conversation_id'] as num?)?.toInt(),
        groupTitle: (r['group_title'] ?? 'Group').toString(),
        groupAvatar: (r['group_avatar'] ?? '').toString(),
        initialJumpMessageId: jumpId,
      );
    } else {
      final fid = (r['friend_id'] as num?)?.toInt() ?? 0;
      page = ChatPage(
        friendId: fid,
        friendName: (r['friend_name'] ?? '').toString(),
        friendAvatar: (r['friend_avatar'] ?? '').toString(),
        textColor: scheme.onSurface,
        initialJumpMessageId: jumpId,
      );
    }
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => page));
  }

  Widget _glassBar(ColorScheme scheme, bool isDark) {
    final ink = isDark ? Colors.white : const Color(0xFF2B2829);
    final soft = ink.withValues(alpha: 0.55);
    final none =
        !_loading && _lastTerm.length >= 2 && _results.isEmpty;
    return ClipRRect(
      borderRadius: BorderRadius.circular(Radii.xl),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: AnimatedContainer(
          duration: Motion.quick,
          height: 38, // compact, like every search pill
          padding: const EdgeInsets.only(left: 6, right: 4),
          decoration: BoxDecoration(
            color: isDark
                ? Colors.black.withValues(alpha: 0.42)
                : Colors.white.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(Radii.xl),
            border: Border.all(
              color: none
                  ? scheme.error.withValues(alpha: 0.45)
                  : scheme.primary.withValues(alpha: isDark ? 0.5 : 0.4),
            ),
            boxShadow: [
              BoxShadow(
                color: scheme.primary.withValues(alpha: 0.14),
                blurRadius: Depth.md,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            children: [
              // Aluta signature: the logo disc leads the pill.
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(colors: [
                    scheme.primary,
                    Color.lerp(scheme.primary, Colors.white, 0.25)!,
                  ]),
                ),
                child: const Icon(Icons.search_rounded,
                    size: 16, color: Colors.white),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: CallbackShortcuts(
                  // Desktop: ↑ ↓ walk the hits, Enter opens, Esc closes.
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                        _moveCursor(1),
                    const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                        _moveCursor(-1),
                    const SingleActivator(LogicalKeyboardKey.escape): () =>
                        Navigator.of(context).maybePop(),
                  },
                  child: TextField(
                  onSubmitted: (v) {
                    if (_cursor >= 0 && _cursor < _flat.length) {
                      _open(_flat[_cursor]);
                    } else {
                      setState(() => _remember(v));
                    }
                  },
                  controller: _ctrl,
                  autofocus: true,
                  onChanged: (v) {
                    setState(() {}); // × appears / hides
                    _onChanged(v);
                  },
                  textInputAction: TextInputAction.search,
                  cursorColor: scheme.primary,
                  style: TextStyle(color: ink, fontSize: 15),
                  decoration: InputDecoration(
                    isDense: true,
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    hintText: _kind != null
                        ? 'Search in ${_kindLabel(_kind!).toLowerCase()}…'
                        : 'Search all your chats',
                    hintStyle: TextStyle(color: soft, fontSize: 14),
                  ),
                ),
                ),
              ),
              if (_ctrl.text.isNotEmpty)
                IconButton(
                  tooltip: 'Clear',
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints(minWidth: 34, minHeight: 34),
                  icon: Icon(Icons.close_rounded, size: 20, color: ink),
                  onPressed: () {
                    _ctrl.clear();
                    _run('');
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Stage 2 helpers ─────────────────────────────────────────────────────

  void _moveCursor(int by) {
    if (_flat.isEmpty) return;
    setState(() {
      _cursor = (_cursor + by).clamp(0, _flat.length - 1);
    });
  }

  static String _kindLabel(String k) => switch (k) {
        'media' => 'Photos & videos',
        'link' => 'Links',
        'voice' => 'Voice notes',
        'song' => 'Songs',
        _ => 'Files',
      };

  static IconData _kindIcon(String k) => switch (k) {
        'media' => Icons.photo_library_rounded,
        'link' => Icons.link_rounded,
        'voice' => Icons.mic_rounded,
        'song' => Icons.music_note_rounded,
        _ => Icons.insert_drive_file_rounded,
      };

  /// What a hit says: its words, or for media its name / kind.
  String _rowText(Map<String, dynamic> r) {
    final c = (r['content'] ?? '').toString().trim();
    final name = (r['media_name'] ?? '').toString().trim();
    final t = (r['message_type'] ?? 'text').toString();
    final mime = (r['media_mime'] ?? '').toString();
    String label() {
      if (t == 'song') return '🎵 ${name.isEmpty ? 'Song' : name}';
      if (t == 'audio' || t == 'voice') return '🎤 Voice note';
      if (t == 'gif' || t == 'sticker') return '🎞️ GIF';
      if (mime.startsWith('video/') || t == 'video') return '🎬 Video';
      if (t == 'image' || mime.startsWith('image/')) return '📷 Photo';
      if (t == 'file') return '📎 ${name.isEmpty ? 'File' : name}';
      return '';
    }

    final l = label();
    if (c.isEmpty) return l.isEmpty ? name : l;
    return l.isEmpty ? c : '$l · $c';
  }

  /// Short names for the kind track (the browse list keeps the long ones).
  static String _kindShort(String k) => switch (k) {
        'media' => 'Photos',
        'link' => 'Links',
        'voice' => 'Voice',
        'song' => 'Songs',
        _ => 'Files',
      };

  static const _kinds = ['media', 'link', 'voice', 'song', 'file'];

  /// What kind — one at a time — on Aluta's one sliding bar (the same as
  /// Circle's sections and Glow's categories), All first.
  Widget _kindTrack() {
    final sel = _kind == null ? 0 : _kinds.indexOf(_kind!) + 1;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: SlideTrack(
        count: _kinds.length + 1,
        landingTick: true,
        selected: sel < 0 ? 0 : sel,
        fold: true,
        segment: (context, i, selected, labelled, onKey) {
          final k = i == 0 ? null : _kinds[i - 1];
          return SlideTrackSegment(
            icon: k == null ? Icons.all_inclusive_rounded : _kindIcon(k),
            label: k == null ? 'All' : _kindShort(k),
            tooltip: labelled ? '' : (k == null ? 'All' : _kindLabel(k)),
            selected: selected,
            labelled: labelled,
            onKey: onKey,
            // Like Circle: the lit one again → back to All.
            onTap: () {
              final next = _kind == k ? null : k;
              if (next == _kind) return;
              _setFilter(() => _kind = next);
            },
          );
        },
      ),
    );
  }

  /// Under the kind track, quieter: from whom, which chat, when — these
  /// combine, so they're dropdown chips (outlined; accent once set), never
  /// a second lit control.
  Widget _filterBar(ColorScheme scheme) {
    // Every chip first glides fully into view (its neighbours peek in, so
    // the row reveals the rest by itself), then acts — a menu chip opens
    // its dropdown from where it now sits.
    Widget chip(String label, bool on, void Function(BuildContext c) onTap,
            {IconData? icon, bool menu = false}) =>
        Builder(builder: (c) => Padding(
          padding: const EdgeInsets.only(right: 6),
          child: Material(
            color: Colors.transparent,
            shape: StadiumBorder(
                side: BorderSide(
                    width: on ? 1.4 : 1,
                    color: on
                        ? scheme.primary.withValues(alpha: 0.75)
                        : scheme.outlineVariant.withValues(alpha: 0.6))),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: () async {
                await EdgeScrollRow.reveal(c);
                if (c.mounted) onTap(c);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 11),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (icon != null) ...[
                    Icon(icon,
                        size: 15,
                        color: on ? accentInk(scheme) : scheme.onSurfaceVariant),
                    const SizedBox(width: 5),
                  ],
                  Text(label,
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: on ? FontWeight.w800 : FontWeight.w600,
                          color: on ? accentInk(scheme) : scheme.onSurface)),
                  if (menu)
                    Icon(Icons.arrow_drop_down_rounded,
                        size: 18, color: scheme.onSurfaceVariant),
                ]),
              ),
            ),
          ),
        ));
    final from = switch (_sender) {
      'me' => 'From me',
      'others' => 'From others',
      _ => 'From anyone',
    };
    final when = _range != null
        ? _rangeLabel(_range!)
        : switch (_sinceDays) {
            7 => 'Last 7 days',
            30 => 'Last 30 days',
            90 => 'Last 3 months',
            365 => 'Last year',
            _ => 'Any time',
          };
    final inLabel = _inChat != null
        ? 'In ${_inChat!['name']}'
        : switch (_chatKind) {
            'group' => 'In group chats',
            'dm' => 'In direct chats',
            _ => 'In any chat',
          };
    return SizedBox(
      height: 32,
      child: EdgeScrollRow(
        edgeNudge: false, // its chips reveal themselves on tap
        builder: (context, ctrl) => ListView(
          controller: ctrl,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          children: [
            chip(
                from,
                _sender != null,
                (c) => _pick<String>(c, _sender ?? '', [
                      ('', 'From anyone', Icons.people_outline_rounded),
                      ('me', 'From me', Icons.person_rounded),
                      ('others', 'From others', Icons.person_outline_rounded),
                    ], (v) => _setFilter(() => _sender = v.isEmpty ? null : v)),
                icon: Icons.person_outline_rounded,
                menu: true),
            chip(inLabel, _inChat != null || _chatKind != null, _pickChat,
                icon: Icons.forum_outlined, menu: true),
            chip(
                when,
                _sinceDays != null || _range != null,
                _pickWhen,
                icon: Icons.schedule_rounded,
                menu: true),
            if (_filtered)
              chip('Clear', false, (_) => _setFilter(() {
                    _kind = null;
                    _sender = null;
                    _inChat = null;
                    _chatKind = null;
                    _sinceDays = null;
                    _range = null;
                  }), icon: Icons.close_rounded),
          ],
        ),
      ),
    );
  }

  Rect? _rectOf(BuildContext c) {
    final box = c.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// The ✓ on the option in force.
  Widget _tick() => Icon(Icons.check_rounded,
      size: 18, color: accentInk(Theme.of(context).colorScheme));

  /// A small dropdown growing out of a chip (Aluta's genie menu), the
  /// option in force ticked.
  void _pick<T>(BuildContext c, T current, List<(T, String, IconData)> options,
      void Function(T value) onPick) {
    final rect = _rectOf(c);
    if (rect == null) return;
    showGenieMenu(c, anchor: rect, width: 210, entries: [
      for (final o in options)
        GenieMenuEntry(
            icon: o.$3,
            label: o.$2,
            trailing: o.$1 == current ? _tick() : null,
            onTap: () {
              if (mounted) onPick(o.$1);
            }),
    ]);
  }

  /// How a period of my own reads on its chip.
  String _rangeLabel(DateTimeRange r) {
    final l = MaterialLocalizations.of(context);
    final now = DateTime.now();
    final today = _day(now);
    String d(DateTime x) => x.year == now.year
        ? l.formatShortMonthDay(x)
        : l.formatShortDate(x);
    final s = _day(r.start), e = _day(r.end);
    if (s == e) return s == today ? 'Today' : d(s);
    return '${d(s)} – ${d(e)}';
  }

  /// "When": quick periods, or "Choose dates…" for a period of my own.
  void _pickWhen(BuildContext c) {
    final rect = _rectOf(c);
    if (rect == null) return;
    final today = _day(DateTime.now());
    final isToday = _range != null &&
        _day(_range!.start) == today &&
        _day(_range!.end) == today;
    final custom = _range != null && !isToday;
    void days(int? n) {
      if (mounted) {
        _setFilter(() {
          _range = null;
          _sinceDays = n;
        });
      }
    }

    GenieMenuEntry quick(int n, String label, IconData icon) => GenieMenuEntry(
          icon: icon,
          label: label,
          trailing: _range == null && _sinceDays == n ? _tick() : null,
          onTap: () => days(n),
        );
    showGenieMenu(c, anchor: rect, width: 230, entries: [
      GenieMenuEntry(
        icon: Icons.all_inclusive_rounded,
        label: 'Any time',
        trailing: _range == null && _sinceDays == null ? _tick() : null,
        onTap: () => days(null),
      ),
      GenieMenuEntry(
        icon: Icons.today_rounded,
        label: 'Today',
        trailing: isToday ? _tick() : null,
        onTap: () {
          if (mounted) {
            _setFilter(() {
              _sinceDays = null;
              _range = DateTimeRange(start: today, end: today);
            });
          }
        },
      ),
      quick(7, 'Last 7 days', Icons.date_range_rounded),
      quick(30, 'Last 30 days', Icons.calendar_month_rounded),
      quick(90, 'Last 3 months', Icons.calendar_view_month_rounded),
      quick(365, 'Last year', Icons.event_repeat_rounded),
      const GenieMenuEntry.divider(),
      GenieMenuEntry(
        icon: Icons.edit_calendar_rounded,
        label: custom ? _rangeLabel(_range!) : 'Choose dates…',
        trailing: custom ? _tick() : null,
        onTap: _chooseDates,
      ),
    ]);
  }

  /// A period of my own: any start and end day (up to today).
  Future<void> _chooseDates() async {
    if (!mounted) return;
    final today = _day(DateTime.now());
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: today,
      initialDateRange: _range ??
          DateTimeRange(
              start: today.subtract(const Duration(days: 6)), end: today),
      helpText: 'Search messages between',
      saveText: 'Search',
    );
    if (picked == null || !mounted) return;
    _setFilter(() {
      _sinceDays = null;
      _range = picked;
    });
  }

  /// "In …": pick one chat (my friends and groups) — the same dropdown as
  /// the other chips, capped in height; a long list scrolls inside it.
  void _pickChat(BuildContext c) {
    final rect = _rectOf(c);
    if (rect == null) return;
    final scheme = Theme.of(context).colorScheme;
    final curGroup = _inChat?['group'] == true;
    final curId = _inChat?['id'];
    Widget row(Widget lead, String name, {Widget? trailing}) => Row(children: [
          lead,
          const SizedBox(width: 10),
          Expanded(
            child: Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, color: scheme.onSurface)),
          ),
          ?trailing,
        ]);
    void choose(Map<String, dynamic>? v, {String? kind}) {
      if (!mounted) return;
      _setFilter(() {
        _inChat = v;
        _chatKind = v == null ? kind : null;
      });
    }

    final anyChat = _inChat == null && _chatKind == null;
    final entries = <GenieMenuEntry>[
      GenieMenuEntry(
        icon: Icons.all_inclusive_rounded,
        label: 'Any chat',
        trailing: anyChat ? _tick() : null,
        onTap: () => choose(null),
      ),
      GenieMenuEntry(
        icon: Icons.groups_rounded,
        label: 'Group chats only',
        trailing: _inChat == null && _chatKind == 'group' ? _tick() : null,
        onTap: () => choose(null, kind: 'group'),
      ),
      GenieMenuEntry(
        icon: Icons.person_rounded,
        label: 'Direct chats only',
        trailing: _inChat == null && _chatKind == 'dm' ? _tick() : null,
        onTap: () => choose(null, kind: 'dm'),
      ),
    ];
    // One chat in particular: groups, then people — each under its name.
    Widget heading(String t) => Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(t,
              style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.2,
                  color: scheme.onSurfaceVariant)),
        );
    if (widget.groups.isNotEmpty) {
      entries
        ..add(const GenieMenuEntry.divider())
        ..add(GenieMenuEntry(
            label: 'GROUPS', enabled: false, custom: heading('GROUPS')));
    }
    for (final g in widget.groups) {
      final id = (g['id'] as num).toInt();
      final name = (g['title'] ?? 'Group').toString();
      entries.add(GenieMenuEntry(
        label: name,
        custom: row(
            InitialsAvatar(
                name: name,
                radius: 14,
                imageUrl: widget.avatarOf?.call(g['avatar_url'])),
            name,
            trailing: curGroup && curId == id
                ? _tick()
                : Icon(Icons.groups_rounded,
                    size: 16, color: scheme.onSurfaceVariant)),
        onTap: () => choose({'group': true, 'id': id, 'name': name}),
      ));
    }
    if (widget.people.isNotEmpty) {
      entries
        ..add(const GenieMenuEntry.divider())
        ..add(GenieMenuEntry(
            label: 'PEOPLE', enabled: false, custom: heading('PEOPLE')));
    }
    for (final f in widget.people) {
      final id = (f['id'] as num).toInt();
      final name = ContactNames.instance
          .displayName(of: f, registered: (f['username'] ?? '').toString());
      entries.add(GenieMenuEntry(
        label: name,
        custom: row(
            InitialsAvatar(
                name: name,
                radius: 14,
                imageUrl: widget.avatarOf?.call(f['avatar_url'])),
            name,
            trailing: !curGroup && curId == id ? _tick() : null),
        onTap: () => choose({'group': false, 'id': id, 'name': name}),
      ));
    }
    showGenieMenu(c,
        anchor: rect, width: 260, maxHeight: 360, entries: entries);
  }

  /// The chats I've talked in most recently (people and groups), for the
  /// start screen — often the one I'm looking for is right there.
  List<(Map<String, dynamic>, String, bool)> _recentChats() {
    final all = <(Map<String, dynamic>, String, bool, String)>[
      for (final f in widget.people)
        (
          f,
          ContactNames.instance.displayName(
              of: f, registered: (f['username'] ?? '').toString()),
          false,
          (f['last_timestamp'] ?? '').toString(),
        ),
      for (final g in widget.groups)
        (g, (g['title'] ?? 'Group').toString(), true,
            (g['last_timestamp'] ?? '').toString()),
    ].where((e) => e.$4.isNotEmpty).toList()
      // By real time (people and groups can write their times differently).
      ..sort((a, b) =>
          parseServerTime(b.$4).compareTo(parseServerTime(a.$4)));
    return [for (final e in all.take(5)) (e.$1, e.$2, e.$3)];
  }

  /// Before typing: the chats I talk in most, recent searches and one-tap
  /// browsing by kind.
  Widget _startScreen(ColorScheme scheme) {
    final top = _recentChats();
    return ListView(
      padding: const EdgeInsets.fromLTRB(0, 8, 0, 24),
      children: [
        if (top.isNotEmpty) ...[
          _sectionLabel(scheme, 'Your people'),
          SizedBox(
            height: 88,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              itemCount: top.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (_, i) {
                final (c, name, isGroup) = top[i];
                return InkWell(
                  borderRadius: BorderRadius.circular(Radii.lg),
                  onTap: () => _openChat(c, isGroup),
                  child: SizedBox(
                    width: 70,
                    child: Column(children: [
                      const SizedBox(height: 4),
                      InitialsAvatar(
                          name: name,
                          radius: 24,
                          imageUrl: widget.avatarOf?.call(c['avatar_url'])),
                      const SizedBox(height: 6),
                      Text(name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurface)),
                    ]),
                  ),
                );
              },
            ),
          ),
        ],
        if (_recent.isNotEmpty) ...[
          Row(children: [
            Expanded(child: _sectionLabel(scheme, 'Recent')),
            TextButton(onPressed: _clearRecent, child: const Text('Clear')),
            const SizedBox(width: 8),
          ]),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Wrap(spacing: 6, runSpacing: 6, children: [
              for (final t in _recent)
                ActionChip(
                  avatar: const Icon(Icons.history_rounded, size: 16),
                  label: Text(t),
                  shape: const StadiumBorder(),
                  onPressed: () {
                    _ctrl.text = t;
                    _ctrl.selection =
                        TextSelection.collapsed(offset: t.length);
                    _run(t);
                  },
                ),
            ]),
          ),
        ],
        _sectionLabel(scheme, 'Browse'),
        for (final k in const ['media', 'link', 'voice', 'song', 'file'])
          ListTile(
            leading: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.12),
                  shape: BoxShape.circle),
              child: Icon(_kindIcon(k), size: 19, color: accentInk(scheme)),
            ),
            title: Text(_kindLabel(k)),
            subtitle: Text('Across all your chats',
                style: TextStyle(
                    fontSize: 12, color: scheme.onSurfaceVariant)),
            onTap: () => _setFilter(() => _kind = k),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 0),
          child: Text(
              'Or type at least 2 letters to search messages, people and '
              'groups. Add a day to narrow it: “jana”, “wiki iliyopita”, '
              '“Novemba”.',
              style: TextStyle(color: scheme.onSurfaceVariant)),
        ),
      ],
    );
  }

  // ── Pieces ──────────────────────────────────────────────────────────────

  /// [text] with every match of [q] in bold accent; long text is cut to a
  /// window around the first match so the match is always visible.
  Widget _highlight(String text, String q, ColorScheme scheme,
          {TextStyle? base, int maxLines = 2}) =>
      Text.rich(_hlSpan(text, q, scheme, base: base),
          maxLines: maxLines, overflow: TextOverflow.ellipsis);

  TextSpan _hlSpan(String text, String q, ColorScheme scheme,
      {TextStyle? base}) {
    final style =
        base ?? TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant);
    var t = text.replaceAll('\n', ' ');
    // A few letters change length when lowercased ("İ"): the positions
    // would no longer line up, so such text just shows plain.
    if (t.toLowerCase().length != t.length) {
      return TextSpan(text: t, style: style);
    }
    final lower = t.toLowerCase(), k = q.toLowerCase();
    final first = lower.indexOf(k);
    if (first > 40) {
      final from = t.lastIndexOf(' ', first - 20);
      t = '…${t.substring(from < 0 ? first - 20 : from + 1)}';
    }
    final spans = <TextSpan>[];
    final lt = t.toLowerCase();
    var at = 0;
    while (k.isNotEmpty) {
      final i = lt.indexOf(k, at);
      if (i < 0) break;
      if (i > at) spans.add(TextSpan(text: t.substring(at, i)));
      spans.add(TextSpan(
          text: t.substring(i, i + k.length),
          style: TextStyle(
              fontWeight: FontWeight.w800,
              color: accentInk(scheme),
              backgroundColor: scheme.primary.withValues(alpha: 0.10))));
      at = i + k.length;
    }
    if (at < t.length) spans.add(TextSpan(text: t.substring(at)));
    return TextSpan(style: style, children: spans);
  }

  Widget _sectionLabel(ColorScheme scheme, String label, {String? trailing}) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 6),
        child: Row(children: [
          Text(label.toUpperCase(),
              style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.2,
                  color: scheme.onSurfaceVariant)),
          if (trailing != null) ...[
            const SizedBox(width: 6),
            Text(trailing,
                style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    color: accentInk(scheme))),
          ],
        ]),
      );

  Widget _chatsStrip(ColorScheme scheme, String q) {
    final m = _chatMatches(q);
    if (m.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _sectionLabel(scheme, 'Chats', trailing: '· ${m.length}'),
      SizedBox(
        height: 92,
        child: EdgeScrollRow(
          builder: (context, ctrl) => ListView.separated(
          controller: ctrl,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          itemCount: m.length,
          separatorBuilder: (_, _) => const SizedBox(width: 6),
          itemBuilder: (_, i) {
            final (c, name, isGroup) = m[i];
            return InkWell(
              borderRadius: BorderRadius.circular(Radii.lg),
              onTap: () => _openChat(c, isGroup),
              child: SizedBox(
                width: 74,
                child: Column(children: [
                  const SizedBox(height: 4),
                  Stack(clipBehavior: Clip.none, children: [
                    InitialsAvatar(
                        name: name,
                        radius: 24,
                        imageUrl: widget.avatarOf?.call(c['avatar_url'])),
                    if (isGroup)
                      Positioned(
                        right: -2,
                        bottom: -2,
                        child: Container(
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                              color: scheme.primary,
                              shape: BoxShape.circle,
                              border:
                                  Border.all(color: scheme.surface, width: 2)),
                          child: Icon(Icons.groups_rounded,
                              size: 10, color: readableOn(scheme.primary)),
                        ),
                      ),
                  ]),
                  const SizedBox(height: 6),
                  _highlight(name, q, scheme,
                      maxLines: 1,
                      base: TextStyle(fontSize: 12, color: scheme.onSurface)),
                ]),
              ),
            );
          },
        ),
        ),
      ),
    ]);
  }

  /// One chat's card: its name + "N matches", the best few hits, Show all.
  Widget _chatCard(ColorScheme scheme, _Hits h, String q) {
    final first = h.items.first;
    final isGroup = first['is_group'] == true;
    final name = _chatName(first);
    final open = _expanded.contains(h.key);
    final shown = open ? h.items : h.items.take(3).toList();
    final avatar = widget.avatarOf
        ?.call(isGroup ? first['group_avatar'] : first['friend_avatar']);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: Material(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(Radii.lg),
        clipBehavior: Clip.antiAlias,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
            child: Row(children: [
              InitialsAvatar(name: name, radius: 15, imageUrl: avatar),
              const SizedBox(width: 10),
              Expanded(
                child: Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 14,
                        color: scheme.onSurface)),
              ),
              Text(
                  '${h.items.length} match${h.items.length == 1 ? '' : 'es'}',
                  style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: accentInk(scheme))),
            ]),
          ),
          for (final r in shown) _hitRow(scheme, r, q, isGroup),
          if (h.items.length > 3)
            TextButton(
              onPressed: () => setState(() =>
                  open ? _expanded.remove(h.key) : _expanded.add(h.key)),
              child: Text(open ? 'Show fewer' : 'Show all ${h.items.length}'),
            ),
          const SizedBox(height: 4),
        ]),
      ),
    );
  }

  Widget _hitRow(
      ColorScheme scheme, Map<String, dynamic> r, String q, bool isGroup) {
    // In a group, who said it ("Lorraine: …" / "You: …").
    String who = '';
    if (isGroup) {
      final sid = r['sender_id']?.toString();
      if (sid != null && sid == widget.myUserId?.toString()) {
        who = 'You';
      } else {
        final f = widget.people.firstWhere(
            (p) => p['id']?.toString() == sid,
            orElse: () => const <String, dynamic>{});
        final reg = (r['sender_name'] ?? '').toString();
        who = (f.isNotEmpty
                ? ContactNames.instance.displayName(of: f, registered: reg)
                : reg)
            .split(' ')
            .first;
      }
    }
    final active = _cursor >= 0 &&
        _cursor < _flat.length &&
        identical(_flat[_cursor], r);
    return InkWell(
      onTap: () => _open(r),
      child: Container(
        color: active ? scheme.primary.withValues(alpha: 0.10) : null,
        padding: const EdgeInsets.fromLTRB(52, 6, 12, 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Text.rich(
              TextSpan(children: [
                if (who.isNotEmpty)
                  TextSpan(
                      text: '$who: ',
                      style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface)),
                _hlSpan(_rowText(r), q, scheme),
              ]),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          Text(_when(r['timestamp']?.toString()),
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final q = _lastTerm;

    // Group by chat; best match first, then the most recent.
    final chats = <String, _Hits>{};
    final activity = <Map<String, dynamic>>[];
    for (final r in _results) {
      if (_isActivity(r)) {
        activity.add(r);
        continue;
      }
      final h = chats.putIfAbsent(_keyOf(r), () => _Hits(_keyOf(r)));
      h.items.add(r); // already newest first
      final sc = _score((r['content'] ?? '').toString(), q);
      if (sc > h.best) h.best = sc;
    }
    final ordered = chats.values.toList()
      ..sort((a, b) {
        final c = b.best.compareTo(a.best);
        if (c != 0) return c;
        return (b.items.first['timestamp'] ?? '')
            .toString()
            .compareTo((a.items.first['timestamp'] ?? '').toString());
      });
    for (final h in ordered) {
      // Inside a chat: whole words before word-starts before inside-words.
      h.items.sort((a, b) {
        final c = _score((b['content'] ?? '').toString(), q)
            .compareTo(_score((a['content'] ?? '').toString(), q));
        if (c != 0) return c;
        return (b['timestamp'] ?? '')
            .toString()
            .compareTo((a['timestamp'] ?? '').toString());
      });
    }
    final strip = _chatsStrip(scheme, q);
    final spaces = _spacesSection(scheme, q);
    final browsing = q.length >= 2 || _kind != null;
    final nothing = browsing &&
        !_loading &&
        _results.isEmpty &&
        _chatMatches(q).isEmpty &&
        _spaceMatches(q).isEmpty;
    // What ↑ ↓ walk through: the hits as shown, top to bottom.
    _flat = [
      for (final h in ordered)
        ...(_expanded.contains(h.key) ? h.items : h.items.take(3)),
      if (_activityOpen) ...activity,
    ];
    if (_cursor >= _flat.length) _cursor = _flat.length - 1;

    // Desktop opens this as a panel that slides away to the RIGHT: its close
    // arrow points that way too (a phone page keeps the usual ← back).
    final sidePanel = ModalRoute.of(context) is! PageRoute;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        leading: sidePanel
            ? IconButton(
                tooltip: 'Close search',
                icon: const Icon(Icons.arrow_forward_rounded),
                onPressed: () => Navigator.maybePop(context),
              )
            : null,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: Colors.transparent,
        toolbarHeight: 64,
        // Same frosted pill as the in-chat search.
        title: Padding(
          padding: const EdgeInsets.only(right: 12),
          child: _glassBar(scheme, isDark),
        ),
        bottom: PreferredSize(
          // track 38 + 8 + chips 32 + 8 + progress 2
          preferredSize: const Size.fromHeight(88),
          child: Column(children: [
            _kindTrack(),
            const SizedBox(height: 8),
            _filterBar(scheme),
            const SizedBox(height: 8),
            _loading
                ? LinearProgressIndicator(
                    minHeight: 2,
                    color: scheme.primary,
                    backgroundColor: Colors.transparent)
                : const SizedBox(height: 2),
          ]),
        ),
      ),
      body: !browsing
          ? _startScreen(scheme)
          : nothing
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                        q.length >= 2
                            ? 'Nothing matches “$q”'
                                '${_filtered ? ' with these filters' : ''}'
                            : 'No ${_kindLabel(_kind!).toLowerCase()} found'
                                '${_filtered ? ' with these filters' : ''}',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: scheme.onSurfaceVariant)),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.only(bottom: 24),
                  children: [
                    strip,
                    spaces,
                    if (ordered.isNotEmpty)
                      _sectionLabel(scheme, 'Messages',
                          trailing: '· ${_results.length - activity.length}'),
                    for (final h in ordered) _chatCard(scheme, h, q),
                    // The automatic jam / poll lines: kept, but out of the way.
                    if (activity.isNotEmpty) ...[
                      InkWell(
                        onTap: () =>
                            setState(() => _activityOpen = !_activityOpen),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(0, 4, 12, 0),
                          child: Row(children: [
                            Expanded(
                              child: _sectionLabel(scheme, 'Activity',
                                  trailing:
                                      '· ${activity.length} jam & poll lines'),
                            ),
                            Icon(
                                _activityOpen
                                    ? Icons.expand_less_rounded
                                    : Icons.expand_more_rounded,
                                color: scheme.onSurfaceVariant),
                          ]),
                        ),
                      ),
                      if (_activityOpen)
                        for (final r in activity)
                          ListTile(
                            dense: true,
                            leading: Icon(
                                (r['message_type'] ?? '') == 'poll'
                                    ? Icons.poll_rounded
                                    : Icons.emoji_events_rounded,
                                size: 18,
                                color: scheme.onSurfaceVariant),
                            title: Text(_chatName(r),
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13)),
                            subtitle: _highlight(
                                (r['content'] ?? '').toString(), q, scheme,
                                maxLines: 1),
                            trailing: Text(_when(r['timestamp']?.toString()),
                                style: TextStyle(
                                    fontSize: 11,
                                    color: scheme.onSurfaceVariant)),
                            onTap: () => _open(r),
                          ),
                    ],
                  ],
                ),
    );
  }
}
