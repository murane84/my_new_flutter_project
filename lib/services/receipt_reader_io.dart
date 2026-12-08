import 'dart:convert';
import 'dart:io';

import 'package:coin_core/parsing/ocr_layout.dart';
import 'package:coin_core/parsing/statement_items.dart' show statementText;
import 'package:cryptography/cryptography.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pochi/pochi.dart' as pochi;

import '../screens/stories/camera_capture.dart' show capturePhoto;
import 'pdf_text.dart';

/// "Scan receipt" and statement PDFs in the Wallet Diary on Windows and
/// Android (the web uses its own readers; iOS isn't built yet). Files are
/// read where they are, on this device, by the system's own text
/// recognition — nothing is uploaded — and only the words and their boxes go
/// back to the Wallet Diary, which rebuilds the lines (coin_core).
pochi.ReceiptReader? alutaReceiptReader() => _reader;

/// Photos and PDFs can be read on this device.
bool get receiptReaderAvailable => _reader != null;

/// Signing out: files shared or forwarded in for the Wallet Diary and not
/// read yet are dropped, so the next account never reads them.
void forgetSharedReceipts() {
  final r = _reader;
  if (r == null) return;
  r._shared.clear();
  r._picked.clear();
  r._pdf = null;
}

BuildContext? Function()? _pickerContext;

/// One receipt for a shared wallet's entry sheet: on Android, a photo of a
/// paper receipt or a file on the phone; on Windows, a file. Null when
/// cancelled or this device can't read receipts.
Future<File?> chooseOneReceipt({bool camera = false}) async {
  final r = _reader;
  if (r == null) return null;
  final n = camera && r.canTakePhoto ? await r.takePhoto() : await r.pickReceipts();
  if (n == 0 || r._picked.isEmpty) return null;
  final path = r._picked.first.path;
  r._picked.clear();
  if (path == null) return null;
  // A photo the camera made just for this goes with the day's copies
  // (tidied after a day), not left behind in the camera's folder.
  if (r._cameraShots.remove(path)) {
    try {
      final sep = Platform.pathSeparator;
      final dir = Directory('${Directory.systemTemp.path}${sep}aluta_wallet');
      await dir.create(recursive: true);
      final kept = await File(path)
          .copy('${dir.path}${sep}camera_${DateTime.now().microsecondsSinceEpoch}.jpg');
      await File(path).delete();
      return kept;
    } catch (_) {}
  }
  return File(path);
}

/// Aluta's camera can photograph a receipt here.
bool get receiptCameraAvailable => _reader?.canTakePhoto ?? false;

/// Where the Android "Take a photo / Choose files" question is shown (Home).
void setReceiptPickerContext(BuildContext? Function()? find) => _pickerContext = find;

BuildContext? receiptPickerContext() => _pickerContext?.call();

/// The text of a receipt photo or PDF at [path], read on this device (null
/// when it can't be read here, or the PDF has a password).
Future<String?> readMoneyText(String path) async {
  final r = _reader;
  if (r == null) return null;
  try {
    if (path.toLowerCase().endsWith('.pdf')) {
      final pages = await r.pdfPages(path, '');
      return statementText([for (final p in pages) p.items ?? ocrPageItems(p.words, p.height)]);
    }
    return ocrText(await r.words(path));
  } catch (_) {
    return null;
  }
}

// One per app run: files shared in are handed to the same reader the Wallet
// Diary reads from.
final _Reader? _reader = Platform.isWindows
    ? _WindowsReader()
    : Platform.isAndroid
        ? _AndroidReader()
        : null;

/// Whether the Wallet Diary can read [paths] as receipts here (photos,
/// screenshots and PDFs only).
bool canReadAsReceipts(List<String> paths) =>
    _reader != null &&
    paths.isNotEmpty &&
    paths.every((p) {
      final ext = p.split('.').last.toLowerCase();
      return ext == 'pdf' || _imageTypes.contains(ext);
    });

/// Hand files shared into Aluta to the Wallet Diary's reader; the Diary
/// reads them next (pochi.Pochi.scanShared). False when it can't read them.
bool offerSharedReceipts(List<String> paths) {
  final r = _reader;
  if (r == null || !canReadAsReceipts(paths)) return false;
  r._shared
    ..clear()
    ..addAll(paths);
  return true;
}

