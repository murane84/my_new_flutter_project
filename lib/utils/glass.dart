import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Frosted glass that's kind to phones.
///
/// Blurring what lies behind a panel is one of the costliest things a phone
/// draws — and it's redrawn on EVERY frame anything behind it moves (a chat
/// scrolling under a floating bar). On computers and the web it stays real
/// glass; on phones the panel gets a near-solid page-coloured base instead,
/// under its own tint, so it still reads as a soft frosted card while the
/// phone draws it once.
class Glass extends StatelessWidget {
  const Glass({super.key, required this.sigma, required this.child});

  final double sigma;
  final Widget child;

  /// Real blur only where it's cheap (computers, web).
  static bool get blurs =>
      kIsWeb ||
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.linux;

  @override
  Widget build(BuildContext context) {
    if (blurs) {
      return BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: child,
      );
    }
    final surface = Theme.of(context).colorScheme.surface;
    return ColoredBox(
      color: surface.withValues(alpha: 0.86),
      child: child,
    );
  }
}
