"""App releases outside the Play Store: the download page, the "is there a
newer build?" check the Android app makes, and the uploader I publish with.

Files live on the Railway VOLUME (RAILWAY_VOLUME_MOUNT_PATH, e.g. /data),
never in Postgres (47 test APKs in media_assets once crashed it — see
storage-policy). One file per platform; a new upload replaces the old one,
so storage stays flat and the download links never change.

  GET  /download                  public page (phone-friendly)
  GET  /download/aluta.apk        the APK (also /downloads/aluta.apk)
  GET  /app/latest?platform=…     {"version","build","notes","size",…}
  GET  /admin/release             uploader page (needs RELEASE_KEY)
  POST /admin/release             multipart: key, platform, version, build,
                                  notes, min_build, channel, name, story, file
  POST /admin/release/promote     key header; platform → the beta build
                                  becomes the public one
  GET  /app/story?version=…       a release's name + story ("What's new")

Two channels (brand strategy: the beta circle lives with a build first, the
public gets it later). A beta publish goes to releases/beta/ and reaches only
members of the beta circle (users.beta_circle, set in the admin panel): their
/app/latest and socket `app_versions` show it, its files download only for
them. Everyone else keeps the public build until it's promoted.
"""
from __future__ import annotations

import asyncio
import hashlib
import hmac
import html
import json
import os
import re
import tempfile
import threading
from datetime import datetime, timezone

import shutil

from fastapi import (APIRouter, Depends, File, Form, HTTPException, Request,
                     UploadFile)
from fastapi.responses import FileResponse, HTMLResponse
from pydantic import BaseModel

router = APIRouter(tags=["Releases"])

# One file per slot; publishing replaces it, so the volume never piles up.
#   android            arm64 APK (--split-per-abi) — almost every phone
#   android-universal  universal APK — older / 32-bit phones
#   windows            the Windows app, zipped
PLATFORMS = {
    "android": "aluta.apk",
    "android-universal": "aluta-universal.apk",
    "windows": "aluta-windows.zip",
}
_MIME = {
    "android": "application/vnd.android.package-archive",
    "android-universal": "application/vnd.android.package-archive",
    "windows": "application/zip",
}
MAX_BYTES = 200 * 1024 * 1024  # 200 MB — an arm64 APK is ~30 MB


CHANNELS = ("public", "beta")


def _dir(channel: str = "public") -> str:
    base = os.getenv("RAILWAY_VOLUME_MOUNT_PATH") or os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "_releases_local")
    d = os.path.join(base, "releases")
    if channel == "beta":
        d = os.path.join(d, "beta")
    os.makedirs(d, exist_ok=True)
    return d


def _on_volume() -> bool:
    return bool(os.getenv("RAILWAY_VOLUME_MOUNT_PATH"))


def _meta_path(platform: str, channel: str = "public") -> str:
    return os.path.join(_dir(channel), f"{platform}.json")


def _meta(platform: str, channel: str = "public") -> dict | None:
    try:
        with open(_meta_path(platform, channel), encoding="utf-8") as f:
            data = json.load(f)
        if os.path.isfile(os.path.join(_dir(channel), PLATFORMS[platform])):
            return data
    except Exception:
        pass
    return None


# ── The beta circle ──────────────────────────────────────────────────────────

def is_beta(uid) -> bool:
    """Is this user in the beta circle? (False on any doubt.)"""
    if not uid:
        return False
    try:
        from database import SessionLocal
        from models import User
        db = SessionLocal()
        try:
            u = db.query(User.beta_circle).filter(User.id == int(uid)).first()
            return bool(u and u[0])
        finally:
            db.close()
    except Exception:
        return False


def beta_ids() -> set[int]:
    """Everyone in the beta circle (one query)."""
    try:
        from database import SessionLocal
        from models import User
        db = SessionLocal()
        try:
            return {r[0] for r in db.query(User.id).filter(
                User.beta_circle.is_(True)).all()}
        finally:
            db.close()
    except Exception:
        return set()


def _beta_ahead(platform: str) -> dict | None:
    """The beta build for [platform] while it's newer than the public one."""
    b = _meta(platform, "beta")
    if not b:
        return None
    p = _meta(platform)
    try:
        if p and int(b.get("build") or 0) <= int(p.get("build") or 0):
            return None
    except (TypeError, ValueError):
        return None
    return b


def _meta_for(platform: str, beta: bool) -> tuple[dict | None, str]:
    """What this person should see for [platform]: (meta, channel)."""
    if beta:
        b = _beta_ahead(platform)
        if b:
            return b, "beta"
    return _meta(platform), "public"


def _uid_from(request: Request) -> int | None:
    """The signed-in caller, if the request carries a valid token (the
    update check works signed out too — it then sees the public build)."""
    auth_h = request.headers.get("authorization", "")
    tok = auth_h[7:].strip() if auth_h.lower().startswith("bearer ") else ""
    if not tok:
        return None
    try:
        from auth import _resolve_user_from_token
        from database import SessionLocal
        db = SessionLocal()
        try:
            return _resolve_user_from_token(tok, db).id
        finally:
            db.close()
    except Exception:
        return None


