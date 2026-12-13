import 'dart:async';
import 'dart:io' show File, Platform;

import 'package:camera/camera.dart';
import 'package:geolocator/geolocator.dart' show Geolocator;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import '../../utils/motion.dart';
import '../../utils/radii.dart';
import '../../utils/toast_helper.dart';
import 'photo_stamp.dart';

/// What a camera capture produced: the file plus whether it is a video (so the
/// caller can route a recorded clip through the video pipeline and a still
/// through the image pipeline).
class CaptureResult {
  final XFile file;
  final bool isVideo;

  /// Several photos taken in one go ([captureMedia] with multiShot): all
  /// of them, in order ([file] is the first). Empty for a single capture.
  final List<XFile> photos;
  const CaptureResult(this.file, {required this.isVideo, this.photos = const []});
}

/// Open the in-app camera and let the user take a PHOTO or record a VIDEO.
///
/// A single camera screen is used on every platform now (mobile included), so
/// the Photo/Video toggle and the press-and-hold-to-record shortcut behave the
/// same everywhere. (The old build used the OS camera via image_picker on
/// mobile, which can only ever return a still — it has no record control.)
///
/// Returns null if the user backs out or the camera can't be opened; in the
/// latter case a cause-specific toast is shown first:
///   • web over http → asks for a secure (https) connection,
///   • permission blocked → asks to allow camera/microphone access,
///   • camera busy / genuinely absent → says exactly that.
Future<CaptureResult?> captureMedia(
  BuildContext context, {
  bool allowVideo = true,
  Duration? maxVideoDuration,
  bool multiShot = false,
}) async {
  // The browser camera API only exists in a secure context (https/localhost).
  if (kIsWeb && !_webSecureContext()) {
    _camToast(context,
        'The camera needs a secure (https) connection to work in the browser.');
    return null;
  }
  List<CameraDescription> cameras = const [];
  try {
    cameras = await availableCameras();
  } catch (e) {
    if (context.mounted) _camToast(context, cameraErrorMessage(e));
    return null;
  }
  if (cameras.isEmpty) {
    if (context.mounted) {
      _camToast(context, 'No camera was found on this device.');
    }
    return null;
  }
  if (!context.mounted) return null;
  return Navigator.push<CaptureResult?>(
    context,
    MaterialPageRoute(
      builder: (_) => CameraCaptureScreen(
        cameras: cameras,
        allowVideo: allowVideo,
        maxVideoDuration: maxVideoDuration,
        multiShot: multiShot,
      ),
    ),
  );
}

/// Backwards-compatible photo-only entry point (returns just the still).
Future<XFile?> capturePhoto(
  BuildContext context, {
  int imageQuality = 90,
  double? maxWidth,
}) async {
  final r = await captureMedia(context, allowVideo: false);
  return r?.file;
}

/// True when the current web page is a secure context (https, or localhost),
/// which the browser requires before it exposes any camera. `Uri.base` is the
/// page URL on web.
bool _webSecureContext() {
  final u = Uri.base;
  return u.scheme == 'https' || u.host == 'localhost' || u.host == '127.0.0.1';
}

void _camToast(BuildContext context, String msg) {
  // The app's own toast, like everywhere else (was a Material snackbar).
  showToast(context, msg, type: ToastType.error);
}

/// A friendly, cause-specific message for a camera failure — so the UI never
/// says "no camera" when the real problem is a blocked permission, an insecure
/// (http) page, or the camera being in use elsewhere.
String cameraErrorMessage(Object? e) {
  final s = e.toString().toLowerCase();
  if (s.contains('notallowed') ||
      s.contains('denied') ||
      s.contains('permission')) {
    return 'Camera/microphone access is blocked. Allow access in your '
        'browser/system settings, then try again.';
  }
  if (s.contains('notreadable') ||
      s.contains('in use') ||
      s.contains('trackstart')) {
    return 'The camera is in use by another app. Close it and try again.';
  }
  if (s.contains('securi') ||
      s.contains('mediadevices') ||
      s.contains('notsupported') ||
      s.contains('not supported')) {
    return 'The camera needs a secure (https) connection to work in the browser.';
  }
  if (s.contains('notfound') ||
      s.contains('no camera') ||
      s.contains('not found')) {
    return 'No camera was found on this device.';
  }
  return 'Couldn’t open the camera. Please try again.';
}

