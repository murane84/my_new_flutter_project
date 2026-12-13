import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:visibility_detector/visibility_detector.dart';

/// An animated GIF (a sticker, a GIF wallpaper) that plays for a moment,
/// then rests on its frame. A GIF left looping on screen makes the phone
/// redraw the whole chat around it about 60 times a second, forever.
///
/// It only ever plays while it's on screen: scrolled away (even when the
/// list keeps it built just out of view) it rests at once, and coming back
/// into view it plays again for a moment. [replay] plays it again too.
class CalmGif extends StatefulWidget {
  const CalmGif({
    super.key,
    required this.child,
    this.playFor = const Duration(seconds: 8),
  });

  final Widget child;
  final Duration playFor;

  @override
  State<CalmGif> createState() => CalmGifState();
}

class CalmGifState extends State<CalmGif> {
  // Until the first visibility report it plays (so a GIF already in view
  // starts at once); the report then rests it if it's out of view.
  bool _playing = true;
  bool _visible = true;
  Timer? _rest;
  late final Key _visKey = Key('calm_gif_${identityHashCode(this)}');

  @override
  void initState() {
    super.initState();
    _rest = Timer(widget.playFor, _stop);
  }

  void _stop() {
    _rest?.cancel();
    _rest = null;
    if (mounted && _playing) setState(() => _playing = false);
  }

  void _play() {
    _rest?.cancel();
    _rest = Timer(widget.playFor, _stop);
    if (mounted && !_playing) setState(() => _playing = true);
  }

  /// Play again for a moment.
  void replay() => _play();

  void _onVisibility(VisibilityInfo info) {
    final now = info.visibleFraction > 0.05;
    if (now == _visible) return;
    _visible = now;
    now ? _play() : _stop();
  }

  @override
  void dispose() {
    _rest?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => VisibilityDetector(
        key: _visKey,
        onVisibilityChanged: _onVisibility,
        child: RepaintBoundary(
          // An image under a disabled TickerMode stops on its current frame.
          child: TickerMode(enabled: _playing, child: widget.child),
        ),
      );
}
