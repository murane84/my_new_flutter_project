import 'dart:async';

import 'package:flutter/foundation.dart';

/// The Ozily bar's title space, lent for a moment to a short message
/// ("Copied", "Sent 💞"): the bar shows it where the section's title sits,
/// then gives the title back. Home says when its bar can take one
/// ([canShow]); otherwise toasts float as before.
class TitleLend {
  TitleLend._();

  /// The message on show (null: the section's title).
  static final ValueNotifier<String?> text = ValueNotifier<String?>(null);

  /// Asked at the moment a toast is shown: is the bar on screen, with
  /// nothing over it? (Set by Home; null = no bar.)
  static bool Function()? canShow;

  /// Short enough for the title's space.
  static bool fits(String message) =>
      message.length <= 30 && !message.contains('\n');

  /// The note on show is a success ("Sent", "Saved"): it gets a ✓.
  static bool success = false;

  static Timer? _timer;

  static void show(String message,
      {Duration duration = const Duration(milliseconds: 1800),
      bool success = false}) {
    _timer?.cancel();
    TitleLend.success = success;
    text.value = message;
    _timer = Timer(duration, clear);
  }

  static void clear() {
    _timer?.cancel();
    _timer = null;
    text.value = null;
  }
}
