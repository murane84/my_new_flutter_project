import 'dart:io' show File;
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show compute, defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:video_player/video_player.dart';
import 'package:video_compress/video_compress.dart';
import 'dart:convert' show base64Encode, jsonEncode;

import '../../services/audio_handler.dart';
import '../../utils/emoji_field.dart';
import '../../utils/net_image.dart' show kMaxDecode;
import '../../widgets/aluta_composer_field.dart';
import '../../theme/aluta_palette.dart';
import '../api_service.dart';
import '../gif_picker.dart';
import 'camera_capture.dart';
import 'status_audience_sheet.dart';
import '../../services/status_privacy.dart';
import '../../widgets/edge_scroll_row.dart';
import '../../utils/motion.dart';
import '../../utils/text_draft.dart';
import '../../utils/radii.dart';
import '../../utils/adaptive_sheet.dart';
import '../../utils/depth.dart';
import '../../widgets/keyboard_swap_panel.dart';
import 'song_moment.dart';
import 'story_models.dart' show kStatusVideoMax;
import '../../utils/image_compress.dart';
import '../../widgets/photo_editor.dart';
import '../../utils/toast_helper.dart';
import '../../services/plan_limits.dart';
import 'story_viewer.dart' show StoryHooks;



/// Entry point: a bottom sheet offering the four ways to post a story
/// (photo from gallery, camera photo, a short video clip, or a "now playing"
/// music moment). Each path ends in a compose page that uploads + posts, then
/// calls [onPosted] so the tray refreshes.
Future<void> showCreateStorySheet(
  BuildContext context, {
  required String apiBase,
  required VoidCallback onPosted,
}) async {
  await StatusPrivacy.instance.load();
  if (!context.mounted) return;
  final choice = await showAdaptiveSheet<String>(
    context: context,
    showDragHandle: true,
    // Scroll-controlled so the sheet sizes to its content and never clips the
    // last option (the old fixed height cut off "Now playing").
    isScrollControlled: true,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      Widget tile(IconData icon, String label, String value, String sub,
              {bool highlight = false}) =>
          ListTile(
            leading: CircleAvatar(
              backgroundColor:
                  highlight ? scheme.primary : scheme.primaryContainer,
              child: Icon(icon,
                  color: highlight
                      ? scheme.onPrimary
                      : scheme.onPrimaryContainer),
            ),
            title: Text(label,
                style: TextStyle(
                    fontWeight:
                        highlight ? FontWeight.bold : FontWeight.w500)),
            subtitle: Text(sub),
            onTap: () => Navigator.pop(ctx, value),
          );
      return SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
                child: Row(children: [
                  const Expanded(
                    child: Text('Add to your story',
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.bold)),
                  ),
                  // Who will see it — one tap to change.
                  ValueListenableBuilder<String>(
                    valueListenable: StatusPrivacy.instance.mode,
                    builder: (_, _, _) => ValueListenableBuilder<Set<int>>(
                      valueListenable: StatusPrivacy.instance.hidden,
                      builder: (_, _, _) => ActionChip(
                        avatar: Icon(Icons.visibility_rounded,
                            size: 16, color: scheme.primary),
                        label: Text(StatusPrivacy.instance.summary,
                            style: const TextStyle(fontSize: 12)),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => showStatusAudienceSheet(ctx),
                      ),
                    ),
                  ),
                ]),
              ),
              // Now playing first — it's Aluta's signature status.
              tile(Icons.music_note_rounded, 'Now playing', 'music',
                  'Share what you\'re listening to', highlight: true),
              tile(Icons.text_fields_rounded, 'Text', 'text',
                  'A colourful text status'),
              tile(Icons.gif_box_rounded, 'GIF / Sticker', 'sticker',
                  'Share an animated GIF or sticker'),
              tile(Icons.photo_library_rounded, 'Photo', 'gallery',
                  'Pick one or several from your gallery'),
              tile(Icons.photo_camera_rounded, 'Camera', 'camera',
                  'Take a photo or record a video'),
              tile(Icons.videocam_rounded, 'Video clip', 'video',
                  'A short clip (up to 30s)'),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
    },
  );

  if (choice == null || !context.mounted) return;

  if (choice == 'music') {
    // Auto-capture whatever is playing right now (the handler's placeholder is
    // 'Ozily' — 'Aluta' before the rename — when nothing real is loaded →
    // treat that as empty).
    final mi = audioHandler?.mediaItem.value;
    var t = (mi?.title ?? '').trim();
    var a = (mi?.artist ?? '').trim();
    if (t == 'Aluta' || t == 'Ozily') t = '';
    if (a == 'Aluta' || a == 'Ozily') a = '';
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _MusicStoryPage(
          apiBase: apiBase,
          onPosted: onPosted,
          initialTitle: t,
          initialArtist: a,
        ),
      ),
    );
    return;
  }

  if (choice == 'text') {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _TextStoryPage(onPosted: onPosted),
      ),
    );
    return;
  }

  if (choice == 'sticker') {
    await pickAndPostSticker(context, onPosted: onPosted);
    return;
  }

  final picker = ImagePicker();
  XFile? file;
  bool cameraVideo = false;
  try {
    if (choice == 'video') {
      file = await picker.pickVideo(
        source: ImageSource.gallery,
        maxDuration: kStatusVideoMax,
      );
    } else if (choice == 'camera') {
      // The in-app camera can take a photo or record a clip (up to 30s).
      final r = await captureMedia(context,
          maxVideoDuration: kStatusVideoMax);
      file = r?.file;
      cameraVideo = r?.isVideo ?? false;
    } else {
      // Several at once: each gets its own compose page ("Photo i of N"),
      // like a chat batch — Skip moves on, back stops the rest.
      final many =
          await picker.pickMultiImage(imageQuality: 90, maxWidth: 1600);
      if (many.length > 1) {
        if (!context.mounted) return;
        for (var i = 0; i < many.length; i++) {
          if (!context.mounted) return;
          final r = await Navigator.push<String>(
            context,
            MaterialPageRoute(
              builder: (_) => _MediaComposePage(
                kind: 'photo',
                file: many[i],
                onPosted: onPosted,
                index: i + 1,
                total: many.length,
              ),
            ),
          );
          final left = many.length - i - 1;
          if (r == null && left > 0) {
            if (context.mounted) {
              showToast(
                  context,
                  left == 1
                      ? "1 more photo wasn't posted"
                      : "$left more photos weren't posted");
            }
            return;
          }
        }
        return;
      }
      file = many.isEmpty ? null : many.first;
    }
  } catch (_) {
    file = null;
  }
  if (file == null || !context.mounted) return;

  final kind = (choice == 'video' || cameraVideo) ? 'video' : 'photo';
  await Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => _MediaComposePage(
        kind: kind,
        file: file!,
        onPosted: onPosted,
      ),
    ),
  );
}

