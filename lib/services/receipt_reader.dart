// Reading receipts and statement PDFs for the Wallet Diary off the web
// (Windows and Android); the web build has none — pochi uses its own
// web readers there.
export 'receipt_reader_none.dart' if (dart.library.io) 'receipt_reader_io.dart';
