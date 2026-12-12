import 'dart:async';

import 'package:flutter/material.dart';

/// Pull to refresh: the familiar round spinner, in the theme's accent, so it
/// feels like every other app. It shows while the refresh works, but never
/// longer than a few seconds: on a slow network the rest finishes quietly in
/// the background instead of leaving a spinner hanging over the list.
class OzilyRefresh extends StatelessWidget {
  const OzilyRefresh({super.key, required this.onRefresh, required this.child});

  final Future<void> Function() onRefresh;
  final Widget child;

  static const _longest = Duration(seconds: 6);

  Future<void> _run() async {
    final Future<void> work;
    try {
      work = onRefresh();
    } catch (_) {
      return;
    }
    await Future.any<void>([
      work.then((_) {}, onError: (_) {}),
      Future<void>.delayed(_longest),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return RefreshIndicator(
      onRefresh: _run,
      color: scheme.primary,
      backgroundColor: scheme.surfaceContainerHigh,
      strokeWidth: 2.6,
      displacement: 36,
      child: child,
    );
  }
}