/// Shared status backgrounds — solids and premium gradients — used by both the
/// text-status and GIF/sticker composers so they stay visually consistent.
/// Status backgrounds: the default purple, the gradient moods, and the deep
/// darks. Every solid colour comes from Aluta's shared palette instead (the
/// 🎨 button first in each strip opens it), so status, stories, the app
/// accent, bubbles and Our Space all offer the same colours.
const List<List<Color>> kStatusBgs = [
  [Color(0xFF5B2C83)], // purple (default)
  [Color(0xFF7C4DFF), Color(0xFF00E5FF)], // purple to cyan
  [Color(0xFFFF1744), Color(0xFFFF9100)], // sunset
  [Color(0xFFF50057), Color(0xFFFF4081)], // magenta to pink
  [Color(0xFF11998E), Color(0xFF38EF7D)], // teal to mint
  [Color(0xFF1E88E5), Color(0xFF00E5FF)], // blue to cyan
  [Color(0xFFFFEA00), Color(0xFFFF9100)], // neon yellow to orange
  [Color(0xFFD500F9), Color(0xFF7C4DFF)], // violet to purple
  [Color(0xFFEE0979), Color(0xFFFF6A00)], // pink to orange
  [Color(0xFF00C853), Color(0xFF76FF03)], // green to lime
  [Color(0xFFB24592), Color(0xFFF15F79)], // rose wine
  [Color(0xFF870000), Color(0xFF190A05)], // deep love
  [Color(0xFF141E30), Color(0xFF243B55)], // deep navy
  [Color(0xFF0F2027)], // near-black
  [Color(0xFF232526)], // charcoal
  [Color(0xFF1A1A2E)], // midnight
];

/// First swatch of every status background strip: opens Aluta's shared
/// palette. Shows the picked palette colour (ringed) once one is chosen.
class StatusPaletteButton extends StatelessWidget {
  const StatusPaletteButton({
    super.key,
    required this.ink,
    required this.onPicked,
    this.current,
    this.size = 32,
  });
  final Color ink;
  final Color? current;
  final double size;
  final ValueChanged<Color> onPicked;

