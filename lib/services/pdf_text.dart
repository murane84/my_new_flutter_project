// A PDF's own text, read with PDFium on Android and Windows — the text the
// file carries, exactly, as pdf.js gives it on the web — instead of drawing
// each page and recognising the words in the picture (which can misread a
// serial number or an amount and lose a statement row).
//
// PDFium comes with pdfium_dart: its build step downloads the library for
// the target and bundles it with the app. When it can't be loaded, or the
// PDF has no text of its own (a scan), the caller falls back to text
// recognition.
//
// Text runs are built from PDFium's characters the way pdf.js gives items:
// one run per stretch of text on a baseline, broken where the gap is wider
// than a space (a table's next column). Checked against pdf.js on two CRDB
// statements (149 rows): the same rows, amounts, references and details.
// Only imported by receipt_reader_io.dart (not on the web: dart:ffi).
import 'dart:ffi';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:coin_core/parsing/statement_items.dart' show PdfTextItem;
import 'package:ffi/ffi.dart';
import 'package:pdfium_dart/pdfium_dart.dart';

/// One page: its height and its text runs (points, y up, baseline).
class PdfTextPage {
  final double height;
  final List<PdfTextItem> items;
  const PdfTextPage(this.height, this.items);
}

/// The PDF needs a password, or the one given is wrong.
class PdfTextPassword implements Exception {
  const PdfTextPassword();
}

/// The pages of the PDF at [path] as its own text (at most 60 pages), or
/// null when that can't be done here (no PDFium) or the PDF has no text of
/// its own (a scan). Throws [PdfTextPassword].
Future<List<PdfTextPage>?> readPdfText(String path, String password) async {
  // One at a time: each read starts PDFium and closes it again.
  final before = _queue;
  final done = _queue = before.then((_) => _readOnce(path, password)).catchError((_) => null);
  final r = await done;
  if (r == 'password') throw const PdfTextPassword();
  return r is List<PdfTextPage> ? r : null;
}

Future<Object?> _queue = Future.value();

Future<Object?> _readOnce(String path, String password) async {
  try {
    // Off the UI thread: a long statement is thousands of characters.
    return await Isolate.run(() => _read(path, password));
  } catch (_) {
    return null; // PDFium missing or failing: text recognition instead
  }
}

/// → `List<PdfTextPage>`, `'password'`, or null.
Object? _read(String path, String password) {
  final pdf = getPdfium();
  pdf.FPDF_InitLibrary();
  final arena = Arena();
  try {
    final doc = pdf.FPDF_LoadDocument(
      path.toNativeUtf8(allocator: arena).cast(),
      password.isEmpty ? nullptr : password.toNativeUtf8(allocator: arena).cast(),
    );
    if (doc == nullptr) {
      return pdf.FPDF_GetLastError() == FPDF_ERR_PASSWORD ? 'password' : null;
    }
    try {
      final l = arena<Double>(), r = arena<Double>(), b = arena<Double>(), t = arena<Double>();
      final ox = arena<Double>(), oy = arena<Double>();
      final pages = <PdfTextPage>[];
      var chars = 0;
      final count = math.min(pdf.FPDF_GetPageCount(doc), 60);
      for (var i = 0; i < count; i++) {
        final page = pdf.FPDF_LoadPage(doc, i);
        if (page == nullptr) continue;
        try {
          final height = pdf.FPDF_GetPageHeightF(page);
          final tp = pdf.FPDFText_LoadPage(page);
          final runs = _Runs();
          if (tp != nullptr) {
            try {
              final n = pdf.FPDFText_CountChars(tp);
              for (var k = 0; k < n; k++) {
                final u = pdf.FPDFText_GetUnicode(tp, k);
                // PDFium marks a hyphen at a line's end with 0x02.
                final ch = u == 2 ? '-' : (u == 0 ? '' : String.fromCharCode(u));
                if (ch.isEmpty || ch == '\r' || ch == '\n' || u == 0xFFFE) {
                  runs.close();
                  continue;
                }
                pdf.FPDFText_GetCharBox(tp, k, l, r, b, t);
                pdf.FPDFText_GetCharOrigin(tp, k, ox, oy);
                var size = pdf.FPDFText_GetFontSize(tp, k);
                if (size <= 0) size = 8;
                runs.add(ch, l.value, r.value, oy.value, size);
                if (ch.trim().isNotEmpty) chars++;
              }
            } finally {
              pdf.FPDFText_ClosePage(tp);
            }
          }
          runs.close();
          pages.add(PdfTextPage(height, runs.items));
        } finally {
          pdf.FPDF_ClosePage(page);
        }
      }
      // Hardly any text: a scanned PDF, read from its pictures instead.
      return chars < 20 ? null : pages;
    } finally {
      pdf.FPDF_CloseDocument(doc);
    }
  } finally {
    arena.releaseAll();
    pdf.FPDF_DestroyLibrary();
  }
}

/// Characters → runs: a run goes on while the next character sits on the
/// same baseline (within 2 pt) and follows within a space's width (0.6 of
/// the font size); a space joins the words around it.
class _Runs {
  final items = <PdfTextItem>[];
  final _s = StringBuffer();
  double _x = 0, _y = 0, _right = 0;
  bool _open = false;

  void add(String ch, double left, double right, double baseline, double size) {
    final gap = size * 0.6;
    if (ch == ' ') {
      if (_open && right > left && (baseline - _y).abs() <= 2 && left - _right <= gap) {
        _s.write(' ');
        _right = math.max(_right, right);
      } else {
        close();
      }
      return;
    }
    if (_open && ((baseline - _y).abs() > 2 || left - _right > gap || left < _right - 2)) close();
    if (!_open) {
      _open = true;
      _x = left;
      _y = baseline;
      _right = right;
    }
    _s.write(ch);
    _right = math.max(_right, right);
  }

  void close() {
    if (_open) {
      final s = _s.toString().trim();
      if (s.isNotEmpty) items.add(PdfTextItem(s, _x, _y, _right - _x));
    }
    _s.clear();
    _open = false;
  }
}