const _imageTypes = ['jpg', 'jpeg', 'png', 'webp', 'bmp', 'gif', 'heic', 'heif', 'tif', 'tiff'];

abstract class _Reader implements pochi.ReceiptReader {
  final List<PlatformFile> _picked = [];
  final List<String> _shared = [];
  String? _pdf;

  /// Paste with no copied text: nothing to read here (Windows overrides
  /// it: copied files / a copied screenshot).
  @override
  Future<int> pasteFiles() async => 0;

  @override
  int takeShared() {
    _picked
      ..clear()
      ..addAll([
        for (final p in _shared)
          PlatformFile(name: p.split(RegExp(r'[\\/]')).last, path: p, size: 0),
      ]);
    _shared.clear();
    return _picked.length;
  }

  /// The words on an image file (any unit, y down).
  Future<List<OcrWord>> words(String path);

  /// The pages of a PDF (points, y down). Throws [pochi.PdfPasswordNeeded].
  Future<List<pochi.PdfPageWords>> pages(String path, String password);

  /// A PDF's pages: its own text when it has some (PDFium — exact, as on
  /// the web), else the words recognised in pictures of its pages ([pages]:
  /// a scan, or PDFium not available). Throws [pochi.PdfPasswordNeeded].
  Future<List<pochi.PdfPageWords>> pdfPages(String path, String password) async {
    try {
      final text = await readPdfText(path, password);
      if (text != null) {
        return [
          for (final p in text) pochi.PdfPageWords(p.height, const [], items: p.items),
        ];
      }
    } on PdfTextPassword {
      throw const pochi.PdfPasswordNeeded();
    }
    return pages(path, password);
  }

  /// The receipt is often paper: take a photo of it with Aluta's own
  /// camera, or choose screenshots / PDFs already on this device.
  @override
  Future<int> pickReceipts() async {
    final ctx = _pickerContext?.call();
    if (ctx == null || !ctx.mounted) return _pickFiles();
    final sw = pochi.store.lang == 'sw';
    final how = await showModalBottomSheet<String>(
      context: ctx,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.photo_camera_rounded),
            title: Text(sw ? 'Piga picha' : 'Take a photo'),
            subtitle: Text(sw ? 'Risiti ya karatasi' : 'A paper receipt'),
            onTap: () => Navigator.pop(c, 'camera'),
          ),
          ListTile(
            leading: const Icon(Icons.folder_open_rounded),
            title: Text(sw ? 'Chagua picha au PDF' : 'Choose photos or PDFs'),
            subtitle: Text(sw
                ? 'Picha za skrini, vilivyopakuliwa, PDF za benki'
                : 'Screenshots, downloads, bank PDFs'),
            onTap: () => Navigator.pop(c, 'files'),
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
    if (how == null) return 0;
    return how == 'camera' ? takePhoto() : _pickFiles();
  }

  /// Aluta's camera is used wherever Home can show it.
  @override
  bool get canTakePhoto => _pickerContext?.call() != null;

  /// Aluta's own camera (the chat's Camera): its permission, the right
  /// message when it's blocked, busy or missing. A photo only.
  @override
  Future<int> takePhoto() async {
    final ctx = _pickerContext?.call();
    if (ctx == null || !ctx.mounted) return 0;
    final x = await capturePhoto(ctx);
    if (x == null) return 0;
    // A photo the camera made just for this: deleted once read.
    _cameraShots.add(x.path);
    _picked
      ..clear()
      ..add(PlatformFile(name: x.name.isEmpty ? 'receipt.jpg' : x.name, path: x.path, size: 0));
    return 1;
  }

  /// Gallery: photos and screenshots.
  @override
  Future<int> pickImages() async {
    _picked.clear();
    // The phone's photo gallery (the computer's picture chooser on Windows).
    final res = await FilePicker.pickFiles(
      allowMultiple: true, // ignore: deprecated_member_use
      type: FileType.image,
    );
    _picked.addAll([for (final f in res?.files ?? const <PlatformFile>[]) if (f.path != null) f]);
    return _picked.length;
  }

  /// Document: PDF receipts and bank statements.
  @override
  Future<int> pickDocuments() => _pickFiles(const ['pdf']);