  Future<void> _open(BuildContext context) async {
    final scheme = Theme.of(context).colorScheme;
    final picked = await showAdaptiveSheet<Color>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Background colour',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface)),
              const SizedBox(height: 10),
              AlutaPaletteGrid(
                dot: (sw, sz, glow) {
                  final sel = current?.toARGB32() == sw.color.toARGB32();
                  return Tooltip(
                    message: sw.name,
                    waitDuration: const Duration(milliseconds: 500),
                    child: GestureDetector(
                      onTap: () => Navigator.pop(ctx, sw.color),
                      child: Container(
                        width: sz,
                        height: sz,
                        decoration: BoxDecoration(
                          color: sw.color,
                          shape: BoxShape.circle,
                          border: Border.all(
                              color: sel ? scheme.surface : Colors.transparent,
                              width: sel ? 2.5 : 0),
                          boxShadow: [
                            if (sel)
                              BoxShadow(
                                  color: sw.color,
                                  spreadRadius: 2.5,
                                  blurRadius: 0),
                            BoxShadow(
                              color: sw.color.withValues(
                                  alpha: glow ? 0.55 : 0.25),
                              blurRadius: glow ? 12 : 5,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: sel
                            ? Icon(Icons.check_rounded,
                                size: 18,
                                color: sw.color.computeLuminance() > 0.55
                                    ? Colors.black87
                                    : Colors.white)
                            : null,
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
    if (picked != null) onPicked(picked);
  }

  @override
  Widget build(BuildContext context) {
    final c = current;
    return Tooltip(
      message: 'All colours',
      child: GestureDetector(
        onTap: () => _open(context),
        child: AnimatedContainer(
          duration: Motion.quick,
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: c,
            gradient: c == null
                ? const SweepGradient(colors: [
                    Color(0xFFFF2E88),
                    Color(0xFFB026FF),
                    Color(0xFF2D7DFF),
                    Color(0xFF17E9E0),
                    Color(0xFF2BE86B),
                    Color(0xFFFFE500),
                    Color(0xFFFF7A00),
                    Color(0xFFFF2E88),
                  ])
                : null,
            border: Border.all(
              color: c != null ? ink : ink.withValues(alpha: 0.35),
              width: c != null ? 3 : 1.5,
            ),
          ),
          child: Icon(
            c != null ? Icons.check_rounded : Icons.palette_rounded,
            size: 16,
            color: c == null
                ? Colors.white
                : (c.computeLuminance() > 0.55
                    ? Colors.black87
                    : Colors.white),
          ),
        ),
      ),
    );
  }
}

/// Open the GIF / sticker picker and post the chosen one as a standalone
/// "sticker" status — a non-superseding story that animates in the viewer
/// (unlike a "music" story, which is a singleton). Returns true when posted.
Future<bool> pickAndPostSticker(
  BuildContext context, {
  required VoidCallback onPosted,
}) async {
  final url = await showAdaptiveSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
    ),
    builder: (ctx) => SafeArea(
      child: SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.6,
        child: GifPicker(
          onSelected: (gif) => Navigator.pop(ctx, gif.fullUrl),
        ),
      ),
    ),
  );
  if (url == null || url.isEmpty || !context.mounted) return false;
  // Preview the sticker over a chosen background, then post.
  final posted = await Navigator.push<bool>(
    context,
    MaterialPageRoute(
      builder: (_) => _StickerComposePage(gifUrl: url, onPosted: onPosted),
    ),
  );
  return posted == true;
}

String _mimeFor(XFile file, String kind) {
  final m = file.mimeType;
  if (m != null && m.isNotEmpty) return m;
  final name = file.name.toLowerCase();
  if (kind == 'video') {
    if (name.endsWith('.mov')) return 'video/quicktime';
    if (name.endsWith('.webm')) return 'video/webm';
    return 'video/mp4';
  }
  if (name.endsWith('.png')) return 'image/png';
  if (name.endsWith('.webp')) return 'image/webp';
  if (name.endsWith('.gif')) return 'image/gif';
  return 'image/jpeg';
}

// ── Photo / video compose ────────────────────────────────────────────────────
class _MediaComposePage extends StatefulWidget {
  final String kind; // "photo" | "video"
  final XFile file;
  final VoidCallback onPosted;

  const _MediaComposePage({
    required this.kind,
    required this.file,
    required this.onPosted,
    this.index = 0,
    this.total = 0,
  });
  // In a batch of photos: which one (1-based) of how many. 0/0 = single.
  // The page pops 'posted', 'skip', or null (backed out → the batch stops).
  final int index;
  final int total;

  @override
  State<_MediaComposePage> createState() => _MediaComposePageState();
}

class _MediaComposePageState extends State<_MediaComposePage> {
  final TextEditingController _caption = TextEditingController();
  Uint8List? _bytes;
  bool _posting = false;
  VideoPlayerController? _video;
  bool _videoFailed = false; // no playback backend here (e.g. Windows / web)
  bool _showEmoji = false; // inline emoji panel (caption stays visible above)
  final FocusNode _captionFocus = FocusNode();

  void _toggleEmoji(BuildContext button) {
    final open = toggleComposerEmoji(
        button: button,
        controller: _caption,
        focus: _captionFocus,
        open: _showEmoji);
    if (open != _showEmoji) setState(() => _showEmoji = open);
  }

  @override
  void initState() {
    super.initState();
    _load();
    if (widget.kind == 'video') _initVideo();
  }

  Future<void> _load() async {
    final b = await widget.file.readAsBytes();
    if (!mounted) return;
    setState(() => _bytes = b);
  }

  // What actually goes up — the same rules as a chat photo/video: photos
  // shrink (≤1600px, see-through kept), big phone videos compress, and
  // anything still over the plan's size says so plainly.
  String? _upMime;
  String? _upName;
  // Set once the photo was drawn on (the editor flattens it to PNG).
  String? _editedMime;

  /// The same editor as a chat photo — draw, highlight, shapes, emoji, text —
  /// then back here for the caption, song and post.
  Future<void> _edit() async {
    final b = _bytes;
    if (b == null || _posting) return;
    final r = await Navigator.of(context).push<Map<String, dynamic>?>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => PhotoEditorScreen(imageBytes: b, editOnly: true),
      ),
    );
    final out = r?['bytes'];
    final mime = r?['mime'] as String?;
    if (!mounted || out is! Uint8List || mime == null) return; // unchanged
    setState(() {
      _bytes = out;
      _editedMime = mime;
    });
  }

  Future<Uint8List?> _prepared() async {
    final held = _bytes;
    if (held == null) return null;
    // Typed non-null: it's reassigned inside try blocks below.
    Uint8List bytes = held;
    var mime = _editedMime ?? _mimeFor(widget.file, widget.kind);
    var name = widget.file.name;
    String renamed(String ext) {
      final dot = name.lastIndexOf('.');
      return '${dot > 0 ? name.substring(0, dot) : name}.$ext';
    }
    if (_editedMime == 'image/png') name = renamed('png');

    if (widget.kind == 'photo' &&
        mime != 'image/gif' &&
        bytes.length > kPhotoCompressOver) {
      try {
        final c = await compute(compressPhotoForUpload, bytes);
        if (c.isNotEmpty && c.length < bytes.length) {
          bytes = c;
          mime = compressedPhotoMime(c);
          name = renamed(mime == 'image/png' ? 'png' : 'jpg');
        }
      } catch (_) {/* keep the original */}
    }
    final phone = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    if (widget.kind == 'video' &&
        phone &&
        widget.file.path.isNotEmpty &&
        bytes.length > 12 * 1024 * 1024) {
      _toast('Compressing video…');
      try {
        final info = await VideoCompress.compressVideo(widget.file.path,
            quality: VideoQuality.MediumQuality,
            deleteOrigin: false,
            includeAudio: true);
        final cb = await info?.file?.readAsBytes();
        if (cb != null && cb.isNotEmpty && cb.length < bytes.length) {
          bytes = Uint8List.fromList(cb);
          mime = 'video/mp4';
          name = renamed('mp4');
        }
      } catch (_) {/* keep the original */}
    }
    if (bytes.length > PlanLimits.instance.fileBytes) {
      _toast(widget.kind == 'video'
          ? 'Video is too large to post (${PlanLimits.instance.fileNote}).'
          : 'Photo is too large to post (${PlanLimits.instance.fileNote}).');
      return null;
    }
    _upMime = mime;
    _upName = name;
    return bytes;
  }

  Future<void> _initVideo() async {
    // Preview plays from the picked file path (native only); web/desktop with
    // no backend fall back to the filmstrip card.
    if (kIsWeb || widget.file.path.isEmpty) {
      setState(() => _videoFailed = true);
      return;
    }
    final ctrl = VideoPlayerController.file(File(widget.file.path));
    _video = ctrl;
    try {
      await ctrl.initialize();
      if (!mounted) {
        ctrl.dispose();
        return;
      }
      await ctrl.setLooping(true);
      await ctrl.play();
      if (!mounted) return;
      setState(() {});
    } catch (_) {
      if (!mounted) return;
      setState(() => _videoFailed = true);
    }
  }

  @override
  void dispose() {
    _caption.dispose();
    _captionFocus.dispose();
    _video?.dispose();
    super.dispose();
  }

  /// A tiny JPEG of a video's first frame, so friends' status list can show
  /// what it is before they open it (phones only; null elsewhere).
  Future<String?> _videoThumb() async {
    if (kIsWeb || widget.kind != 'video' || widget.file.path.isEmpty) {
      return null;
    }
    try {
      final b = await VideoCompress.getByteThumbnail(widget.file.path,
          quality: 30, position: 0);
      if (b == null || b.isEmpty || b.length > 28000) return null;
      return 'data:image/jpeg;base64,${base64Encode(b)}';
    } catch (_) {
      return null;
    }
  }

  // A song moment under a photo status (song_moment.dart).
  SongMoment? _moment;

  Future<void> _addSong() async {
    final m = await pickSongMoment(context);
    if (m != null && mounted) setState(() => _moment = m);
  }

  /// A duo status: this photo goes to my person as "add your half"; when
  /// they do, one side-by-side status goes live from both of us.
  Future<void> _sendDuo(({int id, String name}) partner) async {
    if (_bytes == null || _posting) return;
    setState(() => _posting = true);
    final bytes = await _prepared();
    if (!mounted) return;
    if (bytes == null) {
      setState(() => _posting = false);
      return;
    }
    final mime = _upMime!;
    // 🔒 Locked on this phone when their Aluta can open it, like any photo.
    Map<String, dynamic>? sent;
    try {
      sent = await ApiService().sendMediaTo(partner.id, bytes,
          type: 'image',
          filename: _upName!,
          mime: mime,
          content: '📸 Duo status — add your half 💞',
          meta: jsonEncode({'duo': 1}));
    } catch (_) {
      sent = null;
    }
    if (!mounted) return;
    setState(() => _posting = false);
    if (sent == null) {
      _toast('Couldn’t send it — try again');
      return;
    }
    final first = partner.name.trim().split(RegExp(r'\s+')).first;
    _toast('Sent to $first — it goes live when they add their half 💞');
    Navigator.pop(context, 'posted');
  }

  Widget _songChip() {
    final m = _moment;
    String t(int ms) =>
        '${ms ~/ 60000}:${((ms ~/ 1000) % 60).toString().padLeft(2, '0')}';
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Material(
          color: Colors.white.withValues(alpha: 0.14),
          shape: StadiumBorder(
              side: BorderSide(color: Colors.white.withValues(alpha: 0.25))),
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: _posting ? null : _addSong,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 7, 6, 7),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.music_note_rounded,
                    size: 16, color: Colors.white),
                const SizedBox(width: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 220),
                  child: Text(
                      m == null
                          ? 'Add a song'
                          : '${m.title} · ${t(m.startMs)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: Colors.white, fontWeight: FontWeight.w700)),
                ),
                if (m != null)
                  InkResponse(
                    onTap: () => setState(() => _moment = null),
                    radius: 14,
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 6),
                      child: Icon(Icons.close_rounded,
                          size: 15, color: Colors.white70),
                    ),
                  )
                else
                  const SizedBox(width: 6),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _post() async {
    if (_bytes == null || _posting) return;
    setState(() => _posting = true);
    final bytes = await _prepared();
    if (!mounted) return;
    if (bytes == null) {
      setState(() => _posting = false);
      return;
    }
    final mime = _upMime!;
    final assetId = await ApiService().uploadStoryMedia(
      bytes: bytes,
      filename: _upName!,
      mime: mime,
    );
    if (!mounted) return;
    if (assetId == null) {
      setState(() => _posting = false);
      _toast('Upload failed — please try again');
      return;
    }
    // The song moment travels as its own small clip.
    final m = widget.kind == 'photo' ? _moment : null;
    final song = m == null ? null : await uploadSongMoment(m);
    if (!mounted) return;
    if (m != null && song == null) {
      setState(() => _posting = false);
      _toast('Couldn’t add the song — try another, or post without it');
      return;
    }
    final created = await ApiService().createStory(
      kind: widget.kind,
      mediaAssetId: assetId,
      mediaMime: mime,
      caption: _caption.text.trim(),
      thumb: await _videoThumb(),
      songAssetId: song?.$1,
      songTitle: m?.title,
      songStartMs: song?.$2,
    );
    if (!mounted) return;
    setState(() => _posting = false);
    if (created == null) {
      _toast('Could not post story');
      return;
    }
    widget.onPosted();
    Navigator.pop(context, 'posted');
  }

