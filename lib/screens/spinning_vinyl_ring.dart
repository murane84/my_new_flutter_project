import 'package:flutter/material.dart';

import '../widgets/spin_clock.dart';

/// A slowly rotating coral "record edge" ring drawn around [child] while a
/// friend is playing music — the Concept 05 vinyl signal, but tasteful: only the
/// ring turns, the avatar/face stays still. Sizes itself to [child] plus [ring]
/// px on each side, so it drops in wherever an avatar goes.
class SpinningVinylRing extends StatelessWidget {
  final Widget child;
  final double ring;
  final Color color;

  const SpinningVinylRing({
    super.key,
    required this.child,
    this.ring = 3,
    this.color = const Color(0xFFFF5A5F),
  });

  @override
  Widget build(BuildContext context) {
    final c = color;
    return Stack(
      alignment: Alignment.center,
      children: [
        // Rotating sweep-gradient disc; the avatar on top covers the centre so
        // only a thin annulus (the "record edge") shows and spins. On the one
        // shared, gentle clock (widgets/spin_clock.dart): a list of friends
        // listening no longer runs one full-rate animation each.
        Positioned.fill(
          child: ClockSpin(
            period: const Duration(seconds: 6),
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: SweepGradient(
                  colors: [
                    c,
                    c.withValues(alpha: 0.0),
                    c.withValues(alpha: 0.55),
                    c,
                  ],
                  stops: const [0.0, 0.4, 0.75, 1.0],
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.all(ring),
          child: child,
        ),
      ],
    );
  }
}