def _key_ok(key: str) -> bool:
    want = os.getenv("RELEASE_KEY") or os.getenv("UPLOAD_KEY") or ""
    return bool(want) and hmac.compare_digest(key.encode(), want.encode())


# Wrong keys: 5 per address per 15 min, 30 overall per hour → 429.
_fails: dict[str, list[float]] = {}


def _ip(request) -> str:
    # Railway appends the real client to X-Forwarded-For: take the LAST
    # entry (the first ones can be typed by anyone).
    xff = request.headers.get("x-forwarded-for", "")
    return (xff.split(",")[-1].strip() if xff else
            (request.client.host if request.client else "?"))


def _locked(ip: str, now: float) -> bool:
    for k, win, cap in ((ip, 900, 5), ("*", 3600, 30)):
        _fails[k] = [t for t in _fails.get(k, []) if now - t < win]
        if len(_fails[k]) >= cap:
            return True
    return False


def _refuse(request, sized: bool = True):
    """Why this upload may not even be read (a response), or None."""
    import time
    from fastapi.responses import JSONResponse
    now = time.time()
    ip = _ip(request)
    if _locked(ip, now):
        return JSONResponse({"detail": "Too many wrong keys — try later"},
                            status_code=429)
    if not _key_ok(request.headers.get("x-release-key", "")):
        _fails.setdefault(ip, []).append(now)
        _fails.setdefault("*", []).append(now)
        return JSONResponse({"detail": "Wrong key"}, status_code=403)
    if not sized:
        return None
    try:
        size = int(request.headers.get("content-length", ""))
    except ValueError:
        return JSONResponse({"detail": "Content-Length needed"},
                            status_code=411)
    if size > MAX_BYTES + 1024 * 1024:
        return JSONResponse({"detail": "File too large"}, status_code=413)
    return None


class GuardUpload:
    """POST /admin/release: the key must come as an X-Release-Key header
    and the body must declare a sane size — both checked before a byte
    of the upload is read; wrong keys are throttled. Plain ASGI and only
    for that one path: every other request (downloads, media streams,
    websockets) passes straight through, untouched."""

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if (scope["type"] == "http" and scope["method"] == "POST"
                and scope["path"].rstrip("/") == "/admin/release"):
            from starlette.requests import Request
            resp = _refuse(Request(scope))
            if resp is not None:
                await resp(scope, receive, send)
                return
        await self.app(scope, receive, send)


# ── Public ────────────────────────────────────────────────────────────────────

# `flutter build apk --split-per-abi` gives each APK its own Android
# versionCode: ABI × 1000 + build (arm64-v8a = 2) — the 1.0.6 arm64 APK is
# 2007, not 7. Phones compare THAT number, so what we tell them must be in
# the same space, or every arm64 phone thinks it's ahead ("latest") forever.
# The universal APK keeps the plain build; Windows / web too.
_ABI_BASE = {"android": 2000}


def _vc(slot: str, build) -> int:
    try:
        b = int(build or 0)
    except (TypeError, ValueError):
        return 0
    base = _ABI_BASE.get(slot, 0)
    return base + b if 0 < b < 1000 else b


def _public(slot: str, m: dict) -> dict:
    out = dict(m)
    out["build"] = _vc(slot, m.get("build"))
    if m.get("min_build"):
        out["min_build"] = _vc(slot, m.get("min_build"))
    return out


@router.get("/app/latest")
def latest(request: Request, platform: str = "android"):
    """What the app compares its own build number with. A member of the beta
    circle (signed-in request) sees the beta build while it's ahead."""
    if platform not in PLATFORMS:
        raise HTTPException(status_code=404, detail="Unknown platform")
    m, channel = _meta_for(platform, is_beta(_uid_from(request)))
    if m is None:
        raise HTTPException(status_code=404, detail="No release yet")
    where = "/download/beta/" if channel == "beta" else "/download/"
    return {**_public(platform, m), "channel": channel,
            "url": f"{where}{PLATFORMS[platform]}"}


@router.get("/app/story")
def release_story(version: str = ""):
    """A release's name and short story, for the once-after-updating "What's
    new" moment: the published build of that version (public or beta), else
    the history. {} when it has none (a fix-only release)."""
    v = (version or "").strip()[:32]
    if not v:
        return {}
    found = []
    for ch in CHANNELS:
        for slot in ("android", "windows"):
            m = _meta(slot, ch)
            if m and m.get("version") == v:
                found.append(m)
    found += [h for h in _history() if h.get("version") == v]
    for m in found:
        if (m.get("name") or "").strip():
            return {"version": v, "name": m.get("name"),
                    "story": m.get("story") or "", "notes": m.get("notes") or ""}
    return {}