  void _toast(String msg) => showToast(context, msg);

  @override
  Widget build(BuildContext context) {
    final batch = widget.total > 1;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: batch
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('New story', style: TextStyle(fontSize: 16)),
                  Text('Photo ${widget.index} of ${widget.total}',
                      style: const TextStyle(
                          fontSize: 11.5, color: Colors.white70)),
                ],
              )
            : const Text('New story'),
        actions: [
          if (batch)
            TextButton(
              onPressed: _posting ? null : () => Navigator.pop(context, 'skip'),
              child: const Text('Skip',
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.w700)),
            ),
          if (widget.kind == 'photo')
            TextButton.icon(
              onPressed: _bytes == null || _posting ? null : _edit,
              icon: const Icon(Icons.brush_rounded, color: Colors.white),
              label: const Text('Draw',
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.w700)),
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Center(
              child: widget.kind == 'video'
                  ? _videoCard()
                  : (_bytes != null
                      ? Image.memory(_bytes!,
                          fit: BoxFit.contain, cacheWidth: kMaxDecode)
                      : const CircularProgressIndicator(color: Colors.white)),
            ),
          ),
          Container(
            color: Colors.black,
            // The Scaffold already insets for the keyboard (resizeToAvoidBottom
            // Inset), so DON'T add viewInsets here too — that double-counted the
            // keyboard height (image squeezed up + a blank gap). Just a little
            // breathing room; the Scaffold lifts this bar above the keyboard.
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (widget.kind == 'video' &&
                  (_video?.value.duration ?? Duration.zero) > kStatusVideoMax)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                      'Statuses play the first ${kStatusVideoMax.inSeconds} seconds of a video.',
                      style: const TextStyle(
                          color: Colors.white70, fontSize: 12.5)),
                ),
              if (widget.kind == 'photo')
                Row(children: [
                  Flexible(child: _songChip()),
                  if (StoryHooks.myPartner?.call() case final p?) ...[
                    const SizedBox(width: 8),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: ActionChip(
                        backgroundColor: Colors.white.withValues(alpha: 0.14),
                        side: BorderSide(
                            color: Colors.white.withValues(alpha: 0.25)),
                        shape: const StadiumBorder(),
                        label: Text(
                            '💞 Duo with ${p.name.trim().split(RegExp(r'\s+')).first}',
                            style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w700)),
                        onPressed: _posting ? null : () => _sendDuo(p),
                      ),
                    ),
                  ],
                ]),
              Row(
              children: [
                Expanded(
                  // Same pill (and keystroke ticks) as the chat composer.
                  child: AlutaComposerField(
                    controller: _caption,
                    focusNode: _captionFocus,
                    hint: 'Add a caption…',
                    maxLines: 3,
                    dark: true,
                    // Tapping the field to type dismisses the emoji panel so
                    // the keyboard can take over.
                    onTap: () {
                      if (_showEmoji) setState(() => _showEmoji = false);
                    },
                    leading: Builder(
                      builder: (btn) => IconButton(
                        icon: Icon(_showEmoji
                            ? Icons.keyboard_rounded
                            : Icons.emoji_emotions_outlined),
                        tooltip: _showEmoji ? 'Keyboard' : 'Add emoji',
                        onPressed: () => _toggleEmoji(btn),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _posting
                    ? const SizedBox(
                        width: 48,
                        height: 48,
                        child: Center(
                          child: SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white),
                          ),
                        ),
                      )
                    : FloatingActionButton(
                        onPressed: _bytes == null ? null : _post,
                        child: const Icon(Icons.send_rounded),
                      ),
              ],
            ),
            ]),
          ),
          // Inline emoji panel: the caption bar stays visible directly above and
          // updates live as emojis are tapped (no covering modal sheet).
          KeyboardSwapPanel(
            open: _showEmoji,
            builder: (h) => inlineEmojiPicker(context, _caption, height: h),
          ),
        ],
      ),
    );
  }

  Widget _videoCard() {
    final v = _video;
    if (v != null && v.value.isInitialized) {
      return ValueListenableBuilder<VideoPlayerValue>(
        valueListenable: v,
        builder: (_, val, _) => GestureDetector(
          onTap: () => val.isPlaying ? v.pause() : v.play(),
          child: Stack(
            alignment: Alignment.center,
            children: [
              AspectRatio(
                aspectRatio: val.aspectRatio == 0 ? 9 / 16 : val.aspectRatio,
                child: VideoPlayer(v),
              ),
              if (!val.isPlaying)
                const Icon(Icons.play_circle_fill_rounded,
                    color: Colors.white70, size: 68),
              Positioned(
                right: 12,
                bottom: 12,
                child: IconButton(
                  icon: Icon(
                    val.volume == 0
                        ? Icons.volume_off_rounded
                        : Icons.volume_up_rounded,
                    color: Colors.white,
                  ),
                  onPressed: () => v.setVolume(val.volume == 0 ? 1 : 0),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (_videoFailed) return _videoFallbackCard();
    return const CircularProgressIndicator(color: Colors.white);
  }

  Widget _videoFallbackCard() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.movie_creation_rounded,
            color: Colors.white70, size: 96),
        const SizedBox(height: 12),
        Text(
          widget.file.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white70),
        ),
        const SizedBox(height: 4),
        const Text('Clip ready to share',
            style: TextStyle(color: Colors.white38, fontSize: 12)),
      ],
    );
  }
}

// ── "Now playing" compose ────────────────────────────────────────────────────
class _MusicStoryPage extends StatefulWidget {
  final String apiBase;
  final VoidCallback onPosted;
  final String initialTitle;
  final String initialArtist;

  const _MusicStoryPage({
    required this.apiBase,
    required this.onPosted,
    this.initialTitle = '',
    this.initialArtist = '',
  });

  @override
  State<_MusicStoryPage> createState() => _MusicStoryPageState();
}

class _MusicStoryPageState extends State<_MusicStoryPage> {
  // Tap-to-cycle background gradients (stored as "hex1,hex2"). A wide vibe
  // range — deep/vivid, neon, romantic, warm-white and black — so the text ink
  // adapts to each (see _ink) and stays readable on light backgrounds too.
  static const List<List<Color>> _palettes = [
    // Deep & vivid
    [Color(0xFF5B2C83), Color(0xFF1D1040)], // purple night
    [Color(0xFF11998E), Color(0xFF38EF7D)], // emerald
    [Color(0xFFEE0979), Color(0xFFFF6A00)], // sunset
    [Color(0xFF2193B0), Color(0xFF6DD5ED)], // sky
    [Color(0xFF373B44), Color(0xFF4286F4)], // steel blue
    [Color(0xFF0F2027), Color(0xFF2C5364)], // deep sea
    // Neon
    [Color(0xFFFF2FB9), Color(0xFF00E5FF)], // neon pink → cyan
    [Color(0xFF39FF14), Color(0xFF00E5A0)], // neon green
    [Color(0xFF7F00FF), Color(0xFFE100FF)], // electric violet
    // Romantic
    [Color(0xFFB24592), Color(0xFFF15F79)], // rose wine
    [Color(0xFF870000), Color(0xFF190A05)], // deep love
    [Color(0xFFDA4453), Color(0xFF89216B)], // blush
    // Sun & gold
    [Color(0xFFFFB75E), Color(0xFFED8F03)], // gold sunrise
    // Warm white / cream (light — ink flips dark)
    [Color(0xFFFFF6EC), Color(0xFFFCE9D6)], // warm white
    [Color(0xFFF7F3E9), Color(0xFFF5D9A8)], // gold cream
    // Black & charcoal
    [Color(0xFF000000), Color(0xFF1A1A1A)], // black
    [Color(0xFF232526), Color(0xFF414345)], // charcoal
  ];

  final TextEditingController _title = TextEditingController();
  final TextEditingController _artist = TextEditingController();
  final TextEditingController _caption = TextEditingController();
  int _bg = 0;
  List<Color>? _custom; // a palette colour (as a soft self-gradient)
  List<Color> get _cur => _custom ?? _palettes[_bg];
  String? _stickerUrl; // chosen GIF/sticker (animates with the song)
  bool _posting = false;
  bool _showEmoji = false; // inline emoji panel (field stays visible above it)
  final ScrollController _scroll = ScrollController();
  final FocusNode _captionFocus = FocusNode();

  void _toggleEmoji(BuildContext button) {
    final opening = toggleComposerEmoji(
        button: button,
        controller: _caption,
        focus: _captionFocus,
        open: _showEmoji);
    if (opening != _showEmoji) setState(() => _showEmoji = opening);
    if (opening) {
      // Scroll the caption field (bottom of the form) into view just above
      // the panel so you can see what you're typing.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.animateTo(
            _scroll.position.maxScrollExtent,
            duration: Motion.standard,
            curve: Curves.easeOut,
          );
        }
      });
    }
  }

  /// Tap anywhere on the form (outside a field / the panel) → drop the keyboard
  /// and the emoji panel.
  void _dismissInput() {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_showEmoji) setState(() => _showEmoji = false);
  }

  @override
  void initState() {
    super.initState();
    // Pre-fill from the currently playing track (empty if nothing is playing).
    _title.text = widget.initialTitle;
    _artist.text = widget.initialArtist;
  }

  @override
  void dispose() {
    _title.dispose();
    _artist.dispose();
    _caption.dispose();
    _captionFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  String _hex(Color c) => '#${c.toARGB32().toRadixString(16).padLeft(8, '0')}';
  String _bgValue() => '${_hex(_cur[0])},${_hex(_cur[1])}';

  /// Foreground "ink" for a gradient: near-black on light backgrounds (warm
  /// white / cream), white on dark ones — so overlaid text is always legible.
  static Color _ink(List<Color> pair) {
    final l =
        (pair[0].computeLuminance() + pair[1].computeLuminance()) / 2;
    return l > 0.55 ? const Color(0xFF15171C) : Colors.white;
  }

  Future<void> _pickSticker() async {
    final url = await showAdaptiveSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.6,
          child: GifPicker(
            onSelected: (gif) => Navigator.pop(ctx, gif.fullUrl),
          ),
        ),
      ),
    );
    if (url != null && mounted) setState(() => _stickerUrl = url);
  }

  Future<void> _post() async {
    if (_posting) return;
    final title = _title.text.trim();
    if (title.isEmpty) {
      _toast('Add the song title');
      return;
    }
    setState(() => _posting = true);
    final created = await ApiService().createStory(
      kind: 'music',
      musicTitle: title,
      musicArtist: _artist.text.trim().isEmpty ? null : _artist.text.trim(),
      caption: _caption.text.trim(),
      background: _bgValue(),
      musicArtUrl: _stickerUrl,
    );
    if (!mounted) return;
    setState(() => _posting = false);
    if (created == null) {
      _toast('Could not post story');
      return;
    }
    widget.onPosted();
    Navigator.pop(context);
  }

  void _toast(String msg) => showToast(context, msg);

  @override
  Widget build(BuildContext context) {
    final ink = _ink(_cur);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        foregroundColor: ink,
        // Explicit ink colour: the app's global appBarTheme.titleTextStyle is
        // pinned to the platform theme's onSurface, which would ignore the
        // chosen status background (e.g. black title on a black background). Tie
        // the title to the background's ink so it's always legible.
        title: Text('Now playing',
            style: TextStyle(
                color: ink, fontWeight: FontWeight.w700, fontSize: 18)),
        actions: [
          IconButton(
            tooltip: 'Add a GIF / sticker',
            icon: const Icon(Icons.gif_box_outlined),
            onPressed: _pickSticker,
          ),
        ],
      ),
      extendBodyBehindAppBar: true,
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: _cur,
          ),
        ),
        // Fill the whole screen so the gradient has no black blank below the
        // short form on tall desktop/web windows.
        child: SizedBox.expand(
          child: SafeArea(
            child: Column(
              children: [
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _dismissInput,
                    child: SingleChildScrollView(
                    controller: _scroll,
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      children: [
                        const SizedBox(height: 8),
                        // Sticker/GIF (animates) if chosen, else a note tile.
                        GestureDetector(
                          onTap: _pickSticker,
                          child: SizedBox(
                            width: 150,
                            height: 150,
                            child: _stickerUrl != null
                                ? Stack(
                                    clipBehavior: Clip.none,
                                    children: [
                                      ClipRRect(
                                        borderRadius:
                                            BorderRadius.circular(Radii.xl),
                                        child: Image.network(
                                          _stickerUrl!,
                                          width: 150,
                                          height: 150,
                                          fit: BoxFit.contain,
                                        ),
                                      ),
                                      Positioned(
                                        top: -8,
                                        right: -8,
                                        // A dark scrim badge with a white
                                        // glyph so "remove" is visible over any
                                        // sticker (a white icon vanished on a
                                        // white sticker before).
                                        child: GestureDetector(
                                          onTap: () => setState(
                                              () => _stickerUrl = null),
                                          child: Container(
                                            width: 26,
                                            height: 26,
                                            alignment: Alignment.center,
                                            decoration: BoxDecoration(
                                              color: Colors.black
                                                  .withValues(alpha: 0.60),
                                              shape: BoxShape.circle,
                                              border: Border.all(
                                                color: Colors.white
                                                    .withValues(alpha: 0.85),
                                                width: 1.5,
                                              ),
                                              boxShadow: [
                                                BoxShadow(
                                                  color: Colors.black
                                                      .withValues(alpha: 0.30),
                                                  blurRadius: Depth.xs,
                                                ),
                                              ],
                                            ),
                                            child: const Icon(
                                                Icons.close_rounded,
                                                color: Colors.white,
                                                size: 16),
                                          ),
                                        ),
                                      ),
                                    ],
                                  )
                                : Container(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(Radii.xl),
                                      color: ink.withValues(alpha: 0.12),
                                    ),
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Icon(Icons.gif_box_outlined,
                                            color: ink, size: 46),
                                        const SizedBox(height: 6),
                                        Text('Add a sticker',
                                            style: TextStyle(
                                                color: ink
                                                    .withValues(alpha: 0.7),
                                                fontSize: 12)),
                                      ],
                                    ),
                                  ),
                          ),
                        ),
                        const SizedBox(height: 22),
                        _field(_title, 'Song title', ink),
                        const SizedBox(height: 12),
                        _field(_artist, 'Artist (optional)', ink),
                        const SizedBox(height: 12),
                        _field(_caption, 'Say something (optional)', ink,
                            onEmoji: _toggleEmoji, focus: _captionFocus),
                        const SizedBox(height: 12),
                      ],
                    ),
                  ),
                  ),
                ),
                // Visible background picker — tap a swatch to recolour (was a
                // blind cycle button before), matching the other composers.
                // Same bottom bar as the text and sticker composers: colour
                // strip with the send button beside it.
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Row(
                    children: [
                      Expanded(child: _bgStrip(ink)),
                      const SizedBox(width: 8),
                      FloatingActionButton(
                        onPressed: _posting ? null : _post,
                        child: _posting
                            ? const SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white))
                            : const Icon(Icons.send_rounded),
                      ),
                    ],
                  ),
                ),
                // Inline emoji panel: the caption stays visible above and
                // updates live as emojis are tapped (no covering modal).
                KeyboardSwapPanel(
                  open: _showEmoji,
                  builder: (h) =>
                      inlineEmojiPicker(context, _caption, height: h),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _bgStrip(Color ink) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: SizedBox(
        height: 44,
        child: EdgeScrollRow(builder: (_, edgeCtrl) => ListView.separated(controller: edgeCtrl, 
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          itemCount: _palettes.length + 1,
          separatorBuilder: (_, _) => const SizedBox(width: 10),
          itemBuilder: (_, i) {
            if (i == 0) {
              return StatusPaletteButton(
                ink: ink,
                current: _custom?.first,
                size: _custom != null ? 38 : 30,
                onPicked: (c) => setState(() => _custom = [
                      c,
                      Color.lerp(c, Colors.black, 0.35)!,
                    ]),
              );
            }
            final pair = _palettes[i - 1];
            final selected = _custom == null && i - 1 == _bg;
            return GestureDetector(
              onTap: () => setState(() {
                _bg = i - 1;
                _custom = null;
              }),
              child: AnimatedContainer(
                duration: Motion.quick,
                width: selected ? 38 : 30,
                height: selected ? 38 : 30,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: pair,
                  ),
                  border: Border.all(
                    color: selected ? ink : ink.withValues(alpha: 0.35),
                    width: selected ? 3 : 1.5,
                  ),
                  boxShadow: selected
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.25),
                            blurRadius: Depth.sm,
                            offset: const Offset(0, 3),
                          ),
                        ]
                      : null,
                ),
                child: selected
                    ? Icon(Icons.check_rounded, size: 16, color: _ink(pair))
                    : null,
              ),
            );
          },
        )),
      ),
    );
  }

  Widget _field(TextEditingController c, String hint, Color ink,
      {void Function(BuildContext button)? onEmoji, FocusNode? focus}) {
    return TextField(
      controller: c,
      focusNode: focus,
      style: TextStyle(color: ink),
      onTap: () {
        if (_showEmoji) setState(() => _showEmoji = false);
      },
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(color: ink.withValues(alpha: 0.6)),
        filled: true,
        fillColor: ink.withValues(alpha: 0.12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.lg),
          borderSide: BorderSide.none,
        ),
        suffixIcon: onEmoji == null
            ? null
            : Builder(
                builder: (btn) => IconButton(
                  icon: Icon(
                      _showEmoji
                          ? Icons.keyboard_rounded
                          : Icons.emoji_emotions_outlined,
                      color: ink.withValues(alpha: 0.75)),
                  tooltip: _showEmoji ? 'Keyboard' : 'Add emoji',
                  onPressed: () => onEmoji(btn),
                ),
              ),
      ),
    );
  }
}

