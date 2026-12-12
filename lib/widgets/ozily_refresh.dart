import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'ozily_wordmark.dart';

/// Pull to refresh, Ozily's way: instead of the spinner, a small card at the
/// top where the red drop writes "Ozily" while the list refreshes. Pulling
/// shows the name faintly; letting go starts the writing.
class OzilyRefresh extends StatefulWidget {
  const OzilyRefresh({super.key, required this.onRefresh, required this.child});

  final Future<void> Function() onRefresh;
  final Widget child;

  @override
  State<OzilyRefresh> createState() => _OzilyRefreshState();
}

class _OzilyRefreshState extends State<OzilyRefresh>
    with SingleTickerProviderStateMixin {
  late final AnimationController _write = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1400));
  RefreshIndicatorStatus? _status;

  @override
  void dispose() {
    _write.dispose();
    super.dispose();
  }

  void _onStatus(RefreshIndicatorStatus? s) {
    if (!mounted) return;
    // A status can change while the list is laying out: redraw after it.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _onStatus(s));
      return;
    }
    setState(() => _status = s);
    if (s == RefreshIndicatorStatus.refresh) {
      final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
      if (still) {
        _write.value = 1;
      } else {
        _write.repeat();
      }
    } else if (s == null ||
        s == RefreshIndicatorStatus.done ||
        s == RefreshIndicatorStatus.canceled) {
      _write.stop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final s = _status;
    final showing = s == RefreshIndicatorStatus.drag ||
        s == RefreshIndicatorStatus.armed ||
        s == RefreshIndicatorStatus.snap ||
        s == RefreshIndicatorStatus.refresh;
    final writing = s == RefreshIndicatorStatus.refresh ||
        s == RefreshIndicatorStatus.snap;
    return Stack(children: [
      RefreshIndicator.noSpinner(
        onRefresh: widget.onRefresh,
        onStatusChange: _onStatus,
        child: widget.child,
      ),
      Positioned(
        top: 10,
        left: 0,
        right: 0,
        child: IgnorePointer(
          child: Center(
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 180),
              opacity: !showing
                  ? 0
                  : s == RefreshIndicatorStatus.drag
                      ? 0.45
                      : 1,
              child: AnimatedScale(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutBack,
                scale: showing ? 1 : 0.85,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(
                    color: scheme.surface,
                    borderRadius: BorderRadius.circular(999),
                    boxShadow: [
                      BoxShadow(
                          color: Colors.black.withValues(alpha: 0.16),
                          blurRadius: 10,
                          offset: const Offset(0, 3)),
                    ],
                  ),
                  child: writing
                      ? AnimatedBuilder(
                          animation: _write,
                          builder: (_, _) => _Writing(t: _write.value),
                        )
                      : const OzilyWordmark(fontSize: 16),
                ),
              ),
            ),
          ),
        ),
      ),
    ]);
  }
}

/// The name revealed left to right behind a red drop, held a moment, then
/// written again.
class _Writing extends StatelessWidget {
  const _Writing({required this.t});

  final double t;

  @override
  Widget build(BuildContext context) {
    // 0–0.75 writes, the rest holds the whole name.
    final w = Curves.easeInOut.transform((t / 0.75).clamp(0.0, 1.0));
    const name = OzilyWordmark(fontSize: 16);
    return Stack(clipBehavior: Clip.none, children: [
      const Opacity(opacity: 0, child: name), // takes the name's size
      Positioned.fill(
        child: ClipRect(
          child: Align(
            alignment: Alignment.centerLeft,
            widthFactor: w,
            child: name,
          ),
        ),
      ),
      if (w < 1)
        Positioned.fill(
          child: Align(
            alignment: Alignment(-1 + 2 * w, 0.25),
            child: Container(
              width: 6,
              height: 6,
              decoration: const BoxDecoration(
                  color: Color(0xFFF50B0A), shape: BoxShape.circle),
            ),
          ),
        ),
    ]);
  }
}
