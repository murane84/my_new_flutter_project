import 'dart:async';
import 'package:flutter/foundation.dart';

/// App-wide connection status — the SINGLE source of truth for "am I online?".
///
/// Every indicator in the app (the home footer dot, the Messages header badge,
/// and the chat "you are offline" banner) reads from this one value, so they
/// can never disagree. It reflects the server side: it flips to `false` only
/// when a real server call fails, and back to `true` when one succeeds.
class ConnectionStatus {
  ConnectionStatus._();
  static final ConnectionStatus instance = ConnectionStatus._();

  /// true = connected to the server (online); false = offline — as SHOWN.
  ///
  /// Going offline is only shown after [grace] without the connection coming
  /// back: a single failed request, a socket that drops and reconnects, or
  /// a network hand-over (Wi-Fi ↔ data) used to flash "Offline →
  /// Reconnecting → Back online" (and a chat's read-only banner) several
  /// times within seconds. Coming back online shows at once.
  final ValueNotifier<bool> online = ValueNotifier<bool>(true);

  static const Duration grace = Duration(seconds: 5);
  Timer? _down;
  bool _last = true;

  bool get isOnline => online.value;

  /// The latest report itself (before the grace) — for code that must not
  /// even try the network right now.
  bool get lastReport => _last;

  /// Report the connection. Online shows at once; offline only once it has
  /// lasted [grace] (any online report in between cancels it).
  void set(bool value) {
    _last = value;
    if (value) {
      _down?.cancel();
      _down = null;
      if (!online.value) online.value = true;
      return;
    }
    if (!online.value || _down != null) return;
    _down = Timer(grace, () {
      _down = null;
      if (!_last) online.value = false;
    });
  }
}