// ── Text-only status ─────────────────────────────────────────────────────────
class _TextStoryPage extends StatefulWidget {
  final VoidCallback onPosted;

  const _TextStoryPage({required this.onPosted});

  @override
  State<_TextStoryPage> createState() => _TextStoryPageState();
}

class _TextStoryPageState extends State<_TextStoryPage> {
  // Each background is a solid ([one]) or a gradient ([a, b]). Premium
  // gradients first, then bright / neon solids — richer than a flat WhatsApp
  // text status. Gradients persist as "hexA,hexB" (the viewer renders them).
  static const List<List<Color>> _bgs = kStatusBgs;

  final TextEditingController _text = TextEditingController();
  int _bg = 0;
  List<Color>? _custom; // a solid from the Aluta palette
  List<Color> get _cur => _custom ?? _bgs[_bg];
  bool _posting = false;
  bool _showEmoji = false; // inline emoji panel (text stays visible above it)
  final FocusNode _textFocus = FocusNode();
  // The words stay if the page closes before posting.
  late final TextDraft _draft;

  @override
  void initState() {
    super.initState();
    _draft = TextDraft('story_text', [_text]);
    // Live-resize the text as it grows/shrinks.
    _text.addListener(_onChanged);
  }

  void _onChanged() => setState(() {});

