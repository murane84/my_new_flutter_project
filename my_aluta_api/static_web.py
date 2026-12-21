"""The web apps' files (Ozily and the admin panel), sent light.

* Text-like files (main.dart.js is over 12 MB) go gzipped, packed once and
  kept in memory until the file changes.
* A browser that already has the file gets "304, unchanged" instead of the
  whole file again. The tag is made from the CONTENT, so a server deploy that
  didn't touch the web app doesn't make everyone download it again.
"""
import gzip
import hashlib
import os
import threading

from fastapi.responses import FileResponse, Response

_PACK = {".js", ".mjs", ".json", ".css", ".html", ".wasm", ".svg", ".txt",
         ".map", ".ttf", ".otf", ".bin", ".frag", ".xml"}
_MIN = 1024
_MAX = 40 * 1024 * 1024

_lock = threading.Lock()
_tags: dict = {}    # path -> (mtime_ns, size, tag)
_packed: dict = {}  # path -> (tag, gzipped bytes)


def _tag(path: str, st) -> str:
    known = _tags.get(path)
    if known and known[0] == st.st_mtime_ns and known[1] == st.st_size:
        return known[2]
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    tag = h.hexdigest()[:32]
    _tags[path] = (st.st_mtime_ns, st.st_size, tag)
    return tag


def _gz(path: str, tag: str) -> bytes:
    with _lock:  # two people at once: packed once
        known = _packed.get(path)
        if known and known[0] == tag:
            return known[1]
        with open(path, "rb") as f:
            data = gzip.compress(f.read(), 6, mtime=0)
        _packed[path] = (tag, data)
        return data


def _takes_gzip(request) -> bool:
    for part in request.headers.get("accept-encoding", "").lower().split(","):
        name, _, q = part.partition(";")
        if name.strip() == "gzip":
            return q.replace(" ", "") not in ("q=0", "q=0.0", "q=0.00", "q=0.000")
    return False


def serve(path: str, request, *, recheck: bool) -> Response:
    """[path] as an answer to [request]. [recheck]: the browser must ask again
    each time (it then usually gets the short "unchanged")."""
    st = os.stat(path)
    can_pack = (os.path.splitext(path)[1].lower() in _PACK
                and _MIN <= st.st_size <= _MAX)
    pack = can_pack and "range" not in request.headers and _takes_gzip(request)
    tag = _tag(path, st)
    etag = f'"{tag}-gz"' if pack else f'"{tag}"'
    headers = {"ETag": etag}
    if can_pack:
        headers["Vary"] = "Accept-Encoding"
    if recheck:
        headers["Cache-Control"] = "no-cache"
    asked = [t.strip().removeprefix("W/")
             for t in request.headers.get("if-none-match", "").split(",")]
    if etag in asked:
        return Response(status_code=304, headers=headers)
    plain = FileResponse(path, headers=headers)
    if not pack:
        return plain
    headers["Content-Encoding"] = "gzip"
    return Response(_gz(path, tag), headers=headers,
                    media_type=plain.media_type)
