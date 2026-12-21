import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../utils/radii.dart';
import '../utils/net_image.dart' show kMaxDecode;
import '../utils/readable.dart';
import 'aluta_composer_field.dart';
import 'edge_scroll_row.dart';
import 'genie_menu.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Image preview + lightweight annotation editor.
//
// Shown before an image is sent so the user can draw freehand, highlight,
// circle, draw a focus box, draw an arrow, drop emoji stickers, add text, and a
// caption. All marks are stored in FRACTIONAL (0..1) canvas coordinates so they
// stay aligned when the editor is captured at high resolution. On send, if any
// edit exists the annotated image is flattened via a Canvas onto the ORIGINAL
// full-resolution bytes → PNG; otherwise the original bytes are sent untouched.
// Returns a map {caption, bytes, mime, hd} (or null if cancelled).
// One editor for the whole app: chat photos (with caption + send) and status
// photos ([editOnly]: just the marks, then Done — the status page keeps its
// own caption and song).
// ─────────────────────────────────────────────────────────────────────────────
enum _EditTool { move, pen, highlight, circle, box, arrow }

enum _ShapeKind { oval, box, arrow }

class _PenStroke {
  _PenStroke(this.color, this.width);
  final Color color;
  final double width;
  final List<Offset> points = []; // fractional (0..1)
}

class _ShapeMark {
  _ShapeMark(this.color, this.width, this.kind, this.start, this.end);
  final Color color;
  final double width;
  final _ShapeKind kind;
  Offset start; // fractional
  Offset end; // fractional
}

/// A draggable sticker: either an emoji (color == null) or a text label
/// (color != null → drawn in that colour).
class _EmojiMark {
  _EmojiMark(this.emoji, this.pos, this.size, {this.color});
  final String emoji;
  Offset pos; // fractional centre (0..1)
  double size; // logical font size
  Color? color; // a text label can be recoloured after it's placed
  bool get isText => color != null;
}

/// Draw a line from [a] to [b] with an arrowhead at [b]. Uses only Offset
/// arithmetic (no dart:math) so it needs no extra import.
void _drawArrow(
    Canvas c, Offset a, Offset b, Paint p, double headLen, double headW) {
  c.drawLine(a, b, p);
  final dir = b - a;
  final dist = dir.distance;
  if (dist == 0) return;
  final norm = dir / dist;
  final perp = Offset(-norm.dy, norm.dx);
  final base = b - norm * headLen;
  c.drawLine(b, base + perp * headW, p);
  c.drawLine(b, base - perp * headW, p);
}

class PhotoEditorScreen extends StatefulWidget {
  const PhotoEditorScreen({
    super.key,
    required this.imageBytes,
    this.friendName = '',
    this.index = 0,
    this.total = 0,
    this.onDone,
    this.editOnly = false,
  });
  // Status photos: draw / text / shapes, then Done → {bytes, mime}. No
  // caption, HD or send here (the status page has its own).
  final bool editOnly;
  final Uint8List imageBytes;
  // Shown inside the chat pane (wide screens) instead of as a page: how it
  // closes (null = cancelled). Without it, it pops its route.
  final void Function(Map<String, dynamic>? result)? onDone;
  final String friendName;
  // When sending a batch from the gallery, which photo this is (1-based) and
  // how many in total — shown as "Photo i of N". 0/0 = a single photo.
  final int index;
  final int total;

  @override
  State<PhotoEditorScreen> createState() => _PhotoEditorScreenState();
}

class _PhotoEditorScreenState extends State<PhotoEditorScreen> {
  final GlobalKey _boundaryKey = GlobalKey();
  final TextEditingController _captionCtrl = TextEditingController();
  bool _hd = false;
  double _canvasW = 1;

  final List<_PenStroke> _strokes = [];
  final List<_ShapeMark> _shapes = [];
  final List<_EmojiMark> _emojis = [];
  final List<String> _history = []; // chronological undo stack

