import 'dart:io';

/// Windows keeps the sign-in, the 🔒 keys and the recovery key in one locked
/// file, writes it over in place at every change, and when it can't open it
/// DELETES it. So a power cut in the middle of one save lost every key on that
/// computer. A copy of the last one that opened stays beside it, and takes its
/// place when it's damaged. (The copy is locked the same way: only this
/// Windows account can open it.)
class KeysGuard {
  KeysGuard(this.dir);

  final Directory dir;
  static const fileName = 'flutter_secure_storage.dat';

  File _at(String end) =>
      File('${dir.path}${Platform.pathSeparator}$fileName$end');

  /// Before anything reads the keys. [probe] reads the file through the
  /// plugin: it throws when it can't be opened.
  Future<void> open(Future<void> Function() probe) async {
    var back = false;
    // Gone or empty, with a copy beside it: Ozily itself never deletes it
    // (signing out leaves it there with nothing in it).
    if (!_hasBytes(_at(''))) back = _putBack();
    try {
      await probe();
    } catch (_) {
      if (back || !_putBack()) {
        _giveUp();
        return;
      }
      try {
        await probe();
      } catch (_) {
        _giveUp();
        return;
      }
    }
    await keep();
  }

  Future<void>? _keeping;
  bool _more = false;

  /// Copy the keys aside. Call it only when no save is under way: they're
  /// read here at once, in one go, before any new save can start.
  Future<void> keep() {
    if (_keeping != null) {
      _more = true;
      return _keeping!;
    }
    return _keeping = _keep().whenComplete(() => _keeping = null);
  }

  /// Is a save under way? Then its end asks for the copy instead.
  bool Function() busy = () => false;

  Future<void> _keep() async {
    do {
      _more = false;
      if (busy()) return;
      try {
        final f = _at('');
        if (!_hasBytes(f)) return;
        final bytes = f.readAsBytesSync();
        final part = _at('.part');
        await part.writeAsBytes(bytes, flush: true);
        await part.rename(_at('.good').path);
      } catch (_) {}
    } while (_more);
  }

  static bool _hasBytes(File f) {
    try {
      return f.existsSync() && f.readAsBytesSync().any((b) => b != 0);
    } catch (_) {
      return true; // there, only held for a moment: not ours to replace
    }
  }

  /// The last good copy in the file's place. False when there's none.
  bool _putBack() {
    try {
      final good = _at('.good');
      if (!good.existsSync()) return false;
      _at('').writeAsBytesSync(good.readAsBytesSync(), flush: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Neither opens (another Windows account's, say): kept under another name,
  /// never written over by the next copy.
  void _giveUp() {
    try {
      final good = _at('.good');
      if (good.existsSync()) good.renameSync(_at('.damaged').path);
    } catch (_) {}
  }
}