def _serve(platform: str, channel: str = "public"):
    path = os.path.join(_dir(channel), PLATFORMS[platform])
    if not os.path.isfile(path):
        raise HTTPException(status_code=404, detail="Not published yet")
    m = _meta(platform, channel) or {}
    v = m.get("version")
    # A versioned file name in the browser's download list, under the app's
    # name (the stored file and its address keep "aluta", which links and
    # older apps use).
    stem, ext = os.path.splitext(PLATFORMS[platform])
    stem = stem.replace("aluta", "ozily", 1)
    name = f"{stem}-{v}{ext}" if v else f"{stem}{ext}"
    resp = FileResponse(path, media_type=_MIME[platform], filename=name)
    resp.headers["Cache-Control"] = "no-cache"
    return resp


@router.get("/download/aluta.apk", include_in_schema=False)
@router.get("/downloads/aluta.apk", include_in_schema=False)  # old links
def download_apk():
    return _serve("android")


# The short film on the download page (Ozily in 60 seconds) and its still.
# Shipped with the server (assets/promo), not with a release; the browser
# fetches it only when someone taps play (preload="none" on the page).
_PROMO = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                      "assets", "promo")


def _promo(name: str, mime: str):
    path = os.path.join(_PROMO, name)
    if not os.path.isfile(path):
        raise HTTPException(status_code=404, detail="Not here")
    resp = FileResponse(path, media_type=mime)
    resp.headers["Cache-Control"] = "public, max-age=86400"
    return resp


@router.get("/download/ozily-ad.mp4", include_in_schema=False)
def promo_video():
    return _promo("ozily-ad.mp4", "video/mp4")


@router.get("/download/ozily-ad-poster.jpg", include_in_schema=False)
def promo_poster():
    return _promo("ozily-ad-poster.jpg", "image/jpeg")


@router.get("/download/aluta-universal.apk", include_in_schema=False)
def download_universal():
    return _serve("android-universal")


def _beta_user(request: Request, token: str = ""):
    """The beta files are for the beta circle only (token as a header, or
    ?token= for a browser)."""
    uid = _uid_from(request)
    if uid is None and token:
        try:
            from auth import _resolve_user_from_token
            from database import SessionLocal
            db = SessionLocal()
            try:
                uid = _resolve_user_from_token(token, db).id
            finally:
                db.close()
        except Exception:
            uid = None
    if not is_beta(uid):
        raise HTTPException(status_code=403,
                            detail="This build is for the beta circle")


@router.get("/download/beta/{name}", include_in_schema=False)
def download_beta(name: str, request: Request, token: str = ""):
    _beta_user(request, token)
    slot = next((s for s, f in PLATFORMS.items() if f == name), None)
    if slot is None:
        raise HTTPException(status_code=404, detail="Unknown file")
    return _serve(slot, "beta")


@router.get("/download/aluta-windows.zip", include_in_schema=False)
@router.get("/downloads/aluta-windows.zip", include_in_schema=False)
def download_windows():
    return _serve("windows")


def _mb(n) -> str:
    try:
        return f"{int(n) / 1048576:.0f} MB"
    except Exception:
        return "—"


def _when(iso) -> str:
    try:
        return datetime.fromisoformat(iso).strftime("%d %b %Y")
    except Exception:
        return "—"


_ANDROID_SVG = ('<svg viewBox="0 0 24 24"><path d="M17.6 9.48l1.84-3.18a.38.38 0 0 0-.66-.38l-1.86 3.22a11.4 '
                '11.4 0 0 0-9.84 0L5.22 5.92a.38.38 0 0 0-.66.38L6.4 9.48A10.8 10.8 0 0 0 1 18h22a10.8 10.8 0 '
                '0 0-5.4-8.52zM7 15.25a1.25 1.25 0 1 1 0-2.5 1.25 1.25 0 0 1 0 2.5zm10 0a1.25 1.25 0 1 1 0-2.5 '
                '1.25 1.25 0 0 1 0 2.5z"/></svg>')
_WINDOWS_SVG = ('<svg viewBox="0 0 24 24"><path d="M3 5.5l7.5-1v7H3zm8.5-1.2L21 3v8.5h-9.5zM3 12.5h7.5v7L3 18.5z'
                'm8.5 0H21V21l-9.5-1.3z"/></svg>')
_PAGE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "download_page.html")


def _history() -> list:
    """Android releases, newest first (kept on publish; the page's
    "Earlier versions")."""
    try:
        with open(os.path.join(_dir(), "history.json"), encoding="utf-8") as f:
            h = json.load(f)
        return h if isinstance(h, list) else []
    except Exception:
        return []


def _remember(meta: dict) -> None:
    h = [x for x in _history() if x.get("build") != meta["build"]]
    h.insert(0, {k: meta.get(k) for k in ("version", "build", "notes",
                                           "updated_at", "size", "name",
                                           "story")})
    try:
        with open(os.path.join(_dir(), "history.json"), "w",
                  encoding="utf-8") as f:
            json.dump(h[:12], f)
    except Exception as e:  # noqa: BLE001
        print(f"[release] history not saved: {e}")


