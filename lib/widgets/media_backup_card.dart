import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../screens/together_screen.dart';
import '../services/media_backup.dart';
import '../utils/popup_shell.dart';
import '../utils/prefs_now.dart';
import '../utils/radii.dart';
import '../utils/toast_helper.dart';

/// Backup & restore's second half: the voice notes, photos, videos, songs and
/// files of the chats ([MediaBackup]). Shows nothing until the server offers
/// it (or still keeps something for them).
class MediaBackupCard extends StatefulWidget {
  const MediaBackupCard({super.key});

  @override
  State<MediaBackupCard> createState() => _MediaBackupCardState();
}

class _MediaBackupCardState extends State<MediaBackupCard> {
  final _backup = MediaBackup.instance;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_backup.refresh());
  }

  Future<bool> _ask(String title, String text, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text(title),
          content: Text(text),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(d, true), child: Text(yes)),
          ],
        ),
      ) ==
      true;

  Future<void> _do(Future<void> Function() job, String done) async {
    setState(() => _busy = true);
    var ok = true;
    try {
      await job();
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    showToast(context,
        ok ? done : 'Couldn’t do it now — check your connection and try again',
        type: ok ? ToastType.success : ToastType.error);
  }

  Future<void> _clear(MediaBackupState s) async {
    if (!await _ask(
        'Free up space?',
        '${_files(s.leftovers)} (${bytesText(s.leftoverBytes)}) kept on the '
            'server ${s.leftovers == 1 ? 'isn’t' : 'aren’t'} in this phone’s '
            'chats any more, or can’t be opened with your recovery key. '
            'Deleting can’t be undone. If you still use Ozily on another '
            'phone, check there first.',
        'Delete them')) {
      return;
    }
    await _do(_backup.clearLeftovers, 'Space freed');
  }

  Future<void> _deleteAll(MediaBackupState s) async {
    if (!await _ask(
        'Delete what’s kept?',
        '${_files(s.files)} (${bytesText(s.used)}) will be deleted from the '
            'server. What’s on this phone stays, and your chats’ own backup '
            'stays on. This can’t be undone.',
        'Delete')) {
      return;
    }
    await _do(_backup.deleteAll, 'Deleted from the server');
  }

  Future<void> _openPlans() async {
    await showAppPopup<void>(
        context,
        TogetherScreen(
            myUserId: int.tryParse(prefsNow?.getString('my_user_id') ?? '')));
    if (!mounted) return;
    await _backup.refresh();
    unawaited(_backup.run()); // a new plan starts keeping at once
  }

  static String _files(int n) => n == 1 ? '1 file' : '$n files';

  static String _space(int mb) => mb < 0
      ? 'no limit'
      : bytesText(mb * 1024 * 1024);

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: _backup.state,
        builder: (context, s, _) {
          if (!s.known || (!s.offered && s.files == 0)) {
            return const SizedBox.shrink();
          }
          return Padding(
            padding: const EdgeInsets.only(top: 12),
            child: _card(Theme.of(context).colorScheme, s),
          );
        },
      );

  Widget _card(ColorScheme scheme, MediaBackupState s) {
    final small = TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant);
    final all = s.kinds.contains('video');
    final status = _status(s);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(Radii.lg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Icon(all ? Icons.photo_library_rounded : Icons.mic_rounded,
                color: scheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                  all
                      ? 'Voice notes, photos, videos, songs and files'
                      : 'Voice notes',
                  style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
            if (MediaBackup.here && s.offered)
              Switch(
                value: s.on,
                onChanged: _busy ? null : _backup.setOn,
              ),
          ]),
          const SizedBox(height: 4),
          Text(
            !MediaBackup.here
                ? (s.files > 0
                    ? 'Your phone keeps these on the server. Here, one that '
                        'Ozily’s server already let go of opens from there.'
                    : 'Turn this on in Ozily on your phone: it keeps them on '
                        'the server, locked with your recovery key.')
                : s.on
                    ? 'What’s in your chats is kept on the server, locked on this '
                        'phone with your recovery key. A video, song or file is '
                        'kept once you’ve sent it or opened it here.'
                    : 'Keep them on the server too, locked on this phone with '
                        'your recovery key — we can’t open them. Off until you '
                        'turn it on.',
            style: small,
          ),
          if (s.on || s.files > 0) ...[
            const SizedBox(height: 12),
            _bar(scheme, s),
          ],
          if (status != null) ...[
            const SizedBox(height: 8),
            Text(status, style: small),
          ],
          if (s.on)
            // (Its own Material: the card's colour would hide the tap.)
            Material(
              type: MaterialType.transparency,
              child: SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('Use mobile data too'),
                value: _backup.onMobileData,
                onChanged: _busy
                    ? null
                    : (v) async {
                        await _backup.setMobileData(v);
                        if (mounted) setState(() {});
                      },
              ),
            ),
          if (MediaBackup.here && s.offered) ..._offer(scheme, s),
          if (MediaBackup.here && s.leftovers > 0 && s.working == null)
            TextButton(
              onPressed: _busy ? null : () => _clear(s),
              child: Text('Free up ${bytesText(s.leftoverBytes)}'),
            ),
          if (MediaBackup.here && s.files > 0)
            TextButton(
              onPressed: _busy ? null : () => _deleteAll(s),
              child: const Text('Delete what’s kept'),
            ),
        ],
      ),
    );
  }

  Widget _bar(ColorScheme scheme, MediaBackupState s) {
    final part = s.limit <= 0 ? 0.0 : (s.used / s.limit).clamp(0.0, 1.0);
    final full = s.limit > 0 && part >= 0.95;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (s.limit > 0)
          ClipRRect(
            borderRadius: BorderRadius.circular(Radii.sm),
            child: LinearProgressIndicator(
              value: part,
              minHeight: 7,
              color: full ? scheme.error : scheme.primary,
              backgroundColor: scheme.surfaceContainerHighest,
            ),
          ),
        const SizedBox(height: 5),
        Text(
          s.limit < 0
              ? '${bytesText(s.used)} kept'
              : '${bytesText(s.used)} of ${bytesText(s.limit)} used',
          style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface),
        ),
      ],
    );
  }

  String? _status(MediaBackupState s) {
    if (s.working != null) return s.working;
    if (s.otherKey) {
      return 'These were kept with another recovery key, so this phone can’t '
          'open them or add to them. Restore with that key, or free up the '
          'space to start again.';
    }
    if (!s.on) {
      return s.files > 0 && MediaBackup.here
          ? '${_files(s.files)} kept from before. New ones aren’t added while '
              'this is off.'
          : null;
    }
    final lines = [
      if (s.waitingSpace > 0)
        '${_files(s.waitingSpace)} waiting for space. Nothing kept is deleted.',
      if (s.waitingNet > 0)
        _backup.onMobileData
            ? '${_files(s.waitingNet)} waiting for a connection.'
            : '${_files(s.waitingNet)} waiting for Wi-Fi.',
    ];
    if (lines.isNotEmpty) return lines.join('\n');
    return s.files > 0 ? '${_files(s.files)} kept.' : null;
  }

  /// What the next plan would keep — only when it would help them now.
  List<Widget> _offer(ColorScheme scheme, MediaBackupState s) {
    final o = s.offer;
    if (o == null) return const [];
    final more = o['all'] == true && !s.kinds.contains('video');
    final tight = s.limit > 0 && s.used >= s.limit * 0.8;
    if (!more && !tight && s.waitingSpace == 0) return const [];
    final price = NumberFormat.decimalPattern()
        .format((o['price_tzs'] as num?)?.toInt() ?? 0);
    final mb = (o['mb'] as num?)?.toInt() ?? 0;
    return [
      const SizedBox(height: 10),
      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFF6D77A).withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(Radii.md),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              more && s.onlyHere > 0
                  ? '${_files(s.onlyHere)} (${bytesText(s.onlyHereBytes)}) of '
                      'photos, videos, songs and files are only on this phone'
                  : more
                      ? 'Keep your photos, videos, songs and files too'
                      : 'More room for your memories',
              style: TextStyle(
                  fontWeight: FontWeight.w700, color: scheme.onSurface),
            ),
            const SizedBox(height: 4),
            Text(
              '${o['name']}: ${_space(mb)}${more ? ' for all of them' : ''}, '
              'TZS $price a month. If the plan ends, everything kept stays and '
              'can still be restored.',
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonal(
                onPressed: _busy ? null : _openPlans,
                child: const Text('See plans'),
              ),
            ),
          ],
        ),
      ),
    ];
  }
}
