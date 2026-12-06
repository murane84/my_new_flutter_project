import 'music_folder_types.dart';

export 'music_folder_types.dart';

/// Native platforms don't use this (the whole web panel is web-only); folder
/// picking degrades to the normal multi-file picker.
const bool folderPickSupported = false;

Future<List<WebAudioEntry>> pickMusicFolder() async => const <WebAudioEntry>[];

Future<List<WebAudioEntry>> pickMusicFiles() async => const <WebAudioEntry>[];

/// Remembering a folder is a web (Chrome / Edge) thing.
bool get savedFolderSupported => false;

Future<SavedMusicFolder?> pickSavedFolder() async => null;

Future<(SavedFolderState, String)> savedFolderState() async =>
    (SavedFolderState.none, '');

Future<SavedMusicFolder?> reopenSavedFolder() async => null;

Future<void> forgetSavedFolder() async {}
