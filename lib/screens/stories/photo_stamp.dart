import 'dart:async';
import 'dart:io' show File;
import 'dart:typed_data' show Uint8List;
import 'dart:ui' as ui;

import 'package:camera/camera.dart' show XFile;
import 'package:flutter/foundation.dart' show compute, kIsWeb;
import 'package:flutter/material.dart';
import 'package:geocoding/geocoding.dart' as geocoding;
import 'package:geolocator/geolocator.dart';
import 'package:image/image.dart' as img;
import 'package:intl/intl.dart' show DateFormat;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What the in-app camera writes on a photo, each one the user's own choice
/// (all off until turned on, remembered on this device):
///  • the date and time it was taken,
///  • where it was taken (only when asked: needs location on),
///  • the user's name (never unless asked).
class StampChoice {
  StampChoice({this.time = false, this.place = false, this.name = false});

  bool time;
  bool place;
  bool name;

  bool get any => time || place || name;

  static const _kTime = 'cam_stamp_time';
  static const _kPlace = 'cam_stamp_place';
  static const _kName = 'cam_stamp_name';

  static Future<StampChoice> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      return StampChoice(
        time: p.getBool(_kTime) ?? false,
        place: p.getBool(_kPlace) ?? false,
        name: p.getBool(_kName) ?? false,
      );
    } catch (_) {
      return StampChoice();
    }
  }

  Future<void> save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(_kTime, time);
      await p.setBool(_kPlace, place);
      await p.setBool(_kName, name);
    } catch (_) {}
  }
}

/// The user's registered name (for the stamp, only when they choose it).
Future<String> stampName() async {
  try {
    final p = await SharedPreferences.getInstance();
    return (p.getString('username') ?? '').trim();
  } catch (_) {
    return '';
  }
}

/// "12 Dec 2026 · 15:52"
String stampTime(DateTime t) => DateFormat('d MMM yyyy · HH:mm').format(t);

/// Where the phone is, as a short readable place ("Mikocheni, Dar es
/// Salaam"), or its coordinates when no name is found. Turns location on
/// first when it's off: Ozily asks, opens the phone's location switch, and
/// carries on by itself once it's on (up to a minute) — the camera stays
/// where it was. Null when location stays off or isn't allowed.
///
/// [ask] false: never asks anything (location off or not allowed → null).
Future<String?> stampPlace(BuildContext context,
    {required bool Function() stillWanted, bool ask = true}) async {
  if (kIsWeb) return null;
  try {
    if (!await Geolocator.isLocationServiceEnabled()) {
      if (!ask || !context.mounted) return null;
      final go = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('Turn on location?'),
          content: const Text(
              'To write where the photo was taken, your phone\'s location '
              'needs to be on. Ozily opens the switch; come back and the '
              'camera carries on.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: const Text('Not now')),
            FilledButton(
                onPressed: () => Navigator.pop(d, true),
                child: const Text('Turn on')),
          ],
        ),
      );
      if (go != true) return null;
      await Geolocator.openLocationSettings();
      // Wait for it to come on (the user may take a moment).
      final until = DateTime.now().add(const Duration(seconds: 60));
      while (!await Geolocator.isLocationServiceEnabled()) {
        if (!stillWanted() || DateTime.now().isAfter(until)) return null;
        await Future.delayed(const Duration(milliseconds: 800));
      }
    }
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      if (!ask) return null;
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied ||
        perm == LocationPermission.deniedForever) {
      return null;
    }
    Position? pos;
    try {
      pos = await Geolocator.getLastKnownPosition();
    } catch (_) {}
    try {
      pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 10),
        ),
      );
    } catch (_) {}
    if (pos == null) return null;
    try {
      final marks = await geocoding
          .placemarkFromCoordinates(pos.latitude, pos.longitude)
          .timeout(const Duration(seconds: 5));
      if (marks.isNotEmpty) {
        final m = marks.first;
        final parts = [m.subLocality, m.locality, m.administrativeArea]
            .where((p) => p != null && p.trim().isNotEmpty)
            .map((p) => p!.trim())
            .toSet()
            .take(2)
            .toList();
        if (parts.isNotEmpty) return parts.join(', ');
      }
    } catch (_) {}
    return '${pos.latitude.toStringAsFixed(5)}, '
        '${pos.longitude.toStringAsFixed(5)}';
  } catch (_) {
    return null;
  }
}

/// Writes [lines] at the photo's bottom-left, white on a soft dark fade,
/// sized to the photo. Returns a new JPEG (the original is left as it was);
/// on any failure, the original photo.
Future<XFile> stampPhoto(XFile photo, List<String> lines) async {
  if (lines.isEmpty || kIsWeb) return photo;
  try {
    final bytes = await photo.readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final src = frame.image;
    final iw = src.width, ih = src.height;
    final w = iw.toDouble(), h = ih.toDouble();

    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    canvas.drawImage(src, Offset.zero, Paint());

    final size = (w < h ? w : h) * 0.034;
    final pad = size * 0.9;
    final painters = [
      for (var i = 0; i < lines.length; i++)
        TextPainter(
          text: TextSpan(
            text: lines[i],
            style: TextStyle(
              color: Colors.white,
              fontSize: i == 0 ? size * 1.15 : size,
              fontWeight: i == 0 ? FontWeight.w700 : FontWeight.w500,
              shadows: [
                Shadow(
                    color: Colors.black.withValues(alpha: 0.6),
                    blurRadius: size * 0.25),
              ],
            ),
          ),
          textDirection: TextDirection.ltr,
          maxLines: 2,
          ellipsis: '…',
        )..layout(maxWidth: w - pad * 2),
    ];
    final textH = painters.fold<double>(0, (a, p) => a + p.height) +
        size * 0.25 * (painters.length - 1);
    // A soft fade from the bottom keeps the words readable on any photo.
    final band = textH + pad * 2.4;
    canvas.drawRect(
      Rect.fromLTWH(0, h - band, w, band),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, h - band),
          Offset(0, h),
          [Colors.transparent, Colors.black.withValues(alpha: 0.55)],
        ),
    );
    var y = h - pad - textH;
    for (final p in painters) {
      p.paint(canvas, Offset(pad, y));
      y += p.height + size * 0.25;
    }
    final out = await rec.endRecording().toImage(iw, ih);
    final rgba = await out.toByteData(format: ui.ImageByteFormat.rawRgba);
    src.dispose();
    out.dispose();
    if (rgba == null) return photo;
    // Encoding a JPEG is heavy: off the UI thread.
    final jpg = await compute(_encodeJpg, (rgba.buffer.asUint8List(), iw, ih));
    final dir = await getTemporaryDirectory();
    final path =
        '${dir.path}/ozily_stamped_${DateTime.now().microsecondsSinceEpoch}.jpg';
    await File(path).writeAsBytes(jpg, flush: true);
    return XFile(path, mimeType: 'image/jpeg');
  } catch (_) {
    return photo;
  }
}

Uint8List _encodeJpg((Uint8List, int, int) a) {
  final im = img.Image.fromBytes(
    width: a.$2,
    height: a.$3,
    bytes: a.$1.buffer,
    numChannels: 4,
  );
  return img.encodeJpg(im, quality: 90);
}