_qr_memo: dict[str, str] = {}


def _qr(url: str) -> str:
    """Inline SVG QR for [url] ("" if segno isn't installed)."""
    if url not in _qr_memo:
        # A handful of hosts at most (the domain, the railway.app name);
        # never let made-up Host headers grow this.
        if len(_qr_memo) >= 8:
            _qr_memo.clear()
        try:
            import segno
            _qr_memo[url] = segno.make(url, error="m").svg_inline(
                scale=4, border=2, dark="#1d1215", light="#ffffff")
        except Exception:
            _qr_memo[url] = ""
    return _qr_memo[url]


def _notes_li(notes: str) -> str:
    return "".join(
        f"<li>{html.escape(line.lstrip('-•* ').strip())}</li>"
        for line in (notes or "").splitlines() if line.strip())


def _trust(m: dict) -> str:
    sha = html.escape(str(m.get("sha256") or ""))
    if len(sha) < 16:
        return ""
    return (f'<div class="trust"><span data-i18n="trust">Published by Ozilane</span>'
            f' · SHA-256 <code title="{sha}">{sha[:8]}…{sha[-6:]}</code>'
            f'<button type="button" class="copy" data-copy="{sha}" data-i18n="copy">Copy</button></div>')


def _facts(m: dict, os_label: str, os_key: str, os_value: str) -> str:
    e = html.escape
    return f"""<div class="facts">
      <div><span data-i18n="f_version">Version</span><b>{e(str(m.get('version', '—')))}</b></div>
      <div><span data-i18n="f_size">Size</span><b>{_mb(m.get('size'))}</b></div>
      <div><span>{os_label}</span><b data-i18n="{os_key}">{os_value}</b></div>
      <div><span data-i18n="f_updated">Updated</span><b>{_when(m.get('updated_at'))}</b></div>
    </div>"""


@router.get("/download", response_class=HTMLResponse, include_in_schema=False)
@router.get("/download/", response_class=HTMLResponse, include_in_schema=False)
def download_page(request: Request):
    a = _meta("android")
    u = _meta("android-universal")
    w = _meta("windows")
    e = html.escape
    # Behind Railway's proxy: the public host + https come in headers
    # (a proxy chain can send "https,http" — the first is the visitor's).
    host = (request.headers.get("x-forwarded-host") or request.url.netloc
            ).split(",")[0].strip()
    scheme = (request.headers.get("x-forwarded-proto") or request.url.scheme
              ).split(",")[0].strip()
    if scheme not in ("http", "https"):
        scheme = "https"
    # The QR only ever points at our own address — never at whatever a
    # request's Host header claims.
    ok = {h.strip() for h in os.getenv(
        "PUBLIC_HOSTS", "aluta.ozilane.com,ozily.ozilane.com").split(",") if h.strip()}
    if not (host in ok or host.endswith(".up.railway.app")
            or host.split(":")[0] in ("localhost", "127.0.0.1")):
        host, scheme = sorted(ok)[0], "https"
    page_url = f"{scheme}://{host}/download"

    if a:
        notes = _notes_li(a.get("notes"))
        uni = (f'<a class="sub" href="/download/aluta-universal.apk"><span data-i18n="uni">Older or '
               f'32-bit phone? Get the universal APK</span> ({_mb(u.get("size"))})</a>' if u else "")
        rel_name = (a.get("name") or "").strip()
        rel_story = (a.get("story") or "").strip()
        story_html = ((f'<p class="story"><b>{e(rel_name)}</b>'
                       + (f' — {e(rel_story)}' if rel_story else "") + '</p>')
                      if rel_name else "")
        new = (f'<div class="new"><h3 data-i18n="new">What’s new</h3>'
               f'{story_html}<ul>{notes}</ul></div>'
               if (notes or story_html) else "")
        and_card = f"""<div class="card" id="c-and" data-ver="{e(str(a.get('version', '')))}" data-build="{e(str(a.get('build', '')))}">
    <div class="app"><img src="/icons/Icon-192.png" alt="">
      <div><h2>Ozily for Android</h2><p data-i18n="free">Free · no ads in the way</p></div></div>
    {_facts(a, 'Android', 'f_and_min', '7.0 and above')}
    <a class="btn" data-get="android" href="/download/aluta.apk">{_ANDROID_SVG}<span data-i18n="btn_and">Download for Android</span></a>
    {uni}{new}{_trust(a)}
  </div>"""
        and_tile = f"""<a class="tile t-and" data-get="android" href="/download/aluta.apk">
    <span class="ic">{_ANDROID_SVG}</span>
    <span><b>Ozily for Android</b><small><span data-i18n="f_version">Version</span> {e(str(a.get('version', '')))} · {_mb(a.get('size'))}</small></span>
    <span class="go" data-i18n="nav_dl">Download</span></a>"""
        bar = (f'<div class="sbar" id="sbar"><span><b>Ozily {e(str(a.get("version", "")))}</b>'
               f'<small>{_mb(a.get("size"))} · Android</small></span>'
               f'<a class="chip" data-get="android" href="/download/aluta.apk" data-i18n="nav_dl">Download</a></div>')
    else:
        and_card = ('<div class="card" id="c-and"><h2 data-i18n="soon">Coming soon</h2>'
                    '<p data-i18n="soon_s">The Android app will be here shortly.</p></div>')
        and_tile = bar = ""

    if w:
        wn = _notes_li(w.get("notes"))
        win_new = (f'<div class="new"><h3 data-i18n="new">What’s new</h3><ul>{wn}</ul></div>'
                   if wn else "")
        win_card = f"""<div class="card" id="c-win" data-ver="{e(str(w.get('version', '')))}" data-build="{e(str(w.get('build', '')))}">
    <div class="app"><span class="winic">{_WINDOWS_SVG}</span>
      <div><h2>Ozily for Windows</h2><p data-i18n="free">Free · no ads in the way</p></div></div>
    {_facts(w, 'Windows', 'f_win_min', '10 and 11')}
    <a class="btn" data-get="windows" href="/download/aluta-windows.zip">{_WINDOWS_SVG}<span data-i18n="btn_win">Download for Windows</span></a>
    <p class="sub" data-i18n="win_how">Unzip it and open Aluta.exe. To update, unzip over your old folder.</p>
    {win_new}{_trust(w)}
  </div>"""
        win_tile = f"""<a class="tile t-win" data-get="windows" href="/download/aluta-windows.zip">
    <span class="ic">{_WINDOWS_SVG}</span>
    <span><b>Ozily for Windows</b><small><span data-i18n="f_version">Version</span> {e(str(w.get('version', '')))} · {_mb(w.get('size'))} · <span data-i18n="win_short">unzip and open Aluta.exe</span></small></span>
    <span class="go" data-i18n="nav_dl">Download</span></a>"""
    else:
        win_card = win_tile = ""

    qr = _qr(page_url) if a else ""
    qr_box = (f"""<div class="qr"><div class="code">{qr}</div><div>
    <b data-i18n="qr_t">Get it on your phone</b>
    <span data-i18n="qr_s">Point your phone’s camera here — this page opens there, ready to download.</span></div></div>"""
              if qr else "")

    cur = a.get("build") if a else None
    older = [h for h in _history() if h.get("build") != cur]
    if older:
        items = "".join(
            f"<li><b>{e(str(h.get('version', '')))}</b><small>{_when(h.get('updated_at'))}</small>"
            f"<ul>{_notes_li(h.get('notes'))}</ul></li>" for h in older)
        history = (f'<details class="hist"><summary data-i18n="hist">Earlier versions</summary>'
                   f'<ol>{items}</ol></details>')
    else:
        history = ""

    with open(_PAGE, encoding="utf-8") as f:
        page = f.read()
    for k, v in {
        "{{AND_CARD}}": and_card, "{{WIN_CARD}}": win_card, "{{QR}}": qr_box,
        "{{WIN_TILE}}": win_tile, "{{AND_TILE}}": and_tile,
        "{{HISTORY}}": history, "{{BAR}}": bar,
    }.items():
        page = page.replace(k, v)
    return page


