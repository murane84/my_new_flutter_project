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

  /// The note on show is how a running task ended ("✓ 120 songs ready"):
  /// it changes in place where the task's line stood.
  static bool ending = false;

  static Timer? _timer;

  /// How long a note stays: long enough to read its words — a short "Sent"
  /// about 1.5 s, a longer note up to 3 s.
  static Duration holdFor(String message) => Duration(
      milliseconds: (1000 + message.length * 55).clamp(1500, 3000));

  static void show(String message,
      {Duration? duration, bool success = false, bool ending = false}) {
    _timer?.cancel();
    TitleLend.success = success;
    TitleLend.ending = ending;
    text.value = message;
    _timer = Timer(duration ?? holdFor(message), clear);
  }

  /// A task's line → how it ended, in place (only where the bar shows the
  /// task's line; elsewhere nothing is said).
  static void ended(String message) {
    if (!fits(message) || !(canShow?.call() ?? false)) return;
    show(message, success: true, ending: true);
  }

  static void clear() {
    _timer?.cancel();
    _timer = null;
    ending = false;
    text.value = null;
  }
}
