import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as h;

/// Phones and computers: the upload's progress is real.
const bool realUploadProgress = true;

/// Send [req] and report the bytes as they actually leave for the server.
///
/// The body goes out in 64 KB pieces and each piece is flushed to the
/// connection before the next — so progress follows the file over the wire
/// (within the phone's small send buffer), instead of jumping to the end
/// when the whole file is handed over at once.
Future<h.StreamedResponse> sendWithProgress(h.BaseRequest req,
    void Function(int sent, int total) onProgress) async {
  final body = req.finalize(); // stamps the multipart content-type header
  final total = req.contentLength ?? -1;
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..idleTimeout = const Duration(seconds: 15);
  try {
    final out = await client.openUrl(req.method, req.url);
    out.followRedirects = false;
    out.persistentConnection = false;
    req.headers.forEach(out.headers.set);
    if (total >= 0) out.contentLength = total;
    var sent = 0;
    const piece = 64 * 1024;
    await for (final chunk in body) {
      final bytes = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
      for (var i = 0; i < bytes.length; i += piece) {
        final end = i + piece < bytes.length ? i + piece : bytes.length;
        out.add(Uint8List.sublistView(bytes, i, end));
        // Waits until this piece is on its way. A connection that stops
        // moving for a whole minute is given up on (the ! retry stays).
        await out.flush().timeout(const Duration(seconds: 60));
        sent += end - i;
        onProgress(sent, total);
      }
    }
    final res = await out.close();
    final headers = <String, String>{};
    res.headers.forEach((k, v) => headers[k] = v.join(','));
    return h.StreamedResponse(
      res.handleError((Object e) => throw h.ClientException('$e', req.url),
          test: (e) => e is IOException),
      res.statusCode,
      contentLength: res.contentLength < 0 ? null : res.contentLength,
      request: req,
      headers: headers,
      reasonPhrase: res.reasonPhrase,
    );
  } catch (e) {
    client.close(force: true);
    if (e is IOException || e is TimeoutException) {
      throw h.ClientException('$e', req.url);
    }
    rethrow;
  } finally {
    // A graceful close keeps the open connection until its response has
    // been read, then lets it go.
    client.close();
  }
}
