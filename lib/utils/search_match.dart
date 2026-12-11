// Forgiving name matching for the app's search boxes — the same reading as
// the Wallet Diary's keywords (coin_core's foldText): any letter case,
// accents, stray marks, words joined or apart ("rambi rambi" = "rambirambi"),
// and one slip of a key once the query is 4+ letters ("nema" finds "Neema").

import 'package:coin_core/coin_core.dart' show foldText;
import 'package:flutter/painting.dart';

/// Does [text] match what was typed in [query]? Empty query matches all.
bool looseMatch(String text, String query) {
  final q = foldText(query);
  if (q.isEmpty) return true;
  final t = foldText(text);
  if (t.isEmpty) return false;
  if (t.contains(q)) return true;
  final qj = q.replaceAll(' ', '');
  final tj = t.replaceAll(' ', '');
  if (tj.contains(qj)) return true;
  if (qj.length < 4) return false;
  final allowed = qj.length >= 8 ? 2 : 1;
  // A slip of a key: compare with the start of each word, and of the name
  // run together (someone typing "anesiusm" for "Anesius Mutagwaba").
  final starts = [...t.split(' '), tj];
  for (final w in starts) {
    for (var n = qj.length - 1; n <= qj.length + 1; n++) {
      if (n < 1 || n > w.length) continue;
      if (_edits(w.substring(0, n), qj, allowed) <= allowed) return true;
    }
  }
  return false;
}

/// Edit distance between [a] and [b] (insert / delete / change / swap),
/// giving up early once it passes [cap].
int _edits(String a, String b, int cap) {
  if ((a.length - b.length).abs() > cap) return cap + 1;
  final m = a.length, n = b.length;
  var prev2 = List<int>.filled(n + 1, 0);
  var prev = List<int>.generate(n + 1, (j) => j);
  for (var i = 1; i <= m; i++) {
    final cur = List<int>.filled(n + 1, 0);
    cur[0] = i;
    var rowMin = cur[0];
    for (var j = 1; j <= n; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      var v = prev[j] + 1;
      if (cur[j - 1] + 1 < v) v = cur[j - 1] + 1;
      if (prev[j - 1] + cost < v) v = prev[j - 1] + cost;
      if (i > 1 &&
          j > 1 &&
          a[i - 1] == b[j - 2] &&
          a[i - 2] == b[j - 1] &&
          prev2[j - 2] + 1 < v) {
        v = prev2[j - 2] + 1;
      }
      cur[j] = v;
      if (v < rowMin) rowMin = v;
    }
    if (rowMin > cap) return cap + 1;
    prev2 = prev;
    prev = cur;
  }
  return prev[n];
}

/// [text] as spans with the typed [query] marked (when it appears as is,
/// any letter case) — a name found by a looser match just shows plain.
List<TextSpan> matchSpans(String text, String query, TextStyle mark) {
  final q = query.trim();
  if (q.isEmpty) return [TextSpan(text: text)];
  final low = text.toLowerCase();
  // A few letters change length when lowercased ("İ"): the positions would
  // no longer line up with the name, so such a name just shows plain.
  if (low.length != text.length) return [TextSpan(text: text)];
  final i = low.indexOf(q.toLowerCase());
  if (i < 0 || i + q.length > text.length) return [TextSpan(text: text)];
  return [
    if (i > 0) TextSpan(text: text.substring(0, i)),
    TextSpan(text: text.substring(i, i + q.length), style: mark),
    if (i + q.length < text.length) TextSpan(text: text.substring(i + q.length)),
  ];
}
