import 'dart:typed_data';

/// One audio file discovered from a web "folder pick". Bytes load LAZILY (only
/// when the track is actually played) so a large library never has to sit in
/// memory all at once — the browser reads each file from disk on demand.
class WebAudioEntry {
  WebAudioEntry(this.name, this.load);
  final String name;
  final Future<Uint8List> Function() load;
}

/// A music folder the browser remembers (Chrome / Edge): its name and songs.
class SavedMusicFolder {
  SavedMusicFolder(this.name, this.entries);
  final String name;
  final List<WebAudioEntry> entries;
}

/// What this browser remembers: nothing, a folder it may read now, or one it
/// needs a tap to open again (the browser asks once).
enum SavedFolderState { none, granted, needsTap }