  @override
  void dispose() {
    _text.removeListener(_onChanged);
    _draft.dispose();
    _text.dispose();
    _textFocus.dispose();
    super.dispose();
  }

  String _hex(Color c) => '#${c.toARGB32().toRadixString(16).padLeft(8, '0')}';

  String _bgValue() {
    final cs = _cur;
    return cs.length >= 2 ? '${_hex(cs[0])},${_hex(cs[1])}' : _hex(cs[0]);
  }

  // Average-luminance contrast ink — matches the viewer, so what you compose is
  // exactly what viewers see, on every background regardless of app theme.
  Color _inkFor(List<Color> cs) {
    final l = cs.map((c) => c.computeLuminance()).reduce((a, b) => a + b) /
        cs.length;
    return l > 0.55 ? const Color(0xFF15171C) : Colors.white;
  }

  // Auto-fit: short statuses are big & bold, long ones shrink to stay on-screen.
  double _fontFor(String s) {
    final n = s.trim().length;
    if (n <= 24) return 36;
    if (n <= 60) return 30;
    if (n <= 140) return 24;
    return 19;
  }

  // Always a gradient (a plain colour = the same colour twice): animating
  // between a plain colour and a gradient fades through transparent, which
  // flashed the dark backdrop whenever you left purple.
  BoxDecoration _decoration(List<Color> cs) => BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: cs.length >= 2 ? cs : [cs[0], cs[0]],
        ),
      );

  Future<void> _post() async {
    final text = _text.text.trim();
    if (text.isEmpty) {
      _toast('Type something first');
      return;
    }
    setState(() => _posting = true);
    final created = await ApiService().createStory(
      kind: 'text',
      caption: text,
      background: _bgValue(),
    );
    if (!mounted) return;
    setState(() => _posting = false);
    if (created == null) {
      _toast('Could not post status');
      return;
    }
    _draft.clear();
    widget.onPosted();
    Navigator.pop(context);
  }

  void _toast(String msg) => showToast(context, msg);

  Future<void> _addSticker() async {
    final ok = await pickAndPostSticker(context, onPosted: widget.onPosted);
    if (ok && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final cs = _cur;
    final ink = _inkFor(cs);
    final onDark = ink == Colors.white;
    final fontSize = _fontFor(_text.text);
    final shadow = <Shadow>[
      Shadow(
        color: (onDark ? Colors.black : Colors.white).withValues(alpha: 0.26),
        blurRadius: Depth.md,
      ),
    ];
    return Scaffold(
      // Glides to the picked colour (the same calm 260 ms as Share as status).
      body: AnimatedContainer(
        duration: Motion.standard,
        curve: Curves.easeOut,
        decoration: _decoration(cs),
        child: SafeArea(
          child: Column(
            children: [
              // Header
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 6, 0),
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.arrow_back_rounded),
                      color: ink,
                      onPressed: () => Navigator.pop(context),
                    ),
                    Text('Text status',
                        style: TextStyle(
                            color: ink,
                            fontSize: 18,
                            fontWeight: FontWeight.w700)),
                    const Spacer(),
                    IconButton(
                      tooltip: 'Surprise background',
                      icon: const Icon(Icons.auto_awesome_rounded),
                      color: ink,
                      onPressed: () => setState(() {
                        _custom = null;
                        _bg = (_bg + 1 + (_text.text.length % 3)) %
                            _bgs.length;
                      }),
                    ),
                    IconButton(
                      tooltip: 'GIF / Sticker',
                      icon: const Icon(Icons.gif_box_rounded),
                      color: ink,
                      onPressed: _addSticker,
                    ),
                    Builder(
                      builder: (btn) => IconButton(
                        tooltip: _showEmoji ? 'Keyboard' : 'Add emoji',
                        icon: Icon(_showEmoji
                            ? Icons.keyboard_rounded
                            : Icons.emoji_emotions_outlined),
                        color: ink,
                        onPressed: () {
                          final open = toggleComposerEmoji(
                              button: btn,
                              controller: _text,
                              focus: _textFocus,
                              open: _showEmoji);
                          if (open != _showEmoji) {
                            setState(() => _showEmoji = open);
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ),
              // Composer — centred, auto-sizing
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                  child: Center(
                    child: SingleChildScrollView(
                      child: TextField(
                        controller: _text,
                        focusNode: _textFocus,
                        autofocus: true,
                        onTap: () {
                          if (_showEmoji) setState(() => _showEmoji = false);
                        },
                        textAlign: TextAlign.center,
                        maxLines: null,
                        cursorColor: ink,
                        style: TextStyle(
                          color: ink,
                          fontSize: fontSize,
                          fontWeight: FontWeight.w700,
                          height: 1.25,
                          shadows: shadow,
                        ),
                        decoration: InputDecoration(
                          hintText: 'Type a status',
                          hintStyle: TextStyle(
                            color: ink.withValues(alpha: 0.5),
                            fontSize: fontSize,
                            fontWeight: FontWeight.w600,
                          ),
                          border: InputBorder.none,
                          isCollapsed: true,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              // Tappable colour / gradient strip
              // Colour strip + send button side by side, so the button no
              // longer floats over (and hides) the last swatches.
              Padding(
                padding: const EdgeInsets.only(bottom: 10, right: 12),
                child: Row(
                  children: [
                    Expanded(child: _swatchStrip(ink)),
                    const SizedBox(width: 8),
                    FloatingActionButton(
                      onPressed: _posting ? null : _post,
                      child: _posting
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white))
                          : const Icon(Icons.send_rounded),
                    ),
                  ],
                ),
              ),
              // Inline emoji panel (consistent with photo/music composers):
              // the centred text shrinks up and stays visible above it.
              KeyboardSwapPanel(
                open: _showEmoji,
                builder: (h) => inlineEmojiPicker(context, _text, height: h),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _swatchStrip(Color ink) {
    return SizedBox(
      height: 48,
      child: EdgeScrollRow(builder: (_, edgeCtrl) => ListView.separated(controller: edgeCtrl, 
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: _bgs.length + 1,
        separatorBuilder: (_, _) => const SizedBox(width: 10),
        itemBuilder: (_, i) {
          if (i == 0) {
            return StatusPaletteButton(
              ink: ink,
              current: _custom?.first,
              size: _custom != null ? 40 : 32,
              onPicked: (c) => setState(() => _custom = [c]),
            );
          }
          final cs = _bgs[i - 1];
          final selected = _custom == null && i - 1 == _bg;
          return GestureDetector(
            onTap: () => setState(() {
              _bg = i - 1;
              _custom = null;
            }),
            child: AnimatedContainer(
              duration: Motion.quick,
              width: selected ? 40 : 32,
              height: selected ? 40 : 32,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: cs.length >= 2
                    ? LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: cs)
                    : null,
                color: cs.length >= 2 ? null : cs[0],
                border: Border.all(
                  color: selected ? ink : ink.withValues(alpha: 0.35),
                  width: selected ? 3 : 1.5,
                ),
                boxShadow: selected
                    ? [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.25),
                          blurRadius: Depth.sm,
                          offset: const Offset(0, 3),
                        ),
                      ]
                    : null,
              ),
              child: selected
                  ? Icon(Icons.check_rounded, size: 18, color: _inkFor(cs))
                  : null,
            ),
          );
        },
      )),
    );
  }
}


/// Preview a chosen GIF / sticker over a selectable background, then post it as
/// a standalone "sticker" status. Shares [kStatusBgs] with the text composer.
class _StickerComposePage extends StatefulWidget {
  final String gifUrl;
  final VoidCallback onPosted;
  const _StickerComposePage({required this.gifUrl, required this.onPosted});

  @override
  State<_StickerComposePage> createState() => _StickerComposePageState();
}

class _StickerComposePageState extends State<_StickerComposePage> {
  int _bg = 0;
  List<Color>? _custom; // a solid from the Aluta palette
  List<Color> get _cur => _custom ?? kStatusBgs[_bg];
  bool _posting = false;

  String _hex(Color c) => '#${c.toARGB32().toRadixString(16).padLeft(8, '0')}';

  String _bgValue() {
    final cs = _cur;
    return cs.length >= 2 ? '${_hex(cs[0])},${_hex(cs[1])}' : _hex(cs[0]);
  }

  Color _inkFor(List<Color> cs) {
    final l = cs.map((c) => c.computeLuminance()).reduce((a, b) => a + b) /
        cs.length;
    return l > 0.55 ? const Color(0xFF15171C) : Colors.white;
  }

  // Always a gradient (a plain colour = the same colour twice): animating
  // between a plain colour and a gradient fades through transparent, which
  // flashed the dark backdrop whenever you left purple.
  BoxDecoration _decoration(List<Color> cs) => BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: cs.length >= 2 ? cs : [cs[0], cs[0]],
        ),
      );

  Future<void> _post() async {
    setState(() => _posting = true);
    final created = await ApiService().createStory(
      kind: 'sticker',
      musicArtUrl: widget.gifUrl,
      background: _bgValue(),
    );
    if (!mounted) return;
    setState(() => _posting = false);
    if (created == null) {
      showToast(context, 'Could not post sticker', type: ToastType.error);
      return;
    }
    widget.onPosted();
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final cs = _cur;
    final ink = _inkFor(cs);
    return Scaffold(
      // Glides to the picked colour (the same calm 260 ms as Share as status).
      body: AnimatedContainer(
        duration: Motion.standard,
        curve: Curves.easeOut,
        decoration: _decoration(cs),
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 8, 0),
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.arrow_back_rounded),
                      color: ink,
                      onPressed: () => Navigator.pop(context, false),
                    ),
                    Text('Sticker status',
                        style: TextStyle(
                            color: ink,
                            fontSize: 18,
                            fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: SizedBox(
                      width: 280,
                      height: 280,
                      child: Image.network(widget.gifUrl, fit: BoxFit.contain),
                    ),
                  ),
                ),
              ),
              // Colour strip + send button side by side, so the button no
              // longer floats over (and hides) the last swatches.
              Padding(
                padding: const EdgeInsets.only(bottom: 10, right: 12),
                child: Row(
                  children: [
                    Expanded(child: _swatchStrip(ink)),
                    const SizedBox(width: 8),
                    FloatingActionButton(
                      onPressed: _posting ? null : _post,
                      child: _posting
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white))
                          : const Icon(Icons.send_rounded),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _swatchStrip(Color ink) {
    return SizedBox(
      height: 48,
      child: EdgeScrollRow(builder: (_, edgeCtrl) => ListView.separated(controller: edgeCtrl, 
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: kStatusBgs.length + 1,
        separatorBuilder: (_, _) => const SizedBox(width: 10),
        itemBuilder: (_, i) {
          if (i == 0) {
            return StatusPaletteButton(
              ink: ink,
              current: _custom?.first,
              size: _custom != null ? 40 : 32,
              onPicked: (c) => setState(() => _custom = [c]),
            );
          }
          final cs = kStatusBgs[i - 1];
          final selected = _custom == null && i - 1 == _bg;
          return GestureDetector(
            onTap: () => setState(() {
              _bg = i - 1;
              _custom = null;
            }),
            child: AnimatedContainer(
              duration: Motion.quick,
              width: selected ? 40 : 32,
              height: selected ? 40 : 32,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: cs.length >= 2
                    ? LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: cs)
                    : null,
                color: cs.length >= 2 ? null : cs[0],
                border: Border.all(
                  color: selected ? ink : ink.withValues(alpha: 0.35),
                  width: selected ? 3 : 1.5,
                ),
                boxShadow: selected
                    ? [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.25),
                          blurRadius: Depth.sm,
                          offset: const Offset(0, 3),
                        ),
                      ]
                    : null,
              ),
              child: selected
                  ? Icon(Icons.check_rounded, size: 18, color: _inkFor(cs))
                  : null,
            ),
          );
        },
      )),
    );
  }
}