/// In-app camera with a Photo/Video toggle. Tap the shutter for a photo; switch
/// to Video and tap to start/stop recording. On mobile you can also press and
/// hold the shutter to record for as long as you hold it (release to stop) —
/// a quick shortcut that doesn't need the toggle. Returns a [CaptureResult].
class CameraCaptureScreen extends StatefulWidget {
  final List<CameraDescription> cameras;
  final bool allowVideo;
  final Duration? maxVideoDuration;

  /// Keep shooting: each photo joins a strip at the bottom, and Done sends
  /// them all together (one album in a chat). A video still ends it at once
  /// (only before the first photo).
  final bool multiShot;

  const CameraCaptureScreen({
    super.key,
    required this.cameras,
    this.allowVideo = true,
    this.maxVideoDuration,
    this.multiShot = false,
  });

  @override
  State<CameraCaptureScreen> createState() => _CameraCaptureScreenState();
}

class _CameraCaptureScreenState extends State<CameraCaptureScreen>
    with WidgetsBindingObserver {
  CameraController? _controller;
  Future<void>? _init;
  int _camIndex = 0;

  bool _busy = false; // taking a photo / switching camera
  bool _videoMode = false; // Photo (false) vs Video (true)
  bool _recording = false;
  bool _holdRecording = false; // started via press-and-hold on the shutter

  Timer? _ticker;
  Duration _elapsed = Duration.zero;

  // Multi-shot: the photos taken so far, and a moment's white flash per shot.
  final List<XFile> _shots = [];
  bool _flash = false;
  static const int _maxShots = 30;

  bool get _isMobile =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  // The stamp written on photos (each part the user's choice), and where
  // the phone is, found once and kept a couple of minutes.
  StampChoice _stamp = StampChoice();
  String _name = '';
  String? _place;
  DateTime? _placeAt;
  bool _placeBusy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _setController(0);
    StampChoice.load().then((c) async {
      final n = await stampName();
      if (!mounted) return;
      setState(() {
        _stamp = c;
        _name = n;
      });
      // Only when location is already on: never a prompt on opening.
      if (c.place) _refreshPlace(quiet: true);
    });
  }

  /// Leaving for the phone's settings (to turn location on) and coming
  /// back: the camera is let go while away and opened again on return.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final c = _controller;
    if (state == AppLifecycleState.paused) {
      if (c == null || _recording) return;
      setState(() => _controller = null);
      c.dispose();
    } else if (state == AppLifecycleState.resumed && _controller == null) {
      setState(() => _setController(_camIndex));
    }
  }

  /// Where the phone is, for the stamp. [quiet]: never asks to turn
  /// location on (just skips when it's off).
  Future<void> _refreshPlace({bool quiet = false}) async {
    if (!_isMobile) return;
    // A quiet look already running: wait for it rather than skipping, so
    // turning the switch on never reads "location is off" by mistake.
    while (_placeBusy) {
      if (quiet || !mounted) return;
      await Future.delayed(const Duration(milliseconds: 200));
    }
    _placeBusy = true;
    try {
      if (quiet && !await Geolocator.isLocationServiceEnabled()) return;
      if (!mounted) return;
      final p = await stampPlace(context,
          stillWanted: () => mounted && _stamp.place, ask: !quiet);
      if (!mounted) return;
      setState(() {
        _place = p;
        _placeAt = p == null ? null : DateTime.now();
      });
    } finally {
      _placeBusy = false;
    }
  }

  List<String> _stampLines(DateTime at) => [
        if (_stamp.time) stampTime(at),
        if (_stamp.place && _place != null) _place!,
        if (_stamp.name && _name.isNotEmpty) _name,
      ];

  /// The photo with the chosen stamp written on it (or as it was).
  Future<XFile> _applyStamp(XFile file) async {
    if (!_stamp.any) return file;
    final lines = _stampLines(DateTime.now());
    final out = await stampPhoto(file, lines);
    // Moved on? Find the place again for the next photo.
    final at = _placeAt;
    if (_stamp.place &&
        (at == null ||
            DateTime.now().difference(at) > const Duration(minutes: 2))) {
      _refreshPlace(quiet: true);
    }
    return out;
  }

  /// The stamp's choices: date and time, place, my name — each off until
  /// turned on.
  Future<void> _stampSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, setSheet) {
          void change(VoidCallback f) {
            setState(f);
            setSheet(() {});
            _stamp.save();
          }

          return SafeArea(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text('Write on my photos',
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.schedule_rounded),
                title: const Text('Date and time'),
                subtitle: Text(stampTime(DateTime.now())),
                value: _stamp.time,
                onChanged: (v) => change(() => _stamp.time = v),
              ),
              if (_isMobile)
                SwitchListTile(
                  secondary: const Icon(Icons.place_rounded),
                  title: const Text('Where it was taken'),
                  subtitle: Text(_placeBusy
                      ? 'Finding where you are…'
                      : _place ?? 'Turns location on if it’s off'),
                  value: _stamp.place,
                  onChanged: (v) async {
                    change(() => _stamp.place = v);
                    if (!v) return;
                    setSheet(() {});
                    await _refreshPlace();
                    if (!mounted) return;
                    if (_place == null) {
                      // Location stayed off or wasn't allowed: no place.
                      change(() => _stamp.place = false);
                      _camToast(context,
                          'Location is off, so the place isn’t written');
                    } else {
                      setSheet(() {});
                    }
                  },
                ),
              SwitchListTile(
                secondary: const Icon(Icons.badge_outlined),
                title: const Text('My name'),
                subtitle: Text(_name.isEmpty ? 'Your name in Ozily' : _name),
                value: _stamp.name,
                onChanged: _name.isEmpty
                    ? null
                    : (v) => change(() => _stamp.name = v),
              ),
              const SizedBox(height: 8),
            ]),
          );
        },
      ),
    );
  }

  void _setController(int index) {
    final old = _controller;
    final c = CameraController(
      widget.cameras[index],
      ResolutionPreset.high,
      // Audio is only needed for video; requesting it when we can record keeps
      // clips with sound. Photo-only launches skip the mic entirely.
      enableAudio: widget.allowVideo,
    );
    _controller = c;
    _camIndex = index;
    _init = c.initialize();
    old?.dispose();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  void _startTicker() {
    _elapsed = Duration.zero;
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _elapsed += const Duration(seconds: 1));
      final max = widget.maxVideoDuration;
      if (max != null && _elapsed >= max) _stopRecording();
    });
  }

  Future<void> _takePhoto() async {
    final c = _controller;
    if (c == null || _busy || _recording) return;
    setState(() => _busy = true);
    try {
      await _init;
      var file = await c.takePicture();
      if (!mounted) return;
      // The chosen stamp (date and time, place, name) written on it.
      file = await _applyStamp(file);
      if (!mounted) return;
      if (widget.multiShot) {
        setState(() {
          _shots.add(file);
          _busy = false;
          _flash = true;
        });
        Future.delayed(const Duration(milliseconds: 120), () {
          if (mounted) setState(() => _flash = false);
        });
        if (_shots.length >= _maxShots) _finishShots();
        return;
      }
      Navigator.pop(context, CaptureResult(file, isVideo: false));
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _camToast(context, cameraErrorMessage(e));
    }
  }

  Future<void> _startRecording() async {
    final c = _controller;
    if (c == null || _recording || _busy) return;
    try {
      await _init;
      await c.startVideoRecording();
      if (!mounted) return;
      setState(() => _recording = true);
      _startTicker();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _recording = false;
        _holdRecording = false;
      });
      _camToast(context, cameraErrorMessage(e));
    }
  }

  Future<void> _stopRecording() async {
    final c = _controller;
    if (c == null || !_recording) return;
    _ticker?.cancel();
    try {
      final file = await c.stopVideoRecording();
      if (!mounted) return;
      Navigator.pop(context, CaptureResult(file, isVideo: true));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _recording = false;
        _holdRecording = false;
      });
      _camToast(context, cameraErrorMessage(e));
    }
  }

  void _finishShots() {
    if (_shots.isEmpty) return;
    Navigator.pop(
        context,
        CaptureResult(_shots.first,
            isVideo: false, photos: List<XFile>.of(_shots)));
  }

  /// Back with photos taken: keep them or throw them away.
  Future<bool> _confirmLeave() async {
    if (_shots.isEmpty) return true;
    final r = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(_shots.length == 1
            ? 'Send the photo you took?'
            : 'Send the ${_shots.length} photos you took?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d, 'discard'),
              child: const Text('Discard')),
          FilledButton(
              onPressed: () => Navigator.pop(d, 'keep'),
              child: const Text('Send')),
        ],
      ),
    );
    if (r == 'keep') {
      _finishShots();
      return false;
    }
    return r == 'discard';
  }

  // Shutter tap: photo in Photo mode, start/stop in Video mode.
  void _onShutterTap() {
    if (_holdRecording) return; // a hold just ended; ignore the trailing tap
    if (_videoMode) {
      if (_recording) {
        _stopRecording();
      } else {
        _startRecording();
      }
    } else {
      _takePhoto();
    }
  }

  // Press-and-hold shortcut (mobile): record while held, stop on release.
  void _onShutterHoldStart() {
    if (!_isMobile || !widget.allowVideo || _recording || _shots.isNotEmpty) {
      return;
    }
    _holdRecording = true;
    _startRecording();
  }

  void _onShutterHoldEnd() {
    if (!_holdRecording) return;
    _stopRecording();
    // Clear the flag after this frame so the trailing onTap is ignored.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _holdRecording = false;
    });
  }

  Future<void> _flipCamera() async {
    if (widget.cameras.length < 2 || _busy || _recording) return;
    setState(() => _busy = true);
    try {
      _setController((_camIndex + 1) % widget.cameras.length);
      await _init;
    } catch (_) {/* ignore and keep current */} finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _shots.isEmpty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        // (The State's own context: the builder's one is a different object.)
        if (await _confirmLeave() && mounted) Navigator.of(this.context).pop();
      },
      child: _scaffold(context),
    );
  }

  Widget _scaffold(BuildContext context) {
    final canVideo = widget.allowVideo && _shots.isEmpty;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(_videoMode
            ? 'Record a video'
            : widget.multiShot
                ? (_shots.isEmpty
                    ? 'Take photos'
                    : '${_shots.length} photo${_shots.length == 1 ? '' : 's'}')
                : 'Take a photo'),
        actions: [
          // What's written on the photo (time, place, name): lit when on.
          // (Phones and computers: the browser keeps photos as they are.)
          if (!_videoMode && !kIsWeb)
            IconButton(
              tooltip: 'Write on my photos: time, place, name',
              onPressed: (_busy || _recording) ? null : _stampSheet,
              icon: Icon(Icons.edit_calendar_rounded,
                  color: _stamp.any ? const Color(0xFFFFC857) : null),
            ),
          if (widget.cameras.length > 1)
            IconButton(
              tooltip: 'Flip camera',
              onPressed: (_busy || _recording) ? null : _flipCamera,
              icon: const Icon(Icons.flip_camera_ios_rounded),
            ),
        ],
      ),
      body: FutureBuilder<void>(
        future: _init,
        builder: (ctx, snap) {
          if (_controller == null ||
              snap.connectionState != ConnectionState.done) {
            return const Center(
                child: CircularProgressIndicator(color: Colors.white));
          }
          if (snap.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 28),
                child: Text(
                  cameraErrorMessage(snap.error),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white70),
                ),
              ),
            );
          }
          return Stack(
            alignment: Alignment.bottomCenter,
            children: [
              Center(child: CameraPreview(_controller!)),
              // A soft white blink: the shot is in.
              IgnorePointer(
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 120),
                  opacity: _flash ? 0.55 : 0,
                  child: const ColoredBox(
                      color: Colors.white, child: SizedBox.expand()),
                ),
              ),

              // What will be written on the photo, shown on the live picture.
              if (_stamp.any && !_videoMode && !kIsWeb)
                Positioned(
                  left: 14,
                  top: 14,
                  child: IgnorePointer(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.black45,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final l in _stampLines(DateTime.now()))
                            Text(l,
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 12)),
                          if (_stamp.place && _place == null)
                            Text(
                                _placeBusy
                                    ? 'Finding the place…'
                                    : 'Place: location is off',
                                style: const TextStyle(
                                    color: Colors.white70, fontSize: 11)),
                        ],
                      ),
                    ),
                  ),
                ),

              // Recording indicator (red dot + elapsed time).
              if (_recording)
                Positioned(
                  top: 16,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(Radii.xl),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 10,
                          height: 10,
                          decoration: const BoxDecoration(
                            color: Colors.redAccent,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(_fmt(_elapsed),
                            style: const TextStyle(color: Colors.white)),
                      ],
                    ),
                  ),
                ),

              // Controls: mode toggle + shutter.
              Padding(
                padding: const EdgeInsets.only(bottom: 28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (canVideo && !_recording) _modeToggle(),
                    if (canVideo && !_recording)
                      const SizedBox(height: 16),
                    if (_isMobile && canVideo && !_recording)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 10),
                        child: Text('Hold to record',
                            style: TextStyle(
                                color: Colors.white54, fontSize: 12)),
                      ),
                    // Multi-shot: the strip of photos so far · shutter ·
                    // Done (N).
                    if (widget.multiShot)
                      SizedBox(
                        width: double.infinity,
                        child: Stack(alignment: Alignment.center, children: [
                          _shutter(),
                          if (_shots.isNotEmpty)
                            Positioned(left: 16, child: _shotStack()),
                          if (_shots.isNotEmpty)
                            Positioned(
                              right: 16,
                              child: FilledButton.icon(
                                onPressed: _busy ? null : _finishShots,
                                icon: const Icon(Icons.send_rounded, size: 18),
                                label: Text('Done · ${_shots.length}'),
                              ),
                            ),
                        ]),
                      )
                    else
                      _shutter(),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// The latest photos, fanned a little; tap to take the last one back.
  Widget _shotStack() {
    final last = _shots.last;
    return Tooltip(
      message: 'Remove the last photo',
      child: GestureDetector(
        onTap: () => setState(() => _shots.removeLast()),
        child: Stack(clipBehavior: Clip.none, children: [
          if (_shots.length > 1)
            Transform.rotate(
              angle: -0.12,
              child: Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(Radii.md),
                ),
              ),
            ),
          ClipRRect(
            borderRadius: BorderRadius.circular(Radii.md),
            child: Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white, width: 2),
                borderRadius: BorderRadius.circular(Radii.md),
              ),
              child: kIsWeb
                  ? Image.network(last.path, fit: BoxFit.cover)
                  : Image.file(File(last.path),
                      fit: BoxFit.cover, cacheWidth: 240),
            ),
          ),
          Positioned(
            right: -6,
            top: -6,
            child: Container(
              width: 20,
              height: 20,
              decoration: const BoxDecoration(
                  color: Colors.black87, shape: BoxShape.circle),
              child: const Icon(Icons.close_rounded,
                  size: 13, color: Colors.white),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _modeToggle() {
    Widget chip(String label, bool selected, VoidCallback onTap) => InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(Radii.xl),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Text(
              label,
              style: TextStyle(
                color: selected ? Colors.amber : Colors.white70,
                fontWeight: selected ? FontWeight.bold : FontWeight.w500,
                letterSpacing: 0.5,
              ),
            ),
          ),
        );
    return Container(
      decoration: BoxDecoration(
        color: Colors.black38,
        borderRadius: BorderRadius.circular(Radii.xl),
      ),
      padding: const EdgeInsets.all(4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          chip('PHOTO', !_videoMode, () {
            if (_busy) return;
            setState(() => _videoMode = false);
          }),
          chip('VIDEO', _videoMode, () {
            if (_busy) return;
            setState(() => _videoMode = true);
          }),
        ],
      ),
    );
  }

  Widget _shutter() {
    final recording = _recording;
    return GestureDetector(
      onTap: _busy ? null : _onShutterTap,
      onLongPressStart: (_) => _onShutterHoldStart(),
      onLongPressEnd: (_) => _onShutterHoldEnd(),
      child: Container(
        width: 78,
        height: 78,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
              color: recording ? Colors.redAccent : Colors.white, width: 4),
        ),
        child: Center(
          child: _busy
              ? const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Colors.white),
                )
              : AnimatedContainer(
                  duration: Motion.quick,
                  width: recording ? 30 : 60,
                  height: recording ? 30 : 60,
                  decoration: BoxDecoration(
                    color: (_videoMode || recording)
                        ? Colors.redAccent
                        : Colors.white,
                    borderRadius: BorderRadius.circular(recording ? 6 : 40),
                  ),
                ),
        ),
      ),
    );
  }
}
