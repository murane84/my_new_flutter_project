// Aluta web: remember the music folder you chose (Chrome / Edge — the File
// System Access API), so after a reload or an app update the same songs are
// there again instead of picking them all over. The folder's handle is kept in
// this browser's IndexedDB only; nothing leaves the device. Browsers without
// the API keep the old one-off pick (Flutter falls back).
(function () {
  var DB = 'aluta-music', STORE = 'dir', KEY = 'last';
  var AUDIO = /\.(mp3|wav|m4a|aac|ogg|flac)$/i;
  var files = {}; // id -> FileSystemFileHandle (this page load)

  function db() {
    return new Promise(function (res, rej) {
      var r = indexedDB.open(DB, 1);
      r.onupgradeneeded = function () { r.result.createObjectStore(STORE); };
      r.onsuccess = function () { res(r.result); };
      r.onerror = function () { rej(r.error); };
    });
  }
  function idb(mode, fn) {
    return db().then(function (d) {
      return new Promise(function (res, rej) {
        var tx = d.transaction(STORE, mode), q = fn(tx.objectStore(STORE));
        tx.oncomplete = function () { res(q && q.result); };
        tx.onerror = function () { rej(tx.error); };
      });
    });
  }
  var load = function () { return idb('readonly', function (s) { return s.get(KEY); }); };
  var save = function (h) { return idb('readwrite', function (s) { return s.put(h, KEY); }); };

  async function walk(dir, prefix, out) {
    for await (var entry of dir.values()) {
      if (entry.kind === 'directory') {
        await walk(entry, prefix + entry.name + '/', out);
      } else if (AUDIO.test(entry.name)) {
        var id = prefix + entry.name;
        files[id] = entry;
        out.push({ id: id, name: entry.name });
      }
    }
  }
  async function list(h) {
    // Songs from a folder loaded earlier may still be queued: keep their
    // handles; ids carry the folder's name so two folders never clash.
    var out = [];
    await walk(h, h.name + '/', out);
    out.sort(function (a, b) { return a.name.toLowerCase() < b.name.toLowerCase() ? -1 : 1; });
    return JSON.stringify({ name: h.name, files: out });
  }

  window.alutaMusicDirSupported = function () {
    return typeof window.showDirectoryPicker === 'function' ? 'yes' : 'no';
  };
  // Pick a folder and remember it. JSON {name, files:[{id,name}]}, or 'cancel'.
  window.alutaMusicDirPick = async function () {
    try {
      var h = await window.showDirectoryPicker({ id: 'aluta-music', mode: 'read' });
      try { await save(h); } catch (e) { /* private window: just this time */ }
      return await list(h);
    } catch (e) {
      return 'cancel';
    }
  };
  // 'none' | 'granted:<name>' | 'prompt:<name>'
  window.alutaMusicDirState = async function () {
    try {
      var h = await load();
      if (!h) return 'none';
      var p = await h.queryPermission({ mode: 'read' });
      return (p === 'granted' ? 'granted:' : 'prompt:') + h.name;
    } catch (e) {
      return 'none';
    }
  };
  // Open the remembered folder again (asks once if the browser wants it —
  // call from a tap). JSON as for pick, or 'denied' / 'none'.
  window.alutaMusicDirReopen = async function () {
    try {
      var h = await load();
      if (!h) return 'none';
      var p = await h.queryPermission({ mode: 'read' });
      if (p !== 'granted') p = await h.requestPermission({ mode: 'read' });
      if (p !== 'granted') return 'denied';
      return await list(h);
    } catch (e) {
      return 'none';
    }
  };
  window.alutaMusicDirRead = async function (id) {
    var fh = files[id];
    if (!fh) throw new Error('gone');
    var f = await fh.getFile();
    return new Uint8Array(await f.arrayBuffer());
  };
  window.alutaMusicDirForget = async function () {
    files = {};
    try { await idb('readwrite', function (s) { return s.delete(KEY); }); } catch (e) {}
    return 'ok';
  };
})();
