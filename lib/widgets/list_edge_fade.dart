import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// A soft fade at the edge of a scrolling list — on computers only.
///
/// A mask over a whole list draws the list into an extra full-size layer on
/// every frame it moves. A computer doesn't feel it; a phone stutters while
/// scrolling. So phones show the list as it is (a plain edge).
class ListEdgeFade extends StatelessWidget {
  const ListEdgeFade(
      {super.key, required this.shaderCallback, required this.child});

  final ShaderCallback shaderCallback;
  final Widget child;

  static bool get _phone =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  @override
  Widget build(BuildContext context) {
    if (_phone) return child;
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: shaderCallback,
      child: child,
    );
  }
}
