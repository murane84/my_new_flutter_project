import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../utils/radii.dart';
import '../utils/readable.dart';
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

/// Several photos picked at once, sent as one album: a big view to swipe
/// through, a strip of thumbnails (tap to jump, ✕ to leave one out), a
/// caption for each photo, ✏ to draw on the one in view, HD for all, and
/// one Send. Like WhatsApp's, so nobody goes through photo after photo.
class AlbumComposer extends StatefulWidget {
  const AlbumComposer({super.key, required this.items, this.friendName = ''});

  final List<AlbumItem> items;
  final String friendName;

  @override
  State<AlbumComposer> createState() => _AlbumComposerState();
}

class _AlbumComposerState extends State<AlbumComposer> {
  late final List<AlbumItem> _items = List.of(widget.items);
  final PageController _pages = PageController();
  final TextEditingController _caption = TextEditingController();
  int _at = 0;
  bool _hd = false;

  @override
  void initState() {
    super.initState();
    _caption.text = _items.first.caption;
  }

  @override
  void dispose() {
    _pages.dispose();
    _caption.dispose();
    super.dispose();
  }

  void _show(int i) {
    if (i < 0 || i >= _items.length) return;
    _items[_at].caption = _caption.text;
    setState(() => _at = i);
    _caption.text = _items[i].caption;
    if (_pages.hasClients && _pages.page?.round() != i) {
      _pages.animateToPage(i,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic);
    }
  }

  void _remove(int i) {
    if (_items.length <= 1) return;
    _items[_at].caption = _caption.text;
    setState(() {
      _items.removeAt(i);
      if (_at >= _items.length) _at = _items.length - 1;
      if (i < _at) _at--;
    });
    _caption.text = _items[_at].caption;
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
    if (b is Uint8List) {
      setState(() {
        item.bytes = b;
        item.mime = (r['mime'] as String?) ?? item.mime;
      });
    }
  }

  void _send() {
    _items[_at].caption = _caption.text.trim();
    for (final it in _items) {
      it.caption = it.caption.trim();
    }
    Navigator.of(context).pop(AlbumComposerResult(_items, hd: _hd));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dpr = MediaQuery.of(context).devicePixelRatio;
    final n = _items.length;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        leading: IconButton(
          tooltip: 'Cancel',
          icon: const Icon(Icons.close_rounded),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          widget.friendName.isEmpty
              ? '$n photos'
              : '$n photos · ${widget.friendName}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        actions: [
          IconButton(
            tooltip: 'Draw on this photo',
            icon: const Icon(Icons.edit_rounded),
            onPressed: _edit,
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilterChip(
              label: const Text('HD'),
              selected: _hd,
              showCheckmark: false,
              onSelected: (v) => setState(() => _hd = v),
              labelStyle: TextStyle(
                  color: _hd ? Colors.black : Colors.white,
                  fontWeight: FontWeight.w800),
              selectedColor: Colors.white,
              backgroundColor: Colors.white.withAlpha(30),
              side: BorderSide(color: Colors.white.withAlpha(90)),
              tooltip: 'Send in full quality',
            ),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: PageView.builder(
                controller: _pages,
                itemCount: n,
                onPageChanged: (i) {
                  if (i != _at) _show(i);
                },
                itemBuilder: (_, i) => InteractiveViewer(
                  maxScale: 4,
                  child: Center(
                    child: Image.memory(_items[i].bytes,
                        fit: BoxFit.contain, gaplessPlayback: true),
                  ),
                ),
              ),
            ),
            // The strip: the one in view outlined; ✕ leaves it out.
            SizedBox(
              height: 74,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                itemCount: n,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (_, i) {
                  final on = i == _at;
                  return GestureDetector(
                    onTap: () => _show(i),
                    child: Stack(clipBehavior: Clip.none, children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        width: 58,
                        height: 58,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(Radii.md),
                          border: Border.all(
                              color: on ? scheme.primary : Colors.transparent,
                              width: 2.5),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(Radii.md - 2),
                          child: Image.memory(_items[i].bytes,
                              fit: BoxFit.cover,
                              cacheWidth: (58 * dpr).round(),
                              gaplessPlayback: true),
                        ),
                      ),
                      if (on && n > 1)
                        Positioned(
                          top: -6,
                          right: -6,
                          child: Semantics(
                            button: true,
                            label: 'Leave this photo out',
                            child: GestureDetector(
                              onTap: () => _remove(i),
                              child: Container(
                                width: 20,
                                height: 20,
                                decoration: const BoxDecoration(
                                    color: Colors.black,
                                    shape: BoxShape.circle),
                                child: const Icon(Icons.close_rounded,
                                    size: 14, color: Colors.white),
                              ),
                            ),
                          ),
                        ),
                    ]),
                  );
                },
              ),
            ),
            // A caption for the photo in view, and Send for all of them.
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 8, 10),
              child: Row(children: [
                Expanded(
                  child: TextField(
                    controller: _caption,
                    minLines: 1,
                    maxLines: 4,
                    style: const TextStyle(color: Colors.white),
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                      hintText: n > 1
                          ? 'Caption for photo ${_at + 1}'
                          : 'Add a caption',
                      hintStyle: TextStyle(color: Colors.white.withAlpha(130)),
                      filled: true,
                      fillColor: Colors.white.withAlpha(22),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(Radii.xl),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Semantics(
                  button: true,
                  label: 'Send $n photos',
                  child: Material(
                    color: scheme.primary,
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: _send,
                      child: SizedBox(
                        width: 50,
                        height: 50,
                        child: Icon(Icons.send_rounded,
                            color: readableOn(scheme.primary)),
                      ),
                    ),
                  ),
                ),
              ]),
            ),
          ],
        ),
      ),
    );
  }
}