  _EditTool _tool = _EditTool.move;
  Color _color = const Color(0xFFFF3B30);
  double _strokeWidth = 3;
  double _aspect = 1;
  bool _busy = false;
  bool _showEmojiTray = false;
  _ShapeMark? _drafting;
  // The text label last added / touched — a colour picked in Move recolours it.
  _EmojiMark? _picked;

  static const List<Color> _palette = [
    Color(0xFFFF3B30), // red
    Color(0xFFFFCC00), // yellow
    Color(0xFF34C759), // green
    Color(0xFF0A84FF), // blue
    Color(0xFFFFFFFF), // white
    Color(0xFF1C1C1E), // near-black
  ];
  static const List<String> _emojiTray = [
    '😀', '😂', '😍', '😎', '🥳', '👍', '🙏', '🔥', '❤️', '⭐',
    '✅', '❌', '❗', '➡️', '⬅️', '⬆️', '⬇️', '⚡', '💯', '🎯',
  ];

  bool get _isPenLike =>
      _tool == _EditTool.pen || _tool == _EditTool.highlight;
  bool get _isShapeTool =>
      _tool == _EditTool.circle ||
      _tool == _EditTool.box ||
      _tool == _EditTool.arrow;

  _ShapeKind _shapeKindForTool() {
    switch (_tool) {
      case _EditTool.circle:
        return _ShapeKind.oval;
      case _EditTool.arrow:
        return _ShapeKind.arrow;
      default:
        return _ShapeKind.box;
    }
  }

  @override
  void initState() {
    super.initState();
    ui.decodeImageFromList(widget.imageBytes, (img) {
      if (!mounted) return;
      setState(() => _aspect = img.width / img.height);
    });
  }

  @override
  void dispose() {
    _captionCtrl.dispose();
    super.dispose();
  }

  void _addEmoji(String e) {
    setState(() {
      _emojis.add(_EmojiMark(e, const Offset(0.5, 0.5), 44));
      _history.add('emoji');
      _showEmojiTray = false;
    });
  }

  void _addText(String t) {
    final txt = t.trim();
    if (txt.isEmpty) return;
    setState(() {
      final mark = _EmojiMark(txt, const Offset(0.5, 0.5), 30, color: _color);
      _emojis.add(mark);
      _history.add('emoji');
      // Ready to drag or recolour straight away.
      _picked = mark;
      _tool = _EditTool.move;
    });
  }

