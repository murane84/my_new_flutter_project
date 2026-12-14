/// Work the opening screen starts so Home finds it ready.
///
/// The opening screen [start]s a job under a name; Home [take]s it once,
/// joining the run already under way (or finished) instead of starting the
/// same work again during its first frames. A job is only handed over while
/// it is fresh (started under 30 s ago), and only once — any later call from
/// Home does its own, current read.
class Prepared {
  Prepared._();

  static const Duration _fresh = Duration(seconds: 30);
  static final Map<String, (DateTime, Future<Object?>)> _runs = {};

  /// Start [task] now under [key] (errors are kept for [take], never thrown
  /// here).
  static void start<T>(String key, Future<T> Function() task) {
    final f = Future.sync(task);
    f.then((_) {}, onError: (_) {}); // an early failure is never "unhandled"
    _runs[key] = (DateTime.now(), f);
  }

  /// The prepared run for [key], once, if it is still fresh; else null.
  static Future<T>? take<T>(String key) {
    final hit = _runs.remove(key);
    if (hit == null) return null;
    if (DateTime.now().difference(hit.$1) > _fresh) return null;
    final f = hit.$2;
    return f is Future<T> ? f : null;
  }
}
