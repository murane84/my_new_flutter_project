import 'dart:async';

import 'package:flutter/widgets.dart';

/// An animated GIF (a sticker) that plays for a moment, then rests on its
/// frame. A GIF left looping on screen makes the phone redraw the whole chat
/// around it about 60 times a second, forever. It plays again when it comes
/// back on screen (the list builds it anew) or when tapped ([replay]).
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
  bool _playing = true;
  Timer? _rest;

  @override
  void initState() {
    super.initState();
    _rest = Timer(widget.playFor, _stop);
  }

  void _stop() {
    if (mounted) setState(() => _playing = false);
  }

  /// Play again for a moment.
  void replay() {
    _rest?.cancel();
    setState(() => _playing = true);
    _rest = Timer(widget.playFor, _stop);
  }

  @override
  void dispose() {
    _rest?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        // An image under a disabled TickerMode stops on its current frame.
        child: TickerMode(enabled: _playing, child: widget.child),
      );
}
