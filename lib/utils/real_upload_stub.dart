import 'package:http/http.dart' as h;

/// Web: no real upload progress — callers use the estimate instead.
const bool realUploadProgress = false;

Future<h.StreamedResponse> sendWithProgress(h.BaseRequest req,
        void Function(int sent, int total) onProgress) =>
    req.send();