# ── Publishing ───────────────────────────────────────────────────────────────

@router.get("/admin/release", response_class=HTMLResponse, include_in_schema=False)
def uploader_page():
    vol = "" if _on_volume() else (
        "<p style='color:#c00'><b>No Railway volume is attached</b> — files would "
        "vanish on the next deploy. Add a volume to this service first.</p>")
    return f"""<!doctype html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Publish a release</title>
<meta name="robots" content="noindex">
<style>body{{font:15px system-ui,sans-serif;max-width:520px;margin:30px auto;padding:0 16px}}
label{{display:block;margin:12px 0 4px;font-weight:700}} input,select,textarea{{width:100%;padding:9px;font:inherit}}
button{{margin-top:16px;padding:12px 18px;font:inherit;font-weight:800;background:#e0103a;color:#fff;border:0;border-radius:10px}}
progress{{width:100%;margin-top:12px}}</style></head><body>
<h2>Publish an Ozily release</h2>{vol}
<form id="f">
<label>Release key</label><input name="key" type="password" required>
<label>Platform</label><select name="platform">
<option value="android">android — arm64 APK (app-arm64-v8a-release.apk)</option>
<option value="android-universal">android-universal — universal APK (app-release.apk)</option>
<option value="windows">windows — zipped Release folder</option></select>
<label>Channel</label><select name="channel">
<option value="public">public — everyone</option>
<option value="beta">beta — the beta circle only (promote it later)</option></select>
<label>Version (e.g. 1.0.3)</label><input name="version" required>
<label>Build number (the +N in pubspec, e.g. 4)</label><input name="build" type="number" min="1" required>
<label>Lowest build that may keep working (optional — older ones must update)</label><input name="min_build" type="number" min="0">
<label>Release name (optional — e.g. "Our song")</label><input name="name" maxlength="60">
<label>Its short story (optional — shown once after updating)</label><textarea name="story" rows="3" maxlength="600"></textarea>
<label>What's new (one per line)</label><textarea name="notes" rows="5"></textarea>
<label>File (.apk / .zip)</label><input name="file" type="file" required>
<button>Publish</button></form><progress id="p" value="0" max="1" hidden></progress><pre id="o"></pre>
<script>
f.onsubmit=e=>{{e.preventDefault();const x=new XMLHttpRequest();p.hidden=false;
x.upload.onprogress=v=>{{if(v.lengthComputable)p.value=v.loaded/v.total}};
x.onload=()=>{{o.textContent=x.status+' '+x.responseText}};
x.onerror=()=>{{o.textContent='Upload failed'}};
x.open('POST','/admin/release');x.setRequestHeader('X-Release-Key',f.key.value);x.send(new FormData(f));}};
</script></body></html>"""


