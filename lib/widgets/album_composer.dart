import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../utils/radii.dart';
import '../utils/readable.dart';
import 'aluta_composer_field.dart';
import 'photo_editor.dart';

/// One photo on its way into an album.
class AlbumItem {
  AlbumItem({required this.bytes, required this.name, required this.mime});

  Uint8List bytes;
  final String name;
  String mime;
  String caption = '';
}

/// What the composer hands back: the photos to send (in order) and HD.
class AlbumComposerResult {
  const AlbumComposerResult(this.items, {this.hd = false});
  final List<AlbumItem> items;
  final bool hd;
}

/// Several photos picked at once, sent as one album — on one screen, in the
/// photo editor's own look: swipe through them, a strip below (tap to jump,
/// hold and drag to change the order, ✕ to leave one out), a caption each,
/// ✏ to draw on the one in view, HD for all, and one "Send N".
class AlbumComposer extends StatefulWidget {
  const AlbumComposer({super.key, required this.items, this.friendName = ''});

  final List<AlbumItem> items;
  final String friendName;

  @override
  State<AlbumComposer> createState() => _AlbumComposerState();
}

class _AlbumComposerState extends State<AlbumComposer> {
  static const double _thumb = 58;
  static const double _gap = 8;

  late final List<AlbumItem> _items = List.of(widget.items);
  final PageController _pages = PageController();
  final ScrollController _strip = ScrollController();
  final TextEditingController _caption = TextEditingController();
  int _at = 0;
  bool _hd = false;
  // A tap in the strip glides the big view across; the pages it passes on
  // the way aren't choices.
  bool _gliding = false;

  @override
  void initState() {
    super.initState();
    _caption.text = _items.first.caption;
  }

  @override
  void dispose() {
    _pages.dispose();
    _strip.dispose();
    _caption.dispose();
    super.dispose();
  }

  void _keep() => _items[_at].caption = _caption.text;

  /// Keep the photo in view centred in the strip.
  void _followInStrip() {
    if (!_strip.hasClients) return;
    final pos = _strip.position;
    final want = (12 + _at * (_thumb + _gap) + _thumb / 2) -
        pos.viewportDimension / 2;
    _strip.animateTo(want.clamp(0.0, pos.maxScrollExtent),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic);
  }

  void _show(int i, {bool fromSwipe = false}) {
    if (i < 0 || i >= _items.length || i == _at) return;
    _keep();
    setState(() => _at = i);
    _caption.text = _items[i].caption;
    if (!fromSwipe && _pages.hasClients) {
      _gliding = true;
      _pages
          .animateToPage(i,
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic)
          .whenComplete(() => _gliding = false);
    }
    _followInStrip();
  }

  void _remove() {
    if (_items.length <= 1) return;
    setState(() {
      _items.removeAt(_at);
      if (_at >= _items.length) _at = _items.length - 1;
    });
    _caption.text = _items[_at].caption;
    if (_pages.hasClients) _pages.jumpToPage(_at);
  }

  void _reorder(int from, int to) {
    _keep();
    final current = _items[_at];
    setState(() {
      if (to > from) to--;
      _items.insert(to, _items.removeAt(from));
      _at = _items.indexOf(current);
    });
    if (_pages.hasClients) _pages.jumpToPage(_at);
  }

