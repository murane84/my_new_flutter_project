// The chats kept on the phone: joining two copies never loses a message.
import 'dart:convert';

import 'package:aluta/services/chat_cache_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Map<String, dynamic> m(int id, String ts, [String text = '']) =>
      {'id': id, 'timestamp': ts, 'content': text};

  test('two copies join: every message once, newest first, here wins', () {
    final here = jsonEncode([
      m(3, '2026-12-13T10:03:00', 'edited here'),
      m(1, '2026-12-13T10:01:00'),
    ]);
    final other = jsonEncode([
      m(4, '2026-12-13T10:04:00'),
      m(3, '2026-12-13T10:03:00', 'old words'),
      m(2, '2026-12-13T10:02:00'),
    ]);
    final out = (jsonDecode(ChatCacheStore.mergeRaw(here, other)) as List)
        .cast<Map<String, dynamic>>();
    expect(out.map((x) => x['id']), [4, 3, 2, 1]);
    expect(out.firstWhere((x) => x['id'] == 3)['content'], 'edited here');
  });

  test('a broken copy never replaces a working one', () {
    final here = jsonEncode([m(1, '2026-12-13T10:01:00')]);
    expect(ChatCacheStore.mergeRaw(here, 'not json'), here);
  });
}
