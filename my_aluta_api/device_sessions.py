"""Every sign-in is its own device session (WhatsApp-style).

Password, Ozilane and QR sign-ins each get a revocable DeviceSession; the
tokens carry its `sid`. Signing in on a new device never ends another one,
and each device can be signed out on its own (Settings -> Linked devices).

- At most MAX_SESSIONS devices at once (a phone + 4 more, like WhatsApp):
  a new sign-in past that signs out the one used least recently, and the
  answer names it so the app can say so.
- The account's other devices hear about every new sign-in (push + live
  event), so a sign-in that wasn't you is seen at once.
- Password changes / resets end every session (but the one that changed it,
  when it was changed from inside the app).

Sessions minted before this (one refresh token per account, no sid) keep
working until that device signs in again.
"""
from __future__ import annotations

import re
import secrets
from datetime import datetime, timezone
from typing import Optional

from sqlalchemy.orm import Session

from models import DeviceSession, User

MAX_SESSIONS = 5

_PLATFORMS = {"android", "ios", "windows", "macos", "linux", "web", "desktop"}


def _clip(v: Optional[str], n: int) -> Optional[str]:
    v = (v or "").strip()
    return v[:n] or None


def _browser_label(ua: str) -> Optional[str]:
    """ "Chrome on Windows" from a browser's user agent (web sign-ins)."""
    if not ua:
        return None
    browser = None
    for name, pat in (("Edge", r"Edg/"), ("Opera", r"OPR/"),
                      ("Samsung Internet", r"SamsungBrowser/"),
                      ("Chrome", r"Chrome/"), ("Firefox", r"Firefox/"),
                      ("Safari", r"Safari/")):
        if re.search(pat, ua):
            browser = name
            break
    os_name = None
    for name, pat in (("iPhone", r"iPhone"), ("iPad", r"iPad"),
                      ("Android", r"Android"), ("Windows", r"Windows"),
                      ("Mac", r"Mac OS X|Macintosh"), ("Linux", r"Linux")):
        if re.search(pat, ua):
            os_name = name
            break
    if browser and os_name:
        return f"{browser} on {os_name}"
    return browser or os_name


def describe(request) -> tuple[str, str]:
    """(label, platform) for the device signing in: what the app says about
    itself (X-Aluta-Device / X-Aluta-Platform), else the browser's own."""
    h = request.headers if request is not None else {}
    platform = (h.get("x-aluta-platform") or "").strip().lower()
    if platform not in _PLATFORMS:
        platform = ""
    label = _clip(h.get("x-aluta-device"), 60)
    if platform == "web" or not label:
        label = _browser_label(h.get("user-agent") or "") or label
    ua = (h.get("user-agent") or "")
    if not platform:
        platform = "web" if "Mozilla/" in ua else "desktop"
    if not label and "dart:io" in ua:
        label = "Aluta app"  # an app from before 1.0.27 doesn't say which
    return (label or "Device", platform)


def token_alive(payload: dict) -> bool:
    """For the sockets (which don't go through auth's request check): a
    token bound to a device session is good only while that session is."""
    sid = (payload or {}).get("sid")
    if not sid:
        return True  # an older sign-in (the shared refresh token)
    from database import SessionLocal
    db = SessionLocal()
    try:
        s = db.query(DeviceSession).filter(DeviceSession.sid == sid).first()
        return bool(s and not s.revoked)
    finally:
        db.close()


def active(db: Session, user_id: int) -> list[DeviceSession]:
    return (db.query(DeviceSession)
            .filter(DeviceSession.user_id == user_id,
                    DeviceSession.revoked == False)  # noqa: E712
            .order_by(DeviceSession.last_seen_at.desc())
            .all())


def _forget_keys(db: Session, user_id: int, sids: list[str]) -> None:
    """A signed-out device's end-to-end keys go with it (friends stop sealing
    for a device that can no longer sign in)."""
    if not sids:
        return
    from models import E2eeDevice
    db.query(E2eeDevice).filter(E2eeDevice.user_id == user_id,
                                E2eeDevice.sid.in_(sids)).delete(
        synchronize_session=False)


def _tell_signed_out(user_id: int, sids: list[str]) -> None:
    """The signed-out devices that are connected leave at once."""
    if not sids:
        return
    try:
        from websocket_manager import safe_notify_user
        safe_notify_user(user_id, {"type": "session_revoked",
                                   "data": {"sids": sids}})
    except Exception:
        pass


def revoke(db: Session, s: DeviceSession) -> None:
    s.revoked = True
    _forget_keys(db, s.user_id, [s.sid])
    _tell_signed_out(s.user_id, [s.sid])


def revoke_all(db: Session, user_id: int,
               keep_sid: Optional[str] = None) -> int:
    """Sign out every device (but [keep_sid]). The caller commits."""
    rows = [s for s in active(db, user_id) if s.sid != keep_sid]
    for s in rows:
        s.revoked = True
    sids = [s.sid for s in rows]
    _forget_keys(db, user_id, sids)
    _tell_signed_out(user_id, sids)
    return len(rows)


def start(db: Session, user: User, request) -> dict:
    """A new device session for [user]: tokens bound to it, the oldest
    session signed out past the limit, the other devices told. Commits.
    Returns {"access_token", "refresh_token", "sid", "signed_out_device"?}."""
    from auth import create_tokens
    label, platform = describe(request)
    now = datetime.now(timezone.utc)
    sid = secrets.token_hex(16)
    sess = DeviceSession(user_id=user.id, sid=sid, label=label,
                         platform=platform, created_at=now, last_seen_at=now)
    others = active(db, user.id)
    bumped = None
    if len(others) >= MAX_SESSIONS:
        oldest = min(others, key=lambda s: s.last_seen_at or s.created_at
                     or now)
        bumped = oldest.label or "A device"
        revoke(db, oldest)
    db.add(sess)
    access, refresh = create_tokens(user.email, sid=sid)
    db.commit()
    _announce(user.id, sid, label, platform, len(others) > 0)
    out = {"access_token": access, "refresh_token": refresh, "sid": sid}
    if bumped:
        out["signed_out_device"] = bumped
    return out


def _announce(user_id: int, sid: str, label: str, platform: str,
              has_others: bool) -> None:
    """ "New sign-in: Chrome on Windows" to the account's other devices."""
    if not has_others:
        return
    line = f"New sign-in: {label}"
    try:
        from websocket_manager import safe_notify_user
        safe_notify_user(user_id, {"type": "new_signin",
                                   "data": {"sid": sid, "label": label,
                                            "platform": platform,
                                            "line": line}})
    except Exception:
        pass
    # (off the request: FCM calls must never slow the sign-in itself)
    def _push():
        try:
            from push import send_push_to_user
            send_push_to_user(user_id, {
                "type": "new_signin", "sid": sid,
                "title": "New sign-in 🔐",
                "body": f"{label} just signed in to your Aluta. Not you? "
                        "Open Linked devices to sign it out."})
        except Exception:
            pass
    try:
        import threading
        threading.Thread(target=_push, daemon=True).start()
    except Exception:
        pass