@router.post("/admin/release", include_in_schema=False)
async def publish(
    key: str = Form(...),
    platform: str = Form("android"),
    version: str = Form(...),
    build: int = Form(...),
    notes: str = Form(""),
    min_build: int | None = Form(None),
    announce: bool = Form(True),
    channel: str = Form("public"),
    name: str = Form(""),
    story: str = Form(""),
    file: UploadFile = File(...),
):
    if not _key_ok(key):
        raise HTTPException(status_code=403, detail="Wrong key")
    if platform not in PLATFORMS:
        raise HTTPException(status_code=400, detail="Unknown platform")
    channel = channel if channel in CHANNELS else "public"
    version = version.strip()[:32]
    if not version or build < 1:
        raise HTTPException(status_code=400, detail="Version and build needed")
    d = _dir(channel)
    # Stream to a temp file beside the target (never the whole file in RAM),
    # then swap it in atomically — a half upload never replaces a good one.
    sha = hashlib.sha256()
    size = 0
    fd, tmp = tempfile.mkstemp(dir=d, suffix=".part")
    try:
        with os.fdopen(fd, "wb") as out:
            while True:
                chunk = await file.read(1024 * 1024)
                if not chunk:
                    break
                size += len(chunk)
                if size > MAX_BYTES:
                    raise HTTPException(status_code=413, detail="File too large")
                sha.update(chunk)
                out.write(chunk)
        if size < 1024:
            raise HTTPException(status_code=400, detail="Empty file")
        os.replace(tmp, os.path.join(d, PLATFORMS[platform]))
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)
    return _published(platform, version, build, notes, min_build, announce,
                      channel, name, story, size, sha.hexdigest())


def _published(platform, version, build, notes, min_build, announce, channel,
               name, story, size, sha) -> dict:
    """The file is in its place: say what it is, and tell people."""
    meta = {
        "platform": platform,
        "version": version,
        "build": int(build),
        "min_build": int(min_build) if min_build else 0,
        "notes": notes.strip()[:2000],
        # A named release: one line of name, a short story (brand strategy:
        # "an event, not a list of fixes"). Empty for a quiet fix release.
        "name": name.strip()[:60],
        "story": story.strip()[:600],
        "channel": channel,
        "size": size,
        "sha256": sha,
        "updated_at": datetime.now(timezone.utc).isoformat(),
    }
    with open(_meta_path(platform, channel), "w", encoding="utf-8") as f:
        json.dump(meta, f)
    if platform == "android" and channel == "public":
        _remember(meta)
    announced = _announce(meta) if announce else 0
    return {"ok": True, "on_volume": _on_volume(), "announced": announced,
            **meta}


# ── In pieces ────────────────────────────────────────────────────────────────
# Railway cuts an upload that takes more than 5 minutes, and a weak line can't
# send 170 MB in that. tools/publish_release.js sends a few MB at a time and,
# after any break, asks how much is here and goes on from there:
#
#   GET  /admin/release/part?sha=…        {"have": bytes}
#   POST /admin/release/part?sha=…&at=N   the next piece (raw body)
#   POST /admin/release/finish            {sha, platform, version, build, …}

PIECE_MAX = 8 * 1024 * 1024
_SHA = re.compile(r"[0-9a-f]{64}")
_part_lock = asyncio.Lock()


def _part_file(sha: str) -> str:
    if not _SHA.fullmatch(sha or ""):
        raise HTTPException(status_code=400, detail="Bad file mark")
    d = os.path.join(_dir(), "incoming")
    os.makedirs(d, exist_ok=True)
    return os.path.join(d, sha)


def _have(path: str) -> int:
    return os.path.getsize(path) if os.path.isfile(path) else 0


def _drop_old_parts(keep: str) -> None:
    """Uploads given up on (two days) leave the volume."""
    d = os.path.dirname(keep)
    before = datetime.now().timestamp() - 2 * 86400
    for n in os.listdir(d):
        f = os.path.join(d, n)
        try:
            if f != keep and os.path.getmtime(f) < before:
                os.remove(f)
        except OSError:
            pass