  Future<void> _promptText() async {
    final scheme = Theme.of(context).colorScheme;
    final ctrl = TextEditingController();
    final res = await showDialog<String>(
      context: context,
      builder: (dctx) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C1E),
        title: const Text('Add text', style: TextStyle(color: Colors.white)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 3,
          minLines: 1,
          style: const TextStyle(color: Colors.white),
          cursorColor: scheme.primary,
          decoration: const InputDecoration(
            hintText: 'Type here…',
            hintStyle: TextStyle(color: Colors.white54),
          ),
          onSubmitted: (v) => Navigator.pop(dctx, v),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dctx),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(dctx, ctrl.text),
              child: const Text('Add')),
        ],
      ),
    );
    // (Not disposed: the dialog's field is still on screen while it fades out.)
    if (res != null) _addText(res);
  }

  void _clearAll() {
    _strokes.clear();
    _shapes.clear();
    _emojis.clear();
    _history.clear();
    _drafting = null;
    _picked = null;
  }

  void _undo() {
    if (_history.isEmpty) return;
    setState(() {
      final last = _history.removeLast();
      if (last == 'pen' && _strokes.isNotEmpty) {
        _strokes.removeLast();
      } else if (last == 'shape' && _shapes.isNotEmpty) {
        _shapes.removeLast();
      } else if (last == 'emoji' && _emojis.isNotEmpty) {
        final gone = _emojis.removeLast();
        if (identical(gone, _picked)) _picked = null;
      }
    });
  }

  bool get _hasEdits =>
      _strokes.isNotEmpty || _shapes.isNotEmpty || _emojis.isNotEmpty;

  // An animated GIF: drawing on it flattens it to a still (said so on screen).
  late final bool _isGif = widget.imageBytes.length > 3 &&
      widget.imageBytes[0] == 0x47 &&
      widget.imageBytes[1] == 0x49 &&
      widget.imageBytes[2] == 0x46;

  bool get _inBatch => widget.total > 1;

  Future<void> _send() async {
    setState(() => _busy = true);
    Uint8List outBytes = widget.imageBytes;
    // Unedited: the caller keeps the photo's own type (a GIF stays a GIF).
    String? mime;
    if (_hasEdits) {
      final rendered = await _renderAnnotated();
      if (rendered != null) {
        outBytes = rendered;
        mime = 'image/png';
      }
    }
    if (!mounted) return;
    _finish(<String, dynamic>{
      'caption': _captionCtrl.text,
      'bytes': outBytes,
      'mime': mime,
      'hd': _hd,
    });
  }

  /// Close with [result] (null = cancelled): its route, or the chat pane.
  void _finish(Map<String, dynamic>? result) {
    final done = widget.onDone;
    if (done != null) {
      done(result);
    } else {
      Navigator.of(context).pop(result);
    }
  }

  /// A colour picked: what draws next uses it. In Move it recolours the
  /// text label in hand; with none, it starts drawing (a colour with nothing
  /// to colour looked like it did nothing).
  void _pickColor(Color col) {
    setState(() {
      _color = col;
      if (_tool != _EditTool.move) return;
      final t = _picked;
      if (t != null && t.isText && _emojis.contains(t)) {
        t.color = col;
      } else {
        _tool = _EditTool.pen;
      }
    });
  }

  /// Flatten the annotations onto the ORIGINAL full-resolution image.
  Future<Uint8List?> _renderAnnotated() async {
    try {
      final codec = await ui.instantiateImageCodec(widget.imageBytes);
      final frame = await codec.getNextFrame();
      final ui.Image src = frame.image;
      final w = src.width.toDouble();
      final h = src.height.toDouble();
      final scale = _canvasW > 0 ? w / _canvasW : 1.0;

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, w, h));
      canvas.drawImageRect(
        src,
        Rect.fromLTWH(0, 0, w, h),
        Rect.fromLTWH(0, 0, w, h),
        Paint(),
      );

      for (final st in _strokes) {
        if (st.points.isEmpty) continue;
        final paint = Paint()
          ..color = st.color
          ..style = PaintingStyle.stroke
          ..strokeWidth = st.width * scale
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round;
        final path = Path();
        for (var i = 0; i < st.points.length; i++) {
          final o = Offset(st.points[i].dx * w, st.points[i].dy * h);
          if (i == 0) {
            path.moveTo(o.dx, o.dy);
          } else {
            path.lineTo(o.dx, o.dy);
          }
        }
        canvas.drawPath(path, paint);
      }

      void drawShape(_ShapeMark sh) {
        final paint = Paint()
          ..color = sh.color
          ..style = PaintingStyle.stroke
          ..strokeWidth = sh.width * scale
          ..strokeCap = StrokeCap.round;
        final a = Offset(sh.start.dx * w, sh.start.dy * h);
        final b = Offset(sh.end.dx * w, sh.end.dy * h);
        switch (sh.kind) {
          case _ShapeKind.oval:
            canvas.drawOval(Rect.fromPoints(a, b), paint);
            break;
          case _ShapeKind.box:
            canvas.drawRRect(
                RRect.fromRectAndRadius(
                    Rect.fromPoints(a, b), Radius.circular(8 * scale)),
                paint);
            break;
          case _ShapeKind.arrow:
            _drawArrow(canvas, a, b, paint, 22 * scale, 12 * scale);
            break;
        }
      }

      for (final sh in _shapes) {
        drawShape(sh);
      }

      for (final em in _emojis) {
        final tp = TextPainter(
          text: TextSpan(
              text: em.emoji,
              // Same weight as on screen — what you see is what's sent.
              style: TextStyle(
                  fontSize: em.size * scale,
                  color: em.color,
                  fontWeight: em.isText ? FontWeight.w700 : null)),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas,
            Offset(em.pos.dx * w - tp.width / 2, em.pos.dy * h - tp.height / 2));
      }

      final picture = recorder.endRecording();
      final outImg = await picture.toImage(w.toInt(), h.toInt());
      final bd = await outImg.toByteData(format: ui.ImageByteFormat.png);
      return bd?.buffer.asUint8List();
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: Colors.black,
      // The caption bar already offsets itself by viewInsets.bottom to sit just
      // above the keyboard, so DON'T also let the Scaffold resize for the
      // keyboard — otherwise the keyboard height is counted twice, leaving a
      // huge blank gap and shrinking the photo to a thumbnail.
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          // In a batch, ✕ stops the rest (Skip moves on to the next one).
          tooltip: _inBatch ? "Stop — don't send the rest" : 'Cancel',
          icon: const Icon(Icons.close_rounded),
          onPressed: () => _finish(null),
        ),
        title: widget.editOnly
            ? const Text('Edit photo', style: TextStyle(fontSize: 16))
            : widget.total > 1
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Send to ${widget.friendName}',
                      style: const TextStyle(fontSize: 15)),
                  Text('Photo ${widget.index} of ${widget.total}',
                      style: const TextStyle(
                          fontSize: 11.5, color: Colors.white70)),
                ],
              )
            : Text('Send to ${widget.friendName}',
                style: const TextStyle(fontSize: 16)),
        actions: [
          if (_inBatch)
            TextButton(
              onPressed: _busy ? null : () => _finish({'skip': true}),
              child: const Text('Skip',
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.w700)),
            ),
          IconButton(
            tooltip: 'Undo',
            onPressed: _history.isEmpty ? null : _undo,
            icon: Icon(Icons.undo_rounded,
                color: _history.isEmpty ? Colors.white30 : Colors.white),
          ),
        ],
      ),
      body: Column(
        children: [
          // ── Canvas ──────────────────────────────────────────────────────
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: AspectRatio(
                  aspectRatio: _aspect,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(Radii.xl),
                    child: RepaintBoundary(
                      key: _boundaryKey,
                      child: LayoutBuilder(builder: (ctx, c) {
                        final w = c.maxWidth, h = c.maxHeight;
                        _canvasW = w;
                        Offset frac(Offset local) => Offset(
                            (local.dx / w).clamp(0.0, 1.0),
                            (local.dy / h).clamp(0.0, 1.0));
                        final drawing = _tool != _EditTool.move;
                        return Stack(
                          children: [
                            Positioned.fill(
                              // Shown at screen size; the edit itself still
                              // works on the full photo.
                              child: Image.memory(widget.imageBytes,
                                  fit: BoxFit.fill, cacheWidth: kMaxDecode),
                            ),
                            // Drawing layer.
                            Positioned.fill(
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onPanStart: !drawing
                                    ? null
                                    : (d) {
                                        final f = frac(d.localPosition);
                                        setState(() {
                                          if (_isPenLike) {
                                            final hi = _tool ==
                                                _EditTool.highlight;
                                            final st = _PenStroke(
                                                hi
                                                    ? _color.withAlpha(110)
                                                    : _color,
                                                hi
                                                    ? _strokeWidth * 3.5
                                                    : _strokeWidth);
                                            st.points.add(f);
                                            _strokes.add(st);
                                            _history.add('pen');
                                          } else {
                                            _drafting = _ShapeMark(
                                                _color,
                                                _strokeWidth,
                                                _shapeKindForTool(),
                                                f,
                                                f);
                                          }
                                        });
                                      },
                                onPanUpdate: !drawing
                                    ? null
                                    : (d) {
                                        final f = frac(d.localPosition);
                                        setState(() {
                                          if (_isPenLike &&
                                              _strokes.isNotEmpty) {
                                            _strokes.last.points.add(f);
                                          } else if (_drafting != null) {
                                            _drafting!.end = f;
                                          }
                                        });
                                      },
                                onPanEnd: !drawing
                                    ? null
                                    : (_) {
                                        setState(() {
                                          if (_drafting != null) {
                                            _shapes.add(_drafting!);
                                            _history.add('shape');
                                            _drafting = null;
                                          }
                                        });
                                      },
                                child: CustomPaint(
                                  painter: _AnnotationPainter(
                                      _strokes, _shapes, _drafting),
                                ),
                              ),
                            ),
                            // Emoji / text stickers (draggable).
                            // Centred on pos — exactly as they're drawn into
                            // the sent image (a wide text label used to sit
                            // off to the right of where it landed).
                            ..._emojis.map((em) => Positioned(
                                  left: em.pos.dx * w,
                                  top: em.pos.dy * h,
                                  child: FractionalTranslation(
                                  translation: const Offset(-0.5, -0.5),
                                  child: GestureDetector(
                                    onTap: em.isText
                                        ? () => setState(() {
                                              _picked = em;
                                              _tool = _EditTool.move;
                                            })
                                        : null,
                                    onPanStart: em.isText
                                        ? (_) => setState(() => _picked = em)
                                        : null,
                                    onPanUpdate: (d) {
                                      setState(() {
                                        em.pos += Offset(
                                            d.delta.dx / w, d.delta.dy / h);
                                        em.pos = Offset(
                                            em.pos.dx.clamp(0.0, 1.0),
                                            em.pos.dy.clamp(0.0, 1.0));
                                      });
                                    },
                                    // The text in hand wears a thin frame
                                    // (screen only — never in the photo).
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        border: Border.all(
                                            color: identical(em, _picked) &&
                                                    _tool == _EditTool.move
                                                ? Colors.white70
                                                : Colors.transparent),
                                        borderRadius:
                                            BorderRadius.circular(6),
                                      ),
                                      child: Text(em.emoji,
                                          style: TextStyle(
                                              fontSize: em.size,
                                              color: em.color,
                                              fontWeight: em.isText
                                                  ? FontWeight.w700
                                                  : null)),
                                    ),
                                  ),
                                ))),
                          ],
                        );
                      }),
                    ),
                  ),
                ),
              ),
            ),
          ),
          // ── Emoji tray (toggled) ────────────────────────────────────────
          if (_showEmojiTray)
            Container(
              height: 52,
              color: Colors.black,
              child: EdgeScrollRow(builder: (_, edgeCtrl) => ListView.separated(controller: edgeCtrl, 
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                itemCount: _emojiTray.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (_, i) => GestureDetector(
                  onTap: () => _addEmoji(_emojiTray[i]),
                  child: Center(
                    child: Text(_emojiTray[i],
                        style: const TextStyle(fontSize: 26)),
                  ),
                ),
              )),
            ),
          // ── Tool + colour bar ───────────────────────────────────────────
          Container(
            color: Colors.black,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            child: Row(
              children: [
                _toolBtn(Icons.pan_tool_alt_rounded, _EditTool.move, 'Move'),
                _toolBtn(Icons.edit_rounded, _EditTool.pen, 'Draw'),
                _toolBtn(Icons.brush_rounded, _EditTool.highlight,
                    'Highlighter'),
                IconButton(
                  tooltip: 'Emoji',
                  onPressed: () =>
                      setState(() => _showEmojiTray = !_showEmojiTray),
                  icon: Icon(Icons.emoji_emotions_rounded,
                      color:
                          _showEmojiTray ? scheme.primary : Colors.white70),
                ),
                _moreMenu(scheme),
                const Spacer(),
                for (final col in _palette)
                  Tooltip(
                    message: _tool == _EditTool.move &&
                            _picked != null &&
                            _emojis.contains(_picked)
                        ? 'Colour this text'
                        : 'Draw in this colour',
                    child: GestureDetector(
                      onTap: () => _pickColor(col),
                      // The chosen one stands out: bigger, with a ring that
                      // shows on every swatch (the accent on a white one).
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        width: _color == col ? 28 : 22,
                        height: _color == col ? 28 : 22,
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        decoration: BoxDecoration(
                          color: col,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: _color == col
                                ? (col.computeLuminance() > 0.7
                                    ? scheme.primary
                                    : Colors.white)
                                : Colors.white24,
                            width: _color == col ? 3 : 1,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (_isGif && _hasEdits)
            Container(
              color: Colors.black,
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 4),
              child: const Text(
                  'Drawing on a GIF sends it as a still photo · undo to keep it moving',
                  style: TextStyle(color: Colors.white60, fontSize: 11.5)),
            ),
          // ── Caption + send (or Done, for a status photo) ───────────────
          if (widget.editOnly)
            Container(
              color: Colors.black,
              padding: EdgeInsets.fromLTRB(
                  12, 6, 12, MediaQuery.of(context).padding.bottom + 10),
              child: Align(
                alignment: Alignment.centerRight,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                      backgroundColor: scheme.primary,
                      foregroundColor: readableOn(scheme.primary)),
                  onPressed: _busy ? null : _send,
                  icon: _busy
                      ? SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: readableOn(scheme.primary)))
                      : const Icon(Icons.check_rounded),
                  label: const Text('Done'),
                ),
              ),
            )
          else
          Container(
            color: Colors.black,
            padding: EdgeInsets.only(
              left: 12,
              right: 12,
              top: 6,
              bottom: MediaQuery.of(context).viewInsets.bottom +
                  MediaQuery.of(context).padding.bottom +
                  10,
            ),
            child: Row(
              children: [
                Tooltip(
                  message: _hd
                      ? 'HD on — sending original quality'
                      : 'Send compressed · tap for HD (original)',
                  child: GestureDetector(
                    onTap: () => setState(() => _hd = !_hd),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 12),
                      decoration: BoxDecoration(
                        color: _hd ? scheme.primary : Colors.white10,
                        borderRadius: BorderRadius.circular(Radii.xxl),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.hd_rounded,
                              size: 16,
                              color:
                                  _hd ? scheme.onPrimary : Colors.white70),
                          const SizedBox(width: 3),
                          Text('HD',
                              style: TextStyle(
                                  color: _hd
                                      ? scheme.onPrimary
                                      : Colors.white70,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12)),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  // Same pill (and keystroke ticks) as the chat composer.
                  child: AlutaComposerField(
                    controller: _captionCtrl,
                    hint: 'Add a caption…',
                    maxLines: 4,
                    dark: true,
                    onSubmit: _busy ? null : _send,
                  ),
                ),
                const SizedBox(width: 8),
                GestureDetector(
                  onTap: _busy ? null : _send,
                  child: Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: scheme.primary,
                      shape: BoxShape.circle,
                    ),
                    child: _busy
                        ? Padding(
                            padding: EdgeInsets.all(13),
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: readableOn(scheme.primary)),
                          )
                        : Icon(Icons.send_rounded, color: readableOn(scheme.primary)),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _toolBtn(IconData icon, _EditTool tool, String tip) {
    final selected = _tool == tool;
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: tip,
      onPressed: () => setState(() => _tool = tool),
      icon: Icon(icon, color: selected ? scheme.primary : Colors.white70),
    );
  }

  Widget _moreMenu(ColorScheme scheme) {
    return GeniePopupMenuButton<String>(
      tooltip: 'More tools',
      color: const Color(0xFF1C1C1E),
      icon: Icon(Icons.more_vert_rounded,
          color: _isShapeTool ? scheme.primary : Colors.white70),
      onSelected: (v) {
        switch (v) {
          case 'circle':
            setState(() => _tool = _EditTool.circle);
            break;
          case 'box':
            setState(() => _tool = _EditTool.box);
            break;
          case 'arrow':
            setState(() => _tool = _EditTool.arrow);
            break;
          case 'text':
            _promptText();
            break;
          case 'thin':
            setState(() => _strokeWidth = 3);
            break;
          case 'medium':
            setState(() => _strokeWidth = 6);
            break;
          case 'thick':
            setState(() => _strokeWidth = 10);
            break;
          case 'clear':
            setState(_clearAll);
            break;
        }
      },
      itemBuilder: (ctx) => [
        _moreItem('circle', Icons.circle_outlined, 'Circle',
            _tool == _EditTool.circle),
        _moreItem('box', Icons.crop_square_rounded, 'Focus box',
            _tool == _EditTool.box),
        _moreItem('arrow', Icons.north_east_rounded, 'Arrow',
            _tool == _EditTool.arrow),
        _moreItem('text', Icons.title_rounded, 'Add text', false),
        const PopupMenuDivider(),
        _moreItem('thin', Icons.remove_rounded, 'Thin line', _strokeWidth == 3),
        _moreItem('medium', Icons.remove_rounded, 'Medium line',
            _strokeWidth == 6),
        _moreItem(
            'thick', Icons.remove_rounded, 'Thick line', _strokeWidth == 10),
        const PopupMenuDivider(),
        _moreItem('clear', Icons.delete_sweep_rounded, 'Clear all', false),
      ],
    );
  }

  PopupMenuItem<String> _moreItem(
      String value, IconData icon, String label, bool active) {
    const accent = Color(0xFFFF3B30);
    return PopupMenuItem<String>(
      value: value,
      height: 42,
      child: Row(
        children: [
          Icon(icon, size: 20, color: active ? accent : Colors.white70),
          const SizedBox(width: 12),
          Text(label,
              style:
                  TextStyle(color: active ? Colors.white : Colors.white70)),
          if (active) ...[
            const Spacer(),
            const Icon(Icons.check_rounded, size: 16, color: accent),
          ],
        ],
      ),
    );
  }
}

class _AnnotationPainter extends CustomPainter {
  _AnnotationPainter(this.strokes, this.shapes, this.draft);
  final List<_PenStroke> strokes;
  final List<_ShapeMark> shapes;
  final _ShapeMark? draft;

  @override
  void paint(Canvas canvas, Size size) {
    for (final st in strokes) {
      if (st.points.isEmpty) continue;
      final paint = Paint()
        ..color = st.color
        ..strokeWidth = st.width
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      final path = Path();
      for (var i = 0; i < st.points.length; i++) {
        final o = Offset(
            st.points[i].dx * size.width, st.points[i].dy * size.height);
        if (i == 0) {
          path.moveTo(o.dx, o.dy);
        } else {
          path.lineTo(o.dx, o.dy);
        }
      }
      canvas.drawPath(path, paint);
    }
    void drawShape(_ShapeMark sh) {
      final paint = Paint()
        ..color = sh.color
        ..strokeWidth = sh.width
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;
      final a = Offset(sh.start.dx * size.width, sh.start.dy * size.height);
      final b = Offset(sh.end.dx * size.width, sh.end.dy * size.height);
      switch (sh.kind) {
        case _ShapeKind.oval:
          canvas.drawOval(Rect.fromPoints(a, b), paint);
          break;
        case _ShapeKind.box:
          canvas.drawRRect(
              RRect.fromRectAndRadius(
                  Rect.fromPoints(a, b), const Radius.circular(Radii.sm)),
              paint);
          break;
        case _ShapeKind.arrow:
          _drawArrow(canvas, a, b, paint, 22, 12);
          break;
      }
    }

    for (final sh in shapes) {
      drawShape(sh);
    }
    if (draft != null) drawShape(draft!);
  }

  @override
  bool shouldRepaint(covariant _AnnotationPainter old) => true;
}
