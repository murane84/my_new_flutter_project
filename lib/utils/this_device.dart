import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';

/// A friendly label + platform tag for THIS device — what the account's
/// Linked devices list shows for it ("Samsung SM-A546E", "Windows PC"…).
/// The web says just "web": the server names the browser itself ("Chrome on
/// Windows") from its user agent.
({String label, String platform}) describeThisDevice() {
  if (kIsWeb) return (label: 'Web browser', platform: 'web');
  switch (defaultTargetPlatform) {
    case TargetPlatform.windows:
      return (label: 'Windows PC', platform: 'windows');
    case TargetPlatform.macOS:
      return (label: 'Mac', platform: 'macos');
    case TargetPlatform.linux:
      return (label: 'Linux PC', platform: 'linux');
    case TargetPlatform.android:
      return (label: 'Android phone', platform: 'android');
    case TargetPlatform.iOS:
      return (label: 'iPhone', platform: 'ios');
    default:
      return (label: 'Computer', platform: 'desktop');
  }
}

({String label, String platform})? _named;

/// Like [describeThisDevice], with the phone's make and model when the
/// system says it (never its owner-given name). Cached.
Future<({String label, String platform})> nameThisDevice() async {
  final cached = _named;
  if (cached != null) return cached;
  var d = describeThisDevice();
  if (!kIsWeb) {
    try {
      final info = DeviceInfoPlugin();
      if (defaultTargetPlatform == TargetPlatform.android) {
        final a = await info.androidInfo;
        final brand = a.manufacturer.trim();
        final model = a.model.trim();
        final cap =
            brand.isEmpty ? '' : brand[0].toUpperCase() + brand.substring(1);
        final name = brand.isEmpty ||
                model.toLowerCase().startsWith(brand.toLowerCase())
            ? model
            : '$cap $model';
        if (name.isNotEmpty) d = (label: name, platform: d.platform);
      } else if (defaultTargetPlatform == TargetPlatform.iOS) {
        final i = await info.iosInfo;
        if (i.model.trim().isNotEmpty) {
          d = (label: i.model.trim(), platform: d.platform); // iPhone / iPad
        }
      }
    } catch (_) {}
  }
  return _named = d;
}

/// Headers that tell the server which device is signing in (each sign-in is
/// its own session in the account's Linked devices).
Future<Map<String, String>> thisDeviceHeaders() async {
  final d = await nameThisDevice();
  // (header values stay plain ASCII)
  String ascii(String s) =>
      s.replaceAll(RegExp(r'[^\x20-\x7E]'), '').trim();
  return {
    'X-Aluta-Device': ascii(d.label).isEmpty ? 'Device' : ascii(d.label),
    'X-Aluta-Platform': d.platform,
  };
}