def _guard(request: Request) -> None:
    resp = _refuse(request, sized=False)
    if resp is not None:
        raise HTTPException(status_code=resp.status_code,
                            detail=json.loads(resp.body)["detail"])


@router.get("/admin/release/part", include_in_schema=False)
def part_have(request: Request, sha: str):
    _guard(request)
    f = _part_file(sha)
    _drop_old_parts(f)
    return {"have": _have(f)}


@router.post("/admin/release/part", include_in_schema=False)
async def part_add(request: Request, sha: str, at: int):
    _guard(request)
    f = _part_file(sha)
    # The whole piece first: one cut on its way is never kept in half.
    piece = bytearray()
    async for chunk in request.stream():
        piece += chunk
        if len(piece) > PIECE_MAX:
            raise HTTPException(status_code=413, detail="Piece too large")
    async with _part_lock:
        have = _have(f)
        # (Sent again because the answer got lost: it's here already.)
        if at == have and piece:
            if have + len(piece) > MAX_BYTES:
                raise HTTPException(status_code=413, detail="File too large")
            with open(f, "ab") as out:
                out.write(piece)
            have += len(piece)
    return {"have": have}


class FinishIn(BaseModel):
    sha: str
    platform: str
    version: str
    build: int
    notes: str = ""
    min_build: int | None = None
    channel: str = "public"
    name: str = ""
    story: str = ""


@router.post("/admin/release/finish", include_in_schema=False)
async def part_finish(request: Request, body: FinishIn):
    _guard(request)
    if body.platform not in PLATFORMS:
        raise HTTPException(status_code=400, detail="Unknown platform")
    if body.channel not in CHANNELS:
        raise HTTPException(status_code=400, detail="Unknown channel")
    version = body.version.strip()[:32]
    if not version or body.build < 1:
        raise HTTPException(status_code=400, detail="Version and build needed")
    f = _part_file(body.sha)
    async with _part_lock:
        size = _have(f)
        if size < 1024:
            # Its last answer got lost: done already?
            m = _meta(body.platform, body.channel)
            if m and m.get("sha256") == body.sha and m.get("version") == version:
                return {"ok": True, "already": True, **m}
            raise HTTPException(status_code=400, detail="Nothing was sent")

        def digest() -> str:
            h = hashlib.sha256()
            with open(f, "rb") as src:
                while chunk := src.read(1024 * 1024):
                    h.update(chunk)
            return h.hexdigest()
        if await asyncio.to_thread(digest) != body.sha:
            os.remove(f)
            raise HTTPException(status_code=422,
                                detail="It arrived damaged - send it again")
        os.replace(f, os.path.join(_dir(body.channel), PLATFORMS[body.platform]))
    return _published(body.platform, version, body.build, body.notes,
                      body.min_build, True, body.channel, body.name,
                      body.story, size, body.sha)


@router.post("/admin/release/promote", include_in_schema=False)
def promote(request: Request, platform: str = Form(...)):
    """The beta circle has lived with it: the beta build of [platform]
    becomes the public one (same file, same version), and everyone hears."""
    import time
    now = time.time()
    ip = _ip(request)
    if _locked(ip, now):
        raise HTTPException(status_code=429, detail="Too many wrong keys — try later")
    if not _key_ok(request.headers.get("x-release-key", "")):
        _fails.setdefault(ip, []).append(now)
        _fails.setdefault("*", []).append(now)
        raise HTTPException(status_code=403, detail="Wrong key")
    if platform not in PLATFORMS:
        raise HTTPException(status_code=400, detail="Unknown platform")
    b = _meta(platform, "beta")
    if not b:
        raise HTTPException(status_code=404, detail="No beta build to promote")
    p = _meta(platform)
    try:
        if p and int(b.get("build") or 0) <= int(p.get("build") or 0):
            # A stale beta must never replace a newer public build.
            raise HTTPException(
                status_code=409,
                detail=f"The public build ({p.get('version')}) is already "
                       f"this one or newer")
    except (TypeError, ValueError):
        raise HTTPException(status_code=409, detail="Unreadable build numbers")
    src = os.path.join(_dir("beta"), PLATFORMS[platform])
    dst_dir = _dir()
    fd, tmp = tempfile.mkstemp(dir=dst_dir, suffix=".part")
    os.close(fd)
    try:
        shutil.copyfile(src, tmp)
        os.replace(tmp, os.path.join(dst_dir, PLATFORMS[platform]))
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)
    meta = {**b, "channel": "public",
            "promoted_at": datetime.now(timezone.utc).isoformat()}
    with open(_meta_path(platform), "w", encoding="utf-8") as f:
        json.dump(meta, f)
    if platform == "android":
        _remember(meta)
    announced = _announce(meta)
    return {"ok": True, "announced": announced, **meta}