  Future<int> _pickFiles([List<String>? types]) async {
    _picked.clear();
    final res = await FilePicker.pickFiles(
      allowMultiple: true, // ignore: deprecated_member_use
      type: FileType.custom,
      allowedExtensions: types ?? [..._imageTypes, 'pdf'],
    );
    _picked.addAll([for (final f in res?.files ?? const <PlatformFile>[]) if (f.path != null) f]);
    return _picked.length;
  }

  @override
  Future<pochi.ReceiptFile?> nextReceipt() async {
    if (_picked.isEmpty) return null;
    final f = _picked.removeAt(0);
    final path = f.path!;
    final hash = await _sha256(path);
    if (path.toLowerCase().endsWith('.pdf')) {
      _pdf = path; // read next by readPdf (the statement / PDF receipt reader)
      return pochi.ReceiptFile(hash: hash, name: f.name, pdf: true);
    }
    try {
      return pochi.ReceiptFile(hash: hash, name: f.name, words: await words(path));
    } finally {
      // Only the words are kept: the receipt photo taken for this goes.
      if (_cameraShots.remove(path)) {
        try {
          await File(path).delete();
        } catch (_) {}
      }
    }
  }

  final Set<String> _cameraShots = {};

  @override
  Future<bool> pickPdf() async {
    final res = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['pdf'],
    );
    _pdf = res?.files.firstOrNull?.path;
    return _pdf != null;
  }

  @override
  Future<List<pochi.PdfPageWords>> readPdf(String password) async {
    final p = _pdf;
    if (p == null) return const [];
    return pdfPages(p, password);
  }

  @override
  void forgetPdf() => _pdf = null;

  static Future<String> _sha256(String path) async {
    final h = await Sha256().hash(await File(path).readAsBytes());
    return h.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}

List<OcrWord> _wordsOf(Object? list) => [
      for (final w in (list as List? ?? const []))
        OcrWord.fromJson((w as Map).cast<String, dynamic>()),
    ];

List<pochi.PdfPageWords> _pagesOf(Map<String, dynamic> j) => [
      for (final p in (j['pages'] as List? ?? const []))
        pochi.PdfPageWords(
            ((p as Map)['h'] as num).toDouble(), _wordsOf(p['words'])),
    ];

// ── Android: Google's on-device text recognition + Android's PDF renderer ──
// (MainActivity → ReceiptReader.kt, channel aluta/receipts).

class _AndroidReader extends _Reader {
  static const _ch = MethodChannel('aluta/receipts');


  Future<Map<String, dynamic>> _call(String method, Map<String, Object?> args) async {
    final s = await _ch.invokeMethod<String>(method, args);
    final j = (jsonDecode(s ?? '{}') as Map).cast<String, dynamic>();
    final err = j['error'];
    if (err == 'password') throw const pochi.PdfPasswordNeeded();
    if (err == 'password-unsupported') {
      throw const pochi.PdfPasswordNeeded(unsupported: true);
    }
    if (err != null) throw Exception('$err');
    return j;
  }

  @override
  Future<List<OcrWord>> words(String path) async =>
      _wordsOf((await _call('image', {'path': path}))['words']);

  @override
  Future<List<pochi.PdfPageWords>> pages(String path, String password) async =>
      _pagesOf(await _call('pdf', {'path': path, 'password': password}));
}

// ── Windows: Windows' own text recognition (Windows.Media.Ocr) and PDF
// renderer (Windows.Data.Pdf), through Windows PowerShell 5.1 — built into
// Windows 10 and 11, so nothing extra is installed or built. dart:io starts
// it without a console window. ─────────────────────────────────────────────

