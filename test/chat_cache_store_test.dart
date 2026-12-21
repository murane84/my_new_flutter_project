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

  // A new phone, its chats opened before the backup was restored.
  test('what the server emptied comes back from the backup', () {
    Map<String, dynamic> one(Map<String, dynamic> here, Map<String, dynamic> kept) =>
        ((jsonDecode(ChatCacheStore.mergeRaw(
                    jsonEncode([{...m(1, '2026-12-13T10:01:00'), ...here}]),
                    jsonEncode([{...m(1, '2026-12-13T10:01:00'), ...kept}])))
                as List)
            .single as Map)
            .cast<String, dynamic>();
    const voice = {
      'message_type': 'audio',
      'media_url': '/attachments/v#ask=k',
      'media_duration': 4000,
    };
    final v = one(
        {'message_type': 'audio', 'purged': true, 'is_read': true}, voice);
    expect(v['media_url'], '/attachments/v#ask=k');
    expect(v['media_duration'], 4000);
    expect([v['purged'], v['is_read']], [true, true]);
    // Sent before this phone was set up: locked here, readable in the backup.
    expect(
        one({'content': '🔒', 'seal_state': 'locked'}, {'content': 'habari'}),
        containsPair('content', 'habari'));
    // Deleted here stays deleted; whole here stays as it is.
    expect(one({'is_deleted': true, 'purged': true}, voice)['media_url'],
        isNull);
    expect(one({'content': 'edited'}, {'content': 'old'})['content'], 'edited');
  });

  test('a broken copy never replaces a working one', () {
    final here = jsonEncode([m(1, '2026-12-13T10:01:00')]);
    expect(ChatCacheStore.mergeRaw(here, 'not json'), here);
  });
}