def latest_versions(beta: bool = False) -> dict:
    """{slot: {"version", "build", "min_build"}} for every published app,
    plus "web" (the deployed web build). Sent to each socket on connect and
    to everyone on publish — the server is what starts an update prompt.
    [beta]: a member of the beta circle sees the beta build while it's ahead."""
    out: dict = {}
    for slot in PLATFORMS:
        m, _ch = _meta_for(slot, beta)
        if m:
            out[slot] = {"version": m.get("version"),
                         "build": _vc(slot, m.get("build")),
                         "min_build": _vc(slot, m.get("min_build"))}
    try:
        vj = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..",
                          "webapp", "version.json")
        with open(vj, encoding="utf-8") as f:
            w = json.load(f)
        out["web"] = {"version": w.get("version"),
                      "build": int(w.get("build_number") or 0), "min_build": 0}
    except Exception:
        pass
    return out


def newer_than(slot: str, version: str) -> dict | None:
    """The published build for [slot] if it's a NEWER version than
    [version], as {"version", "note"} (note = the first what's-new line);
    else None. Web reloads itself, so it's never "behind". Compared by
    version (not build number) so the arm64 numbering can't skew it."""
    from app_installs import vtuple
    if slot not in PLATFORMS:
        return None
    m = _meta(slot)
    if m is None and slot == "android-universal":
        m = _meta("android")
    if not m or vtuple(m.get("version")) <= vtuple(version):
        return None
    note = next((ln.strip().lstrip("-•* ").strip()
                 for ln in str(m.get("notes") or "").splitlines()
                 if ln.strip()), "")
    return {"version": m.get("version"), "note": note}


# The universal APK is the same build as the arm64 one — announcing both
# would ping every phone twice. Windows apps hear it over their socket.
_ANNOUNCE = ("android", "windows")
_tasks: set = set()  # keep the socket fan-out task alive until it's done


def _announce(meta: dict) -> int:
    """Tell people a new build is out, so nobody sits on an old one.
    Open apps get an `app_update` socket event (they check and show a toast);
    closed Android apps get a data push that shows one quiet notification.
    Each app compares the build with its own and ignores what it has.
    Returns how many sockets were told."""
    if meta["platform"] not in _ANNOUNCE:
        return 0
    beta = meta.get("channel") == "beta"
    evt = {
        "type": "app_versions",
        "versions": latest_versions(beta=beta),
        "announce": meta["platform"],  # what was just published
    }
    told = 0
    try:
        from websocket_manager import broadcast_event, connected_users
        uids = list(connected_users.keys())
        if beta:  # a beta build reaches the beta circle only
            circle = beta_ids()
            uids = [u for u in uids if u in circle]
        told = len(uids)
        # 1.0.4 apps only understand the older `app_update` event: send
        # both until everyone is on the server-first build.
        legacy = {"type": "app_update", "platform": meta["platform"],
                  "version": meta["version"],
                  "build": _vc(meta["platform"], meta["build"])}

        async def _both():
            await broadcast_event(uids, evt)
            await broadcast_event(uids, legacy)
        t = asyncio.get_running_loop().create_task(_both())
        _tasks.add(t)
        t.add_done_callback(_tasks.discard)
    except Exception as e:  # noqa: BLE001
        print(f"[release] socket announce failed: {e}")
    if meta["platform"] == "android":
        first = next((l.strip(" -•*\t") for l in meta["notes"].splitlines()
                      if l.strip(" -•*\t")), "")
        threading.Thread(target=_push_android, daemon=True, args=(
            {"type": "app_update", "platform": "android",
             "version": meta["version"],
             "build": _vc("android", meta["build"]),
             "note": first[:120]}, beta)).start()
    return told


def _push_android(data: dict, beta_only: bool = False) -> None:
    """One data push per Android user (background thread — FCM is slow);
    [beta_only]: just the beta circle."""
    try:
        from database import SessionLocal
        from models import DeviceToken
        from push import push_available, send_push_to_user
        if not push_available():
            return
        db = SessionLocal()
        try:
            q = db.query(DeviceToken.user_id).filter(
                DeviceToken.platform == "android")
            if beta_only:
                from models import User
                q = q.join(User, User.id == DeviceToken.user_id).filter(
                    User.beta_circle.is_(True))
            uids = [r[0] for r in q.distinct().all()]
        finally:
            db.close()
        # A real notification, not only data: Android shows it by itself
        # even when a battery saver (MIUI and the like) keeps Aluta asleep
        # and the app can't wake to show its own. Apps from 1.0.35 on skip
        # their own copy when this one is there; the tag keeps one per phone.
        note = str(data.get("note") or "").strip()
        notification = {
            "title": f"✨ Ozily {data.get('version', '')} is ready",
            "body": f"{note} · tap to update" if note
            else "Tap to update — your chats stay as they are",
        }
        android_notification = {
            "channel_id": "aluta_team",
            "icon": "ic_stat_ozily",
            "tag": "app_update",
        }
        for uid in uids:
            send_push_to_user(uid, data, platform="android",
                              notification=notification,
                              android_notification=android_notification)
        print(f"[release] pushed build {data['build']} to {len(uids)} user(s)")
    except Exception as e:  # noqa: BLE001
        print(f"[release] push announce failed: {e}")
