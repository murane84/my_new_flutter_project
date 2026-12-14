// Upload a request with REAL progress (bytes that have left for the server),
// on phones and computers. The web keeps the estimated bar (UploadPace):
// browsers don't let us see the bytes leave.
export 'real_upload_stub.dart' if (dart.library.io) 'real_upload_io.dart';
