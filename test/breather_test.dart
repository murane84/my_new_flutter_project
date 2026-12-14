// The Breather lets a waiting event run in the middle of a long batch,
// without changing the batch's order or results.
import 'dart:async';

import 'package:aluta/utils/breather.dart';
import 'package:flutter_test/flutter_test.dart';

void busy(int ms) {
  final sw = Stopwatch()..start();
  while (sw.elapsedMilliseconds < ms) {}
}

void main() {
  test('a long batch lets a waiting event in, in order', () async {
    final log = <String>[];
    final b = Breather(budgetMs: 2);
    Timer.run(() => log.add('frame'));
    for (var i = 0; i < 4; i++) {
      busy(3); // one "message" worth of work
      log.add('m$i');
      await b.breathe();
    }
    // The waiting event ran before the batch finished…
    expect(log.indexOf('frame'), lessThan(log.length - 1));
    // …and the batch kept its order.
    expect([for (final e in log) if (e != 'frame') e], ['m0', 'm1', 'm2', 'm3']);
  });

  test('a short batch never waits', () async {
    final log = <String>[];
    final b = Breather(budgetMs: 1000);
    Timer.run(() => log.add('frame'));
    for (var i = 0; i < 3; i++) {
      log.add('m$i');
      await b.breathe();
    }
    log.add('done');
    expect(log, ['m0', 'm1', 'm2', 'done']);
  });
}