  Future<void> _edit() async {
    final item = _items[_at];
    final r = await Navigator.of(context).push<Map<String, dynamic>?>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) =>
            PhotoEditorScreen(imageBytes: item.bytes, editOnly: true),
      ),
    );
    if (r == null || !mounted) return;
    final b = r['bytes'];
    if (b is Uint8List && !identical(b, item.bytes)) {
      setState(() {
        item.bytes = b;
        item.mime = (r['mime'] as String?) ?? item.mime;
      });
    }
  }

  void _send() {
    _keep();
    for (final it in _items) {
      it.caption = it.caption.trim();
    }
    Navigator.of(context).pop(AlbumComposerResult(_items, hd: _hd));
  }

  Widget _stripTile(int i, ColorScheme scheme, double dpr) {
    final on = i == _at;
    final item = _items[i];
    return ReorderableDelayedDragStartListener(
      key: ObjectKey(item),
      index: i,
      child: Padding(
        padding: EdgeInsets.only(right: i == _items.length - 1 ? 0 : _gap),
        child: GestureDetector(
          onTap: () => _show(i),
          child: Semantics(
            button: true,
            selected: on,
            label: 'Photo ${i + 1} of ${_items.length}',
            child: AnimatedScale(
              scale: on ? 1.0 : 0.88,
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutBack,
              child: SizedBox(
                width: _thumb,
                height: _thumb,
                child: Stack(clipBehavior: Clip.none, children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(Radii.md),
                      border: Border.all(
                          color: on ? scheme.primary : Colors.white24,
                          width: on ? 2.5 : 1),
                      boxShadow: on
                          ? [
                              BoxShadow(
                                  color: scheme.primary.withAlpha(110),
                                  blurRadius: 12)
                            ]
                          : null,
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(Radii.md - 2),
                      child: SizedBox.expand(
                        child: Opacity(
                          opacity: on ? 1 : 0.7,
                          child: Image.memory(item.bytes,
                              fit: BoxFit.cover,
                              cacheWidth: (_thumb * dpr).round(),
                              gaplessPlayback: true),
                        ),
                      ),
                    ),
                  ),
                  // Its place in the album.
                  Positioned(
                    left: 4,
                    bottom: 4,
                    child: Container(
                      padding:
                          const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                        color: on ? scheme.primary : Colors.black54,
                        borderRadius: BorderRadius.circular(Radii.xxl),
                      ),
                      child: Text('${i + 1}',
                          style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              color: on
                                  ? readableOn(scheme.primary)
                                  : Colors.white)),
                    ),
                  ),
                  if (on && _items.length > 1)
                    Positioned(
                      top: -7,
                      right: -7,
                      child: Semantics(
                        button: true,
                        label: 'Leave this photo out',
                        child: GestureDetector(
                          onTap: _remove,
                          child: Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              color: const Color(0xFF1C1C1E),
                              shape: BoxShape.circle,
                              border: Border.all(color: scheme.primary),
                            ),
                            child: const Icon(Icons.close_rounded,
                                size: 14, color: Colors.white),
                          ),
                        ),
                      ),
                    ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mq = MediaQuery.of(context);
    final dpr = mq.devicePixelRatio;
    // Decode at screen size, not the photo's full size: swiping stays smooth.
    final viewW = (mq.size.width * dpr).round();
    final n = _items.length;
    return Scaffold(
      backgroundColor: Colors.black,
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        leading: IconButton(
          tooltip: "Cancel — don't send",
          icon: const Icon(Icons.close_rounded),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.friendName.isEmpty
                  ? 'Send as one album'
                  : 'Send to ${widget.friendName}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15),
            ),
            Text('Photo ${_at + 1} of $n · one album',
                style: const TextStyle(fontSize: 11.5, color: Colors.white70)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Draw on this photo',
            icon: const Icon(Icons.brush_rounded),
            onPressed: _edit,
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: PageView.builder(
              controller: _pages,
              itemCount: n,
              onPageChanged: (i) {
                if (!_gliding) _show(i, fromSwipe: true);
              },
              itemBuilder: (_, i) => InteractiveViewer(
                maxScale: 4,
                child: Center(
                  child: Image.memory(_items[i].bytes,
                      key: ObjectKey(_items[i].bytes),
                      fit: BoxFit.contain,
                      cacheWidth: viewW,
                      gaplessPlayback: true),
                ),
              ),
            ),
          ),
          SizedBox(
            height: _thumb + 22,
            child: ReorderableListView.builder(
              scrollController: _strip,
              scrollDirection: Axis.horizontal,
              buildDefaultDragHandles: false,
              padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
              itemCount: n,
              // Same callback as the music queue (onReorderItem is only on
              // very recent channels).
              // ignore: deprecated_member_use
              onReorder: _reorder,
              proxyDecorator: (child, _, _) =>
                  Material(color: Colors.transparent, child: child),
              itemBuilder: (_, i) => _stripTile(i, scheme, dpr),
            ),
          ),
          // The editor's own row: HD, the chat's caption pill, Send.
          Container(
            color: Colors.black,
            padding: EdgeInsets.only(
              left: 12,
              right: 12,
              top: 2,
              bottom: mq.viewInsets.bottom + mq.padding.bottom + 10,
            ),
            child: Row(
              children: [
                Tooltip(
                  message: _hd
                      ? 'HD on — all photos in original quality'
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
                              color: _hd
                                  ? readableOn(scheme.primary)
                                  : Colors.white70),
                          const SizedBox(width: 3),
                          Text('HD',
                              style: TextStyle(
                                  color: _hd
                                      ? readableOn(scheme.primary)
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
                  child: AlutaComposerField(
                    controller: _caption,
                    hint: 'Caption for photo ${_at + 1}…',
                    maxLines: 4,
                    dark: true,
                  ),
                ),
                const SizedBox(width: 8),
                Semantics(
                  button: true,
                  label: 'Send $n photos',
                  child: GestureDetector(
                    onTap: _send,
                    child: Container(
                      height: 48,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      decoration: BoxDecoration(
                        color: scheme.primary,
                        borderRadius: BorderRadius.circular(Radii.xxl),
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Text('$n',
                            style: TextStyle(
                                color: readableOn(scheme.primary),
                                fontWeight: FontWeight.w800,
                                fontSize: 15)),
                        const SizedBox(width: 6),
                        Icon(Icons.send_rounded,
                            size: 20, color: readableOn(scheme.primary)),
                      ]),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