class _WindowsReader extends _Reader {
  Future<Map<String, dynamic>> _run(Map<String, Object?> req) async {
    final dir = await Directory.systemTemp.createTemp('aluta_read_');
    try {
      final script = File('${dir.path}${Platform.pathSeparator}read.ps1');
      await script.writeAsString(_script);
      final input = File('${dir.path}${Platform.pathSeparator}in.json');
      await input.writeAsString(jsonEncode(req));
      final output = File('${dir.path}${Platform.pathSeparator}out.json');
      final root = Platform.environment['SystemRoot'] ?? r'C:\Windows';
      final ps = '$root\\System32\\WindowsPowerShell\\v1.0\\powershell.exe';
      final r = await Process.run(ps, [
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        script.path,
        input.path,
        output.path,
      ]);
      if (!await output.exists()) {
        throw Exception('Windows reader stopped (${r.exitCode}): ${r.stderr}');
      }
      final j = (jsonDecode(await output.readAsString()) as Map).cast<String, dynamic>();
      final err = j['error'];
      if (err == 'password') throw const pochi.PdfPasswordNeeded();
      if (err == 'no-language') {
        throw const pochi.ReceiptReaderProblem(
            'Windows has no text-recognition language yet. Add English in '
            'Settings → Time & language → Language & region, then try again.');
      }
      if (err != null) throw Exception('$err');
      return j;
    } finally {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  }

  @override
  Future<List<OcrWord>> words(String path) async =>
      _wordsOf((await _run({'op': 'image', 'path': path}))['words']);

  /// Paste: files copied in File Explorer, or a copied screenshot.
  @override
  Future<int> pasteFiles() async {
    final sep = Platform.pathSeparator;
    final dir = Directory('${Directory.systemTemp.path}${sep}aluta_wallet');
    await dir.create(recursive: true);
    // Screenshots pasted on earlier days were only needed while being read.
    try {
      final old = DateTime.now().subtract(const Duration(days: 1));
      for (final e in dir.listSync()) {
        if (e is File && e.statSync().modified.isBefore(old)) e.deleteSync();
      }
    } catch (_) {}
    final out = '${dir.path}${sep}pasted_${DateTime.now().microsecondsSinceEpoch}.png';
    try {
      final j = await _run({'op': 'clip', 'out': out});
      final files = [
        for (final f in (j['files'] as List? ?? const []))
          if (canReadAsReceipts(['$f'])) '$f',
      ];
      _picked
        ..clear()
        ..addAll([
          for (final p in files)
            PlatformFile(name: p.split(RegExp(r'[\\/]')).last, path: p, size: 0),
        ]);
      return _picked.length;
    } catch (_) {
      return 0;
    }
  }

  @override
  Future<List<pochi.PdfPageWords>> pages(String path, String password) async =>
      _pagesOf(await _run({'op': 'pdf', 'path': path, 'password': password}));
}

// Kept to plain ASCII: Windows PowerShell 5.1 reads a script without a BOM
// in the system code page.
const _script = r'''
param([string]$InFile, [string]$OutFile)
$ErrorActionPreference = 'Stop'
function Write-Out($obj) {
  $json = ConvertTo-Json -InputObject $obj -Depth 8 -Compress
  [IO.File]::WriteAllText($OutFile, $json, (New-Object Text.UTF8Encoding($false)))
}
try {
  $req = Get-Content -Raw -Encoding UTF8 -LiteralPath $InFile | ConvertFrom-Json

  # Paste: files copied in File Explorer, or a copied picture (a screenshot,
  # Win+Shift+S) saved as a PNG.
  if ($req.op -eq 'clip') {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $list = [System.Windows.Forms.Clipboard]::GetFileDropList()
    if ($list -and $list.Count -gt 0) {
      $files = New-Object System.Collections.ArrayList
      foreach ($f in $list) { [void]$files.Add([string]$f) }
      Write-Out @{ files = $files }
      exit 0
    }
    $img = [System.Windows.Forms.Clipboard]::GetImage()
    if ($null -eq $img) { Write-Out @{ files = @() }; exit 0 }
    $img.Save([string]$req.out, [System.Drawing.Imaging.ImageFormat]::Png)
    $img.Dispose()
    Write-Out @{ files = @([string]$req.out) }
    exit 0
  }
  Add-Type -AssemblyName System.Runtime.WindowsRuntime
  $ext = [System.WindowsRuntimeSystemExtensions].GetMethods()
  $asTaskOp = ($ext | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
  $asTaskAct = ($ext | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncAction' })[0]
  function Await($op, [Type]$type) {
    $t = $asTaskOp.MakeGenericMethod($type).Invoke($null, @($op))
    $t.Wait() | Out-Null
    $t.Result
  }
  function AwaitAction($op) {
    $t = $asTaskAct.Invoke($null, @($op))
    $t.Wait() | Out-Null
  }
  $null = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
  $null = [Windows.Storage.FileAccessMode, Windows.Storage, ContentType = WindowsRuntime]
  $null = [Windows.Storage.Streams.IRandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime]
  $null = [Windows.Storage.Streams.InMemoryRandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime]
  $null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics, ContentType = WindowsRuntime]
  $null = [Windows.Graphics.Imaging.SoftwareBitmap, Windows.Graphics, ContentType = WindowsRuntime]
  $null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
  $null = [Windows.Data.Pdf.PdfDocument, Windows.Data.Pdf, ContentType = WindowsRuntime]
  $null = [Windows.Globalization.Language, Windows.Globalization, ContentType = WindowsRuntime]

  # Receipts are in English: use it when Windows has it, else the user's languages.
  $engine = $null
  $en = New-Object Windows.Globalization.Language('en-US')
  if ([Windows.Media.Ocr.OcrEngine]::IsLanguageSupported($en)) {
    $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($en)
  }
  if ($null -eq $engine) { $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages() }
  if ($null -eq $engine) { Write-Out @{ error = 'no-language' }; exit 0 }

  function Read-Words($decoder, [double]$div) {
    $tr = New-Object Windows.Graphics.Imaging.BitmapTransform
    $bmp = Await ($decoder.GetSoftwareBitmapAsync(
        [Windows.Graphics.Imaging.BitmapPixelFormat]::Bgra8,
        [Windows.Graphics.Imaging.BitmapAlphaMode]::Premultiplied,
        $tr,
        [Windows.Graphics.Imaging.ExifOrientationMode]::RespectExifOrientation,
        [Windows.Graphics.Imaging.ColorManagementMode]::DoNotColorManage)) ([Windows.Graphics.Imaging.SoftwareBitmap])
    $res = Await ($engine.RecognizeAsync($bmp)) ([Windows.Media.Ocr.OcrResult])
    $words = New-Object System.Collections.ArrayList
    foreach ($line in $res.Lines) {
      foreach ($wd in $line.Words) {
        $r = $wd.BoundingRect
        [void]$words.Add(@{ s = $wd.Text; x = $r.X / $div; y = $r.Y / $div; w = $r.Width / $div; h = $r.Height / $div })
      }
    }
    $bmp.Dispose()
    return ,$words
  }

  $file = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($req.path)) ([Windows.Storage.StorageFile])

  if ($req.op -eq 'image') {
    $stream = Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
    $dec = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
    $words = Read-Words $dec 1.0
    $stream.Dispose()
    Write-Out @{ words = $words }
    exit 0
  }

  # A PDF: each page drawn at 3x (288 dpi) and read; boxes come back in points.
  try {
    if ($req.password) {
      $doc = Await ([Windows.Data.Pdf.PdfDocument]::LoadFromFileAsync($file, [string]$req.password)) ([Windows.Data.Pdf.PdfDocument])
    } else {
      $doc = Await ([Windows.Data.Pdf.PdfDocument]::LoadFromFileAsync($file)) ([Windows.Data.Pdf.PdfDocument])
    }
  } catch {
    $msg = $_.Exception.ToString()
    if ($msg -match '0x8007052B' -or $msg -match '-2147023573' -or $msg -match 'password') {
      Write-Out @{ error = 'password' }
      exit 0
    }
    throw
  }
  $pages = New-Object System.Collections.ArrayList
  $count = [Math]::Min([int]$doc.PageCount, 60)
  for ($i = 0; $i -lt $count; $i++) {
    $page = $doc.GetPage([uint32]$i)
    $size = $page.Size
    $scale = 3.0
    $opt = New-Object Windows.Data.Pdf.PdfPageRenderOptions
    $opt.DestinationWidth = [uint32][Math]::Round($size.Width * $scale)
    $opt.DestinationHeight = [uint32][Math]::Round($size.Height * $scale)
    $ms = New-Object Windows.Storage.Streams.InMemoryRandomAccessStream
    AwaitAction ($page.RenderToStreamAsync($ms, $opt))
    $dec = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($ms)) ([Windows.Graphics.Imaging.BitmapDecoder])
    # Page size is in DIPs (1/96 in); boxes go back in points (1/72 in).
    $words = Read-Words $dec ($scale * 96.0 / 72.0)
    [void]$pages.Add(@{ h = $size.Height * 72.0 / 96.0; words = $words })
    $ms.Dispose()
    $page.Dispose()
  }
  Write-Out @{ pages = $pages }
} catch {
  Write-Out @{ error = $_.Exception.Message }
}
''';
