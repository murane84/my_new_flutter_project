"""Aluta Admin (backoffice) API — /admin/api/*.

Security model (see claude/admin-panel-plan.md, "Device authorization"):

* Only accounts listed in ADMIN_OWNER_EMAILS can use the admin panel at all.
* Admin access = the owner's Aluta password + an APPROVED DEVICE. Each admin
  browser creates a non-extractable ECDSA P-256 key (WebCrypto); the server keeps
  only the public half (AdminDevice). A leaked password alone only ever produces
  a *pending* device request — and an alert to the owner.
* A pending device is approved ONLY from an already-trusted device, by typing
  the 6-character pairing code the new device shows + re-entering the password.
  Approved devices are read-only (probation) for 24 h.
* Every admin request is signed by the device key over
  METHOD\\nPATH\\nTS\\nNONCE\\nSHA256(BODY); stale (>60 s) or replayed requests
  are refused, so a stolen admin session token is useless elsewhere.
* Admin sessions are separate from Aluta app logins: 15 min idle, 8 h max.
* 5 wrong passwords → 15 min lock; 3 locks in 24 h → frozen. "Not me — lock
  admin" (from a device or the alert email) freezes admin + ends every session;
  only a NEW Aluta password, signed in from a trusted device, lifts it.
* The very first device enrolls with the one-time ADMIN_BOOTSTRAP_CODE (burned
  on use) and receives 10 recovery codes. A recovery code enrolls a device after
  a 72 h delay, alerting the owner throughout.
* Every step is written to admin_audit_log.

Single-replica by design (in-memory nonce/challenge caches), like the WS
manager. Multi-replica would move those to Redis.
"""
import base64
import hashlib
import hmac
import json
import os
import re
import secrets
import threading
import time
from datetime import datetime, timedelta, timezone
from typing import List, Optional

from fastapi import APIRouter, BackgroundTasks, Depends, HTTPException, Request
from fastapi.responses import HTMLResponse
from starlette.concurrency import run_in_threadpool
from jose import JWTError, jwt
from pydantic import BaseModel
from sqlalchemy import bindparam, func as sa_func, or_, text
from sqlalchemy.orm import Session

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import encode_dss_signature

from config import SECRET_KEY, ALGORITHM
from database import get_db
from models import (
    AdminAuditLog, AdminDevice, AdminRecoveryCode, AdminSession, AdminState,
    User,
)

router = APIRouter(prefix="/admin/api", tags=["Admin"])

# ── Tunables ────────────────────────────────────────────────────────────────
SIG_WINDOW_S = 60
SESSION_IDLE = timedelta(minutes=15)
SESSION_MAX = timedelta(hours=8)
PAIR_TTL = timedelta(minutes=10)
PAIR_MAX_ATTEMPTS = 3
PROBATION = timedelta(hours=24)
DEVICE_EXPIRY = timedelta(days=30)
RECOVERY_DELAY = timedelta(hours=72)
FAIL_LIMIT = 5
FAIL_WINDOW = timedelta(minutes=15)
LOCK_FOR = timedelta(minutes=15)
LOCKOUTS_TO_FREEZE = 3
LOCKOUT_WINDOW = timedelta(hours=24)
RECOVERY_CODE_COUNT = 10

_CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"  # no 0/O/1/I/L


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _aware(dt: Optional[datetime]) -> Optional[datetime]:
    if dt is None:
        return None
    return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)


def _iso(dt: Optional[datetime]) -> Optional[str]:
    dt = _aware(dt)
    return dt.isoformat() if dt else None


def _owner_emails() -> set:
    raw = os.getenv("ADMIN_OWNER_EMAILS", "")
    return {e.strip().lower() for e in raw.split(",") if e.strip()}


def _public_base() -> str:
    return os.getenv("PUBLIC_BASE_URL", "https://aluta.ozilane.com").rstrip("/")


def _h(value: str) -> str:
    """Keyed hash for codes/tokens at rest (never stored in clear)."""
    return hmac.new(SECRET_KEY.encode(), value.encode(), hashlib.sha256).hexdigest()


def _norm_code(code: str) -> str:
    return "".join(ch for ch in (code or "").upper() if ch.isalnum())


def _gen_code(n: int) -> str:
    return "".join(secrets.choice(_CODE_ALPHABET) for _ in range(n))


def _pw_fp(user: User) -> str:
    return hashlib.sha256((user.hashed_password or "").encode()).hexdigest()[:24]


def _client_ip(request: Request) -> str:
    fwd = request.headers.get("x-forwarded-for")
    if fwd:
        return fwd.split(",")[0].strip()[:64]
    return (request.client.host if request.client else "")[:64]


def _ua(request: Request) -> str:
    return (request.headers.get("user-agent") or "")[:300]


def _describe_ua(ua: str) -> str:
    """'Chrome on Windows' style label for alerts and the device list."""
    u = ua or ""
    browser = ("Edge" if "Edg/" in u else "Opera" if "OPR/" in u
               else "Chrome" if "Chrome/" in u else "Firefox" if "Firefox/" in u
               else "Safari" if "Safari/" in u else "Browser")
    osname = ("iPhone" if "iPhone" in u else "iPad" if "iPad" in u
              else "Android" if "Android" in u else "Windows" if "Windows" in u
              else "Mac" if "Macintosh" in u else "Linux" if "Linux" in u
              else "unknown OS")
    return f"{browser} on {osname}"


# ── Device keys & signatures ────────────────────────────────────────────────

def _load_key(spki_b64: str):
    try:
        der = base64.b64decode(spki_b64, validate=True)
        key = serialization.load_der_public_key(der)
    except Exception:
        raise HTTPException(400, "Bad device key")
    if not isinstance(key, ec.EllipticCurvePublicKey) or \
            not isinstance(key.curve, ec.SECP256R1):
        raise HTTPException(400, "Device key must be ECDSA P-256")
    return key, der


def _key_id(der: bytes) -> str:
    return hashlib.sha256(der).hexdigest()


def _verify(spki_b64: str, message: str, sig_b64: str) -> bool:
    """WebCrypto ECDSA signatures are raw r||s (64 bytes) — convert to DER."""
    try:
        key, _ = _load_key(spki_b64)
        raw = base64.b64decode(sig_b64, validate=True)
        if len(raw) != 64:
            return False
        r = int.from_bytes(raw[:32], "big")
        s = int.from_bytes(raw[32:], "big")
        key.verify(encode_dss_signature(r, s), message.encode(),
                   ec.ECDSA(hashes.SHA256()))
        return True
    except (InvalidSignature, HTTPException, ValueError):
        return False
    except Exception:
        return False


# In-memory replay guard + login challenges (single replica).
_lock = threading.Lock()
_seen_nonces: dict = {}      # nonce -> expiry epoch
_challenges: dict = {}       # challenge_id -> (device_id, nonce, expiry)


def _nonce_fresh(nonce: str) -> bool:
    now = time.time()
    with _lock:
        for k in [k for k, exp in _seen_nonces.items() if exp < now]:
            _seen_nonces.pop(k, None)
        if not nonce or len(nonce) > 100 or nonce in _seen_nonces:
            return False
        _seen_nonces[nonce] = now + SIG_WINDOW_S * 3
        return True


def _new_challenge(device_id: int) -> dict:
    cid = secrets.token_urlsafe(16)
    nonce = secrets.token_urlsafe(24)
    now = time.time()
    with _lock:
        for k in [k for k, v in _challenges.items() if v[2] < now]:
            _challenges.pop(k, None)
        _challenges[cid] = (device_id, nonce, now + 120)
    return {"challenge_id": cid, "nonce": nonce}


def _take_challenge(cid: str):
    with _lock:
        v = _challenges.pop(cid or "", None)
    if not v or v[2] < time.time():
        return None
    return v


# ── State, audit, alerts ────────────────────────────────────────────────────

def _state(db: Session, user_id: int) -> AdminState:
    st = db.query(AdminState).filter(AdminState.user_id == user_id).first()
    if not st:
        st = AdminState(user_id=user_id, bootstrap_used=False, fail_count=0,
                        lockouts=0)
        db.add(st)
        db.flush()
    return st


def _audit(db: Session, action: str, *, user_id=None, device_id=None,
           target=None, detail=None, ip=None, ok=True) -> None:
    db.add(AdminAuditLog(
        user_id=user_id, device_id=device_id, action=action,
        target=None if target is None else str(target)[:200],
        detail=None if detail is None else json.dumps(detail, default=str)[:4000],
        ip=ip, ok=ok,
    ))


def _lock_link(user: User) -> str:
    tok = jwt.encode({
        "sub": user.email, "typ": "admin_lock",
        "exp": _now() + timedelta(days=7),
    }, SECRET_KEY, algorithm=ALGORITHM)
    return f"{_public_base()}/admin/api/lock?t={tok}"


def _send_alert(user_id: int, email: str, username: str, lock_url: str,
                title: str, body: str) -> None:
    """Push to the owner's Aluta phones + email with a one-tap lock link.
    Best-effort: never raises (runs as a background task)."""
    try:
        from push import send_push_to_user
        send_push_to_user(user_id, {
            "type": "admin_alert",
            "title": f"🛡️ {title}",
            "body": f"{body} Not you? Use “Lock admin” in the alert email "
                    "or the admin panel.",
        })
    except Exception as e:  # noqa: BLE001
        print(f"[admin] alert push failed: {e}")
    try:
        from mailer import send_email
        html = (
            f"<p>Hi {username or ''},</p>"
            f"<p><b>{title}</b></p><p>{body}</p>"
            f"<p>Time: {_now().strftime('%Y-%m-%d %H:%M UTC')}</p>"
            "<p>If this wasn't you, lock the admin panel right away — it "
            "ends every admin session and blocks admin sign-in until you change "
            "your Ozily password:</p>"
            f'<p><a href="{lock_url}" style="background:#c62828;color:#fff;'
            'padding:10px 16px;border-radius:8px;text-decoration:none">'
            "Not me — lock admin</a></p>"
        )
        send_email(email, f"Ozily Admin: {title}", html,
                   text_body=f"{title}\n{body}\nNot you? Lock admin: {lock_url}",
                   to_name=username)
    except Exception as e:  # noqa: BLE001
        print(f"[admin] alert email failed: {e}")


def _alert(bg: BackgroundTasks, user: User, title: str, body: str) -> None:
    bg.add_task(_send_alert, user.id, user.email, user.username,
                _lock_link(user), title, body)


def _freeze(db: Session, user: User, reason: str, ip: str,
            device_id: Optional[int] = None) -> None:
    st = _state(db, user.id)
    st.frozen_at = _now()
    st.frozen_pw_fp = _pw_fp(user)
    db.query(AdminSession).filter(
        AdminSession.user_id == user.id, AdminSession.revoked.is_(False)
    ).update({"revoked": True}, synchronize_session=False)
    # Anything not fully trusted is shut out too.
    for d in db.query(AdminDevice).filter(AdminDevice.user_id == user.id).all():
        if d.status in ("pending", "recovering"):
            d.status = "denied"
            d.pair_code_hash = None
        elif d.status == "trusted" and d.probation_until and \
                _aware(d.probation_until) > _now():
            d.status = "revoked"
    _audit(db, "admin_frozen", user_id=user.id, device_id=device_id,
           detail={"reason": reason}, ip=ip)


def _is_frozen(st: AdminState) -> bool:
    return st.frozen_at is not None


# ── Login ───────────────────────────────────────────────────────────────────

class LoginIn(BaseModel):
    email: str
    password: str
    public_key: str
    device_name: Optional[str] = None
    bootstrap_code: Optional[str] = None
    recovery_code: Optional[str] = None


class VerifyIn(BaseModel):
    challenge_id: str
    signature: str


class PollIn(BaseModel):
    device_id: int
    ts: int
    signature: str


def _gen_recovery_codes(db: Session, user_id: int) -> list:
    db.query(AdminRecoveryCode).filter(
        AdminRecoveryCode.user_id == user_id,
        AdminRecoveryCode.used_at.is_(None),
    ).delete(synchronize_session=False)
    codes = []
    for _ in range(RECOVERY_CODE_COUNT):
        c = _gen_code(8)
        codes.append(f"{c[:4]}-{c[4:]}")
        db.add(AdminRecoveryCode(user_id=user_id, code_hash=_h(c)))
    return codes


def _device_out(d: AdminDevice, current_id: Optional[int] = None) -> dict:
    now = _now()
    prob = _aware(d.probation_until)
    return {
        "id": d.id,
        "name": d.name or _describe_ua(d.user_agent or ""),
        "browser": _describe_ua(d.user_agent or ""),
        "status": d.status,
        "on_probation": bool(d.status == "trusted" and prob and prob > now),
        "probation_until": _iso(prob),
        "activate_at": _iso(d.activate_at),
        "approved_at": _iso(d.approved_at),
        "approved_by": d.approved_by,
        "created_at": _iso(d.created_at),
        "last_used_at": _iso(d.last_used_at),
        "last_ip": d.last_ip,
        "request_ip": d.request_ip,
        "pair_expires_at": _iso(d.pair_expires_at),
        "is_this_device": current_id is not None and d.id == current_id,
    }


@router.get("/setup-status")
def admin_setup_status(db: Session = Depends(get_db)):
    """Public: is first-device setup still possible? Lets the sign-in page hide
    the setup-code option once an admin device exists. Says nothing about any
    account — only whether the one-time door is still open."""
    if not os.getenv("ADMIN_BOOTSTRAP_CODE", ""):
        return {"setup_open": False}
    used = db.query(AdminState).filter(AdminState.bootstrap_used.is_(True)).first()
    trusted = db.query(AdminDevice).filter(AdminDevice.status == "trusted").first()
    return {"setup_open": used is None and trusted is None}


@router.post("/login")
def admin_login(payload: LoginIn, request: Request, bg: BackgroundTasks,
                db: Session = Depends(get_db)):
    ip, ua = _client_ip(request), _ua(request)
    email = (payload.email or "").strip().lower()
    user = db.query(User).filter(sa_func.lower(User.email) == email).first()
    is_owner = bool(user and email in _owner_emails())
    generic = HTTPException(401, "Invalid credentials")

    if not is_owner:
        # Same answer as a wrong password: never reveal who the owner is.
        _audit(db, "login_rejected", target=email, ip=ip, ok=False,
               detail={"why": "not an admin account"})
        db.commit()
        raise generic

    st = _state(db, user.id)
    now = _now()
    if st.locked_until and _aware(st.locked_until) > now:
        db.commit()
        raise HTTPException(
            429, f"Too many wrong passwords. Try again after "
                 f"{_aware(st.locked_until).strftime('%H:%M UTC')}.")

    from auth import verify_password
    if not verify_password(payload.password or "", user.hashed_password):
        if not st.fail_window_start or \
                now - _aware(st.fail_window_start) > FAIL_WINDOW:
            st.fail_window_start, st.fail_count = now, 0
        st.fail_count += 1
        _audit(db, "login_wrong_password", user_id=user.id, ip=ip, ok=False,
               detail={"ua": ua, "count": st.fail_count})
        if st.fail_count >= FAIL_LIMIT:
            st.locked_until = now + LOCK_FOR
            st.fail_count = 0
            if not st.lockout_window_start or \
                    now - _aware(st.lockout_window_start) > LOCKOUT_WINDOW:
                st.lockout_window_start, st.lockouts = now, 0
            st.lockouts += 1
            if st.lockouts >= LOCKOUTS_TO_FREEZE and not _is_frozen(st):
                _freeze(db, user, "repeated wrong passwords", ip)
                _alert(bg, user, "Admin frozen after repeated wrong passwords",
                       f"Admin sign-in was locked {st.lockouts} times in 24 h "
                       f"(last from IP {ip}). Change your Ozily password to "
                       "unlock it.")
            else:
                _alert(bg, user, "Admin sign-in locked for 15 minutes",
                       f"{FAIL_LIMIT} wrong admin passwords from IP {ip} "
                       f"({_describe_ua(ua)}).")
        db.commit()
        raise generic

    key, der = _load_key(payload.public_key)
    kid = _key_id(der)
    dev = db.query(AdminDevice).filter(AdminDevice.key_id == kid).first()
    if dev and dev.user_id != user.id:
        raise HTTPException(400, "This device key belongs to another account")

    if _is_frozen(st):
        changed = st.frozen_pw_fp != _pw_fp(user)
        usable = dev and dev.status == "trusted" and not (
            dev.probation_until and _aware(dev.probation_until) > now)
        if not changed:
            db.commit()
            raise HTTPException(
                423, "Admin is locked. Change your Ozily password in the app, "
                     "then sign in here from a trusted device.")
        if not usable:
            db.commit()
            raise HTTPException(
                423, "Admin is locked. Sign in from one of your trusted "
                     "devices with your new password to unlock it.")
        # New password + trusted device → challenge below; unfreeze on verify.

    st.fail_count = 0
    trusted_count = db.query(AdminDevice).filter(
        AdminDevice.user_id == user.id, AdminDevice.status == "trusted").count()
    name = (payload.device_name or "").strip()[:60] or _describe_ua(ua)

    def _ensure_dev() -> AdminDevice:
        nonlocal dev
        if not dev:
            dev = AdminDevice(user_id=user.id, key_id=kid,
                              public_key=payload.public_key, pair_attempts=0)
            db.add(dev)
        dev.name, dev.user_agent, dev.request_ip = name, ua, ip
        return dev

    # 1) First-ever device: one-time bootstrap code from Railway variables.
    if payload.bootstrap_code:
        env_code = os.getenv("ADMIN_BOOTSTRAP_CODE", "")
        ok = (env_code and not st.bootstrap_used and trusted_count == 0 and
              hmac.compare_digest(_norm_code(payload.bootstrap_code),
                                  _norm_code(env_code)))
        if not ok:
            _audit(db, "bootstrap_rejected", user_id=user.id, ip=ip, ok=False)
            db.commit()
            raise HTTPException(403, "Bootstrap code invalid or already used")
        d = _ensure_dev()
        d.status, d.probation_until = "trusted", None
        d.approved_at, d.pair_code_hash = now, None
        st.bootstrap_used = True
        db.flush()
        codes = _gen_recovery_codes(db, user.id)
        _audit(db, "bootstrap_enrolled", user_id=user.id, device_id=d.id, ip=ip,
               detail={"device": name})
        _alert(bg, user, "First admin device enrolled",
               f"“{name}” was set up as your first admin device (IP {ip}). "
               "Remove ADMIN_BOOTSTRAP_CODE from Railway variables now.")
        db.commit()
        return {"status": "bootstrapped", "device_id": d.id,
                "recovery_codes": codes, **_new_challenge(d.id)}

    # 2) Recovery code: enroll after a 72 h delay, alerting throughout.
    if payload.recovery_code:
        h = _h(_norm_code(payload.recovery_code))
        rc = db.query(AdminRecoveryCode).filter(
            AdminRecoveryCode.user_id == user.id,
            AdminRecoveryCode.used_at.is_(None),
            AdminRecoveryCode.code_hash == h).first()
        if not rc:
            _audit(db, "recovery_rejected", user_id=user.id, ip=ip, ok=False)
            db.commit()
            raise HTTPException(403, "Recovery code invalid or already used")
        rc.used_at = now
        d = _ensure_dev()
        d.status, d.activate_at = "recovering", now + RECOVERY_DELAY
        d.pair_code_hash = None
        db.flush()
        _audit(db, "recovery_started", user_id=user.id, device_id=d.id, ip=ip,
               detail={"device": name, "activate_at": _iso(d.activate_at)})
        _alert(bg, user, "Admin recovery started",
               f"A recovery code was used to enroll “{name}” (IP {ip}). It "
               f"becomes an admin device at {_iso(d.activate_at)} unless you "
               "cancel it from a trusted device or lock admin.")
        db.commit()
        return {"status": "recovering", "device_id": d.id,
                "activate_at": _iso(d.activate_at)}

    # 3) Known device paths.
    if dev and dev.status == "recovering":
        if dev.activate_at and _aware(dev.activate_at) <= now:
            dev.status, dev.approved_at, dev.probation_until = "trusted", now, None
            _audit(db, "recovery_completed", user_id=user.id, device_id=dev.id,
                   ip=ip)
        else:
            db.commit()
            return {"status": "recovering", "device_id": dev.id,
                    "activate_at": _iso(dev.activate_at)}

    if dev and dev.status == "trusted":
        last = _aware(dev.last_used_at) or _aware(dev.approved_at)
        if last and now - last > DEVICE_EXPIRY:
            dev.status = "pending"   # unused 30 days → must be approved again
            _audit(db, "device_expired", user_id=user.id, device_id=dev.id, ip=ip)
        else:
            db.commit()
            return {"status": "challenge", "device_id": dev.id,
                    **_new_challenge(dev.id)}

    # 4) Unknown / pending / revoked / denied → (re)open a pending request.
    open_requests = db.query(AdminDevice).filter(
        AdminDevice.user_id == user.id, AdminDevice.status == "pending",
        AdminDevice.pair_expires_at > now).all()
    still_open = bool(dev and dev in open_requests)
    if not still_open and len(open_requests) >= 3:
        _audit(db, "device_request_throttled", user_id=user.id, ip=ip, ok=False,
               detail={"ua": ua})
        db.commit()
        raise HTTPException(
            429, "Too many devices are waiting for approval. Approve or deny "
                 "them from a trusted device first.")
    d = _ensure_dev()
    code = _gen_code(6)
    d.status = "pending"
    d.pair_code_hash = _h(code)
    d.pair_expires_at = now + PAIR_TTL
    d.pair_attempts = 0
    db.flush()
    _audit(db, "device_requested", user_id=user.id, device_id=d.id, ip=ip,
           detail={"device": name, "ua": ua, "refresh": still_open})
    if not still_open:  # one alert per request, not per retry
        _alert(bg, user, "New device wants admin access",
               f"Someone signed in with your password from “{name}” (IP {ip}). "
               "It can't do anything until you approve it from a trusted "
               "device with the code it shows.")
    db.commit()
    return {"status": "pending", "device_id": d.id, "pair_code": code,
            "expires_at": _iso(d.pair_expires_at),
            "no_trusted_device": trusted_count == 0}


@router.post("/login/verify")
def admin_login_verify(payload: VerifyIn, request: Request,
                       bg: BackgroundTasks, db: Session = Depends(get_db)):
    ip = _client_ip(request)
    ch = _take_challenge(payload.challenge_id)
    if not ch:
        raise HTTPException(401, "Sign-in expired — try again")
    device_id, nonce, _ = ch
    dev = db.query(AdminDevice).filter(AdminDevice.id == device_id).first()
    if not dev or dev.status != "trusted":
        raise HTTPException(401, "Device not approved")
    if not _verify(dev.public_key, f"login\n{nonce}", payload.signature):
        _audit(db, "login_bad_signature", user_id=dev.user_id,
               device_id=dev.id, ip=ip, ok=False)
        db.commit()
        raise HTTPException(401, "Device signature invalid")
    user = db.query(User).filter(User.id == dev.user_id).first()
    if not user:
        raise HTTPException(401, "Invalid credentials")
    st = _state(db, user.id)
    now = _now()
    if _is_frozen(st):
        if st.frozen_pw_fp == _pw_fp(user):
            raise HTTPException(423, "Admin is locked")
        st.frozen_at, st.frozen_pw_fp = None, None
        st.lockouts, st.locked_until = 0, None
        _audit(db, "admin_unfrozen", user_id=user.id, device_id=dev.id, ip=ip)
        _alert(bg, user, "Admin unlocked",
               f"Admin was unlocked from “{dev.name}” after your password "
               "change.")
    new_ip = bool(dev.last_ip and dev.last_ip != ip)
    token = secrets.token_urlsafe(32)
    db.add(AdminSession(token_hash=_h(token), user_id=user.id,
                        device_id=dev.id, last_used_at=now,
                        expires_at=now + SESSION_MAX, revoked=False))
    dev.last_used_at, dev.last_ip = now, ip
    _audit(db, "login", user_id=user.id, device_id=dev.id, ip=ip)
    if new_ip:
        _alert(bg, user, "Admin sign-in from a new network",
               f"“{dev.name}” signed in to admin from IP {ip}.")
    db.commit()
    return {"token": token, "idle_minutes": int(SESSION_IDLE.total_seconds() // 60),
            "device": _device_out(dev, dev.id),
            "owner": {"id": user.id, "username": user.username,
                      "email": user.email}}


@router.post("/device/poll")
def admin_device_poll(payload: PollIn, db: Session = Depends(get_db)):
    """A pending/recovering device asks 'am I approved yet?' — signed by its own
    key so nobody else can probe another device's state."""
    if abs(time.time() * 1000 - payload.ts) > SIG_WINDOW_S * 1000:
        raise HTTPException(401, "Clock out of sync")
    dev = db.query(AdminDevice).filter(AdminDevice.id == payload.device_id).first()
    if not dev or not _verify(dev.public_key,
                              f"poll\n{dev.id}\n{payload.ts}", payload.signature):
        raise HTTPException(401, "Unknown device")
    status = dev.status
    if status == "pending" and dev.pair_expires_at and \
            _aware(dev.pair_expires_at) < _now():
        status = "expired"
    return {"status": status, "activate_at": _iso(dev.activate_at)}


# ── Signed-request dependency ───────────────────────────────────────────────

class AdminCtx:
    def __init__(self, user: User, device: AdminDevice, session: AdminSession,
                 ip: str):
        self.user, self.device, self.session, self.ip = user, device, session, ip

    @property
    def on_probation(self) -> bool:
        p = _aware(self.device.probation_until)
        return bool(p and p > _now())


async def admin_ctx(request: Request, db: Session = Depends(get_db)) -> AdminCtx:
    # Only reading the body needs the event loop. The database work runs in
    # the thread pool: done here (async), a wait for a free connection froze
    # the whole loop — so the other requests could never hand theirs back,
    # and a burst (the admin page loads ~25 things at sign-in) deadlocked
    # until every waiter timed out with "QueuePool limit … reached" → 500s.
    body = await request.body()
    return await run_in_threadpool(_admin_ctx_sync, request, db, body)


def _admin_ctx_sync(request: Request, db: Session, body: bytes) -> AdminCtx:
    auth = request.headers.get("authorization") or ""
    if not auth.startswith("Admin "):
        raise HTTPException(401, "Admin session required")
    token = auth[6:].strip()
    ts = request.headers.get("x-admin-ts") or ""
    nonce = request.headers.get("x-admin-nonce") or ""
    sig = request.headers.get("x-admin-sig") or ""
    now = _now()
    sess = db.query(AdminSession).filter(
        AdminSession.token_hash == _h(token)).first()
    if not sess or sess.revoked or _aware(sess.expires_at) < now or \
            now - _aware(sess.last_used_at) > SESSION_IDLE:
        raise HTTPException(401, "Admin session expired")
    dev = db.query(AdminDevice).filter(AdminDevice.id == sess.device_id).first()
    if not dev or dev.status != "trusted":
        sess.revoked = True
        db.commit()
        raise HTTPException(401, "Device no longer approved")
    try:
        ts_ms = int(ts)
    except ValueError:
        raise HTTPException(401, "Bad signature")
    if abs(time.time() * 1000 - ts_ms) > SIG_WINDOW_S * 1000:
        raise HTTPException(401, "Request too old — check the device clock")
    path = request.url.path + (f"?{request.url.query}" if request.url.query else "")
    msg = "\n".join([request.method.upper(), path, ts, nonce,
                     hashlib.sha256(body).hexdigest()])
    if not _verify(dev.public_key, msg, sig):
        raise HTTPException(401, "Bad signature")
    if not _nonce_fresh(nonce):
        raise HTTPException(401, "Replayed request")
    st = _state(db, sess.user_id)
    if _is_frozen(st):
        sess.revoked = True
        db.commit()
        raise HTTPException(423, "Admin is locked")
    user = db.query(User).filter(User.id == sess.user_id).first()
    if not user or (user.email or "").lower() not in _owner_emails():
        raise HTTPException(403, "Not an admin")
    sess.last_used_at = now
    dev.last_used_at = now
    db.commit()
    return AdminCtx(user, dev, sess, _client_ip(request))


def require_full(ctx: AdminCtx) -> None:
    if ctx.on_probation:
        raise HTTPException(
            403, "This device is on probation (read-only) until "
                 f"{_aware(ctx.device.probation_until).strftime('%Y-%m-%d %H:%M UTC')}.")


def _step_up(ctx: AdminCtx, password: Optional[str]) -> None:
    from auth import verify_password
    if not password or not verify_password(password, ctx.user.hashed_password):
        raise HTTPException(403, "Password incorrect")


# ── Session & devices ───────────────────────────────────────────────────────

class PasswordIn(BaseModel):
    password: str


class ApproveIn(BaseModel):
    pair_code: str
    password: str


class RenameIn(BaseModel):
    name: str


@router.get("/me")
def admin_me(ctx: AdminCtx = Depends(admin_ctx), db: Session = Depends(get_db)):
    pending = db.query(AdminDevice).filter(
        AdminDevice.user_id == ctx.user.id,
        AdminDevice.status.in_(["pending", "recovering"])).count()
    left = db.query(AdminRecoveryCode).filter(
        AdminRecoveryCode.user_id == ctx.user.id,
        AdminRecoveryCode.used_at.is_(None)).count()
    from models import Feedback
    new_fb = db.query(Feedback).filter(Feedback.status == "new").count()
    from models import Payment
    new_pay = db.query(Payment).filter(Payment.status == "pending").count()
    return {"owner": {"id": ctx.user.id, "username": ctx.user.username,
                      "email": ctx.user.email},
            "device": _device_out(ctx.device, ctx.device.id),
            "pending_requests": pending,
            "recovery_codes_left": left,
            "new_feedback": new_fb,
            "pending_payments": new_pay}


@router.post("/logout")
def admin_logout(ctx: AdminCtx = Depends(admin_ctx), db: Session = Depends(get_db)):
    ctx.session.revoked = True
    _audit(db, "logout", user_id=ctx.user.id, device_id=ctx.device.id, ip=ctx.ip)
    db.commit()
    return {"ok": True}


@router.get("/devices")
def admin_devices(ctx: AdminCtx = Depends(admin_ctx),
                  db: Session = Depends(get_db)):
    rows = db.query(AdminDevice).filter(
        AdminDevice.user_id == ctx.user.id).order_by(AdminDevice.id.desc()).all()
    return {"devices": [_device_out(d, ctx.device.id) for d in rows]}


def _target(db: Session, ctx: AdminCtx, device_id: int) -> AdminDevice:
    d = db.query(AdminDevice).filter(AdminDevice.id == device_id,
                                     AdminDevice.user_id == ctx.user.id).first()
    if not d:
        raise HTTPException(404, "No such device")
    return d


@router.post("/devices/{device_id}/approve")
def admin_device_approve(device_id: int, payload: ApproveIn,
                         bg: BackgroundTasks,
                         ctx: AdminCtx = Depends(admin_ctx),
                         db: Session = Depends(get_db)):
    require_full(ctx)
    d = _target(db, ctx, device_id)
    if d.status != "pending":
        raise HTTPException(400, "This device isn't waiting for approval")
    if not d.pair_expires_at or _aware(d.pair_expires_at) < _now():
        raise HTTPException(400, "The request expired — sign in again on that device")
    _step_up(ctx, payload.password)
    if not hmac.compare_digest(d.pair_code_hash or "",
                               _h(_norm_code(payload.pair_code))):
        d.pair_attempts = (d.pair_attempts or 0) + 1
        killed = d.pair_attempts >= PAIR_MAX_ATTEMPTS
        if killed:
            d.status, d.pair_code_hash = "denied", None
        _audit(db, "device_approve_wrong_code", user_id=ctx.user.id,
               device_id=ctx.device.id, target=d.id, ip=ctx.ip, ok=False,
               detail={"attempts": d.pair_attempts})
        db.commit()
        raise HTTPException(
            400, "Wrong code — request cancelled" if killed else
            f"Wrong code ({PAIR_MAX_ATTEMPTS - d.pair_attempts} tries left)")
    now = _now()
    d.status, d.pair_code_hash = "trusted", None
    d.approved_by, d.approved_at = ctx.device.id, now
    d.probation_until = now + PROBATION
    _audit(db, "device_approved", user_id=ctx.user.id, device_id=ctx.device.id,
           target=d.id, ip=ctx.ip, detail={"device": d.name})
    _alert(bg, ctx.user, "New admin device approved",
           f"“{d.name}” was approved from “{ctx.device.name}”. It is read-only "
           "for 24 hours.")
    db.commit()
    return {"device": _device_out(d, ctx.device.id)}


@router.post("/devices/{device_id}/deny")
def admin_device_deny(device_id: int, ctx: AdminCtx = Depends(admin_ctx),
                      db: Session = Depends(get_db)):
    d = _target(db, ctx, device_id)
    if d.status not in ("pending", "recovering"):
        raise HTTPException(400, "Nothing to deny")
    d.status, d.pair_code_hash = "denied", None
    _audit(db, "device_denied", user_id=ctx.user.id, device_id=ctx.device.id,
           target=d.id, ip=ctx.ip)
    db.commit()
    return {"device": _device_out(d, ctx.device.id)}


@router.post("/devices/{device_id}/revoke")
def admin_device_revoke(device_id: int, bg: BackgroundTasks,
                        ctx: AdminCtx = Depends(admin_ctx),
                        db: Session = Depends(get_db)):
    d = _target(db, ctx, device_id)
    # A device on probation may only remove itself — never your real ones.
    if ctx.on_probation and d.id != ctx.device.id:
        require_full(ctx)
    d.status = "revoked"
    db.query(AdminSession).filter(AdminSession.device_id == d.id).update(
        {"revoked": True}, synchronize_session=False)
    _audit(db, "device_revoked", user_id=ctx.user.id, device_id=ctx.device.id,
           target=d.id, ip=ctx.ip, detail={"device": d.name})
    if d.id != ctx.device.id:
        _alert(bg, ctx.user, "Admin device removed",
               f"“{d.name}” was removed from “{ctx.device.name}”.")
    db.commit()
    return {"device": _device_out(d, ctx.device.id)}


@router.post("/devices/{device_id}/end-probation")
def admin_device_end_probation(device_id: int, payload: PasswordIn,
                               ctx: AdminCtx = Depends(admin_ctx),
                               db: Session = Depends(get_db)):
    require_full(ctx)
    d = _target(db, ctx, device_id)
    if d.id == ctx.device.id:
        raise HTTPException(400, "Use another trusted device for this")
    _step_up(ctx, payload.password)
    d.probation_until = None
    _audit(db, "device_probation_ended", user_id=ctx.user.id,
           device_id=ctx.device.id, target=d.id, ip=ctx.ip)
    db.commit()
    return {"device": _device_out(d, ctx.device.id)}


@router.post("/devices/{device_id}/rename")
def admin_device_rename(device_id: int, payload: RenameIn,
                        ctx: AdminCtx = Depends(admin_ctx),
                        db: Session = Depends(get_db)):
    d = _target(db, ctx, device_id)
    if ctx.on_probation and d.id != ctx.device.id:
        require_full(ctx)
    d.name = (payload.name or "").strip()[:60] or d.name
    _audit(db, "device_renamed", user_id=ctx.user.id, device_id=ctx.device.id,
           target=d.id, ip=ctx.ip, detail={"name": d.name})
    db.commit()
    return {"device": _device_out(d, ctx.device.id)}


@router.post("/devices/revoke-others")
def admin_revoke_others(payload: PasswordIn, bg: BackgroundTasks,
                        ctx: AdminCtx = Depends(admin_ctx),
                        db: Session = Depends(get_db)):
    require_full(ctx)
    _step_up(ctx, payload.password)
    n = 0
    for d in db.query(AdminDevice).filter(
            AdminDevice.user_id == ctx.user.id,
            AdminDevice.id != ctx.device.id).all():
        if d.status in ("trusted", "pending", "recovering"):
            d.status, d.pair_code_hash = "revoked", None
            n += 1
    db.query(AdminSession).filter(
        AdminSession.user_id == ctx.user.id,
        AdminSession.device_id != ctx.device.id,
    ).update({"revoked": True}, synchronize_session=False)
    _audit(db, "devices_revoked_others", user_id=ctx.user.id,
           device_id=ctx.device.id, ip=ctx.ip, detail={"count": n})
    _alert(bg, ctx.user, "All other admin devices removed",
           f"{n} device(s) were removed from “{ctx.device.name}”.")
    db.commit()
    return {"revoked": n}


@router.post("/recovery-codes/regenerate")
def admin_recovery_regen(payload: PasswordIn, bg: BackgroundTasks,
                         ctx: AdminCtx = Depends(admin_ctx),
                         db: Session = Depends(get_db)):
    require_full(ctx)
    _step_up(ctx, payload.password)
    codes = _gen_recovery_codes(db, ctx.user.id)
    _audit(db, "recovery_codes_regenerated", user_id=ctx.user.id,
           device_id=ctx.device.id, ip=ctx.ip)
    _alert(bg, ctx.user, "New admin recovery codes",
           f"Recovery codes were regenerated from “{ctx.device.name}”. Old "
           "codes no longer work.")
    db.commit()
    return {"recovery_codes": codes}


# ── "Not me — lock admin" ───────────────────────────────────────────────────

@router.post("/lock-now")
def admin_lock_now(bg: BackgroundTasks, ctx: AdminCtx = Depends(admin_ctx),
                   db: Session = Depends(get_db)):
    _freeze(db, ctx.user, "locked from admin panel", ctx.ip, ctx.device.id)
    _alert(bg, ctx.user, "Admin locked",
           f"Admin was locked from “{ctx.device.name}”. Change your Ozily "
           "password, then sign in from a trusted device to unlock.")
    db.commit()
    return {"locked": True}


_LOCK_PAGE = """<!doctype html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Ozily Admin</title><style>body{{font-family:system-ui,sans-serif;
background:#0f0f14;color:#eee;display:flex;min-height:100vh;align-items:center;
justify-content:center;margin:0;padding:16px}}.c{{max-width:420px;background:#1b1b24;
border-radius:16px;padding:24px}}h1{{font-size:20px}}button{{background:#c62828;
color:#fff;border:0;border-radius:10px;padding:12px 18px;font-size:16px}}</style>
</head><body><div class="c">{body}</div></body></html>"""


def _lock_user_from(t: str, db: Session) -> Optional[User]:
    try:
        claims = jwt.decode(t or "", SECRET_KEY, algorithms=[ALGORITHM])
    except JWTError:
        return None
    if claims.get("typ") != "admin_lock":
        return None
    email = (claims.get("sub") or "").lower()
    return db.query(User).filter(sa_func.lower(User.email) == email).first()


@router.get("/lock", response_class=HTMLResponse, include_in_schema=False)
def admin_lock_page(t: str = "", db: Session = Depends(get_db)):
    # GET only shows a button (mail scanners pre-fetch links — they must not
    # trigger the lock); the POST below does it.
    if not _lock_user_from(t, db):
        return HTMLResponse(_LOCK_PAGE.format(
            body="<h1>Link expired</h1><p>Open the admin panel on a trusted "
                 "device and use “Lock admin”.</p>"), status_code=400)
    return HTMLResponse(_LOCK_PAGE.format(body=(
        "<h1>Lock Ozily Admin?</h1><p>This ends every admin session and blocks "
        "admin sign-in until you change your Ozily password.</p>"
        f'<form method="post" action="/admin/api/lock?t={t}">'
        '<button type="submit">Lock admin now</button></form>')))


@router.post("/lock", response_class=HTMLResponse, include_in_schema=False)
def admin_lock_post(request: Request, bg: BackgroundTasks, t: str = "",
                    db: Session = Depends(get_db)):
    user = _lock_user_from(t, db)
    if not user:
        return HTMLResponse(_LOCK_PAGE.format(body="<h1>Link expired</h1>"),
                            status_code=400)
    _freeze(db, user, "locked from alert email", _client_ip(request))
    _alert(bg, user, "Admin locked",
           "Admin was locked from the alert email. Change your Ozily password, "
           "then sign in from a trusted device to unlock.")
    db.commit()
    return HTMLResponse(_LOCK_PAGE.format(body=(
        "<h1>Admin locked 🔒</h1><p>All admin sessions are ended. Change your "
        "Ozily password in the app, then sign in to the admin panel from one "
        "of your trusted devices to unlock it.</p>")))


# ── Audit log ───────────────────────────────────────────────────────────────

@router.get("/audit")
def admin_audit(limit: int = 100, before_id: Optional[int] = None,
                ctx: AdminCtx = Depends(admin_ctx),
                db: Session = Depends(get_db)):
    q = db.query(AdminAuditLog).filter(
        (AdminAuditLog.user_id == ctx.user.id) | (AdminAuditLog.user_id.is_(None)))
    if before_id:
        q = q.filter(AdminAuditLog.id < before_id)
    rows = q.order_by(AdminAuditLog.id.desc()).limit(max(1, min(limit, 200))).all()
    names = {d.id: d.name for d in db.query(AdminDevice).filter(
        AdminDevice.user_id == ctx.user.id).all()}
    return {"entries": [{
        "id": r.id, "at": _iso(r.at), "action": r.action, "target": r.target,
        "detail": json.loads(r.detail) if r.detail else None, "ip": r.ip,
        "ok": r.ok, "device": names.get(r.device_id),
    } for r in rows]}


# ── Metrics (Phase 1, read-only) ────────────────────────────────────────────

_TZ = "Africa/Dar_es_Salaam"
_TZ_OFFSET_H = 3


def _is_pg(db: Session) -> bool:
    return db.bind.dialect.name == "postgresql"


def _daily(db: Session, table: str, col: str, days: int,
           where: str = "") -> list:
    since = _now() - timedelta(days=days)
    extra = f" AND {where}" if where else ""
    if _is_pg(db):
        sql = (f"SELECT to_char(({col} AT TIME ZONE '{_TZ}')::date, 'YYYY-MM-DD')"
               f" AS d, COUNT(*) FROM {table} WHERE {col} >= :since{extra}"
               " GROUP BY 1")
    else:
        sql = (f"SELECT date(datetime({col}, '+{_TZ_OFFSET_H} hours')) AS d,"
               f" COUNT(*) FROM {table} WHERE {col} >= :since{extra} GROUP BY 1")
    got = {str(r[0]): int(r[1]) for r in db.execute(text(sql), {"since": since})}
    local_today = (_now() + timedelta(hours=_TZ_OFFSET_H)).date()
    out = []
    for i in range(days - 1, -1, -1):
        d = (local_today - timedelta(days=i)).isoformat()
        out.append({"date": d, "count": got.get(d, 0)})
    return out


@router.get("/metrics/overview")
def metrics_overview(ctx: AdminCtx = Depends(admin_ctx),
                     db: Session = Depends(get_db)):
    import websocket_manager
    now = _now()
    total = db.query(User).count()

    def since(col, delta):
        return db.query(User).filter(col >= now - delta).count()

    local_midnight = (now + timedelta(hours=_TZ_OFFSET_H)).replace(
        hour=0, minute=0, second=0, microsecond=0) - timedelta(hours=_TZ_OFFSET_H)
    online_ids = [uid for uid, socks in websocket_manager.connected_users.items()
                  if socks]
    retention = {}
    for n in (1, 7, 30):
        cutoff = now - timedelta(days=n)
        cohort = db.query(User).filter(User.created_at.isnot(None),
                                       User.created_at <= cutoff).all()
        kept = 0
        for u in cohort:
            ca, ls = _aware(u.created_at), _aware(u.last_seen)
            if ca and ls and ls >= ca + timedelta(days=n):
                kept += 1
        retention[f"d{n}"] = {"cohort": len(cohort), "returned": kept,
                              "pct": round(100 * kept / len(cohort), 1)
                              if cohort else None}
    try:
        from live_session import MANAGER
        live_now = len(MANAGER.sessions)
    except Exception:
        live_now = None
    return {
        "users_total": total,
        "new_today": db.query(User).filter(User.created_at >= local_midnight).count(),
        "new_7d": since(User.created_at, timedelta(days=7)),
        "new_30d": since(User.created_at, timedelta(days=30)),
        "online_now": len(online_ids),
        "active_24h": since(User.last_seen, timedelta(hours=24)),
        "active_7d": since(User.last_seen, timedelta(days=7)),
        "active_30d": since(User.last_seen, timedelta(days=30)),
        "retention": retention,
        "listen_together_now": live_now,
        "generated_at": _iso(now),
        "note": "Join dates before 26 Oct 2026 are estimated from first activity.",
    }


@router.get("/metrics/wallets")
def metrics_wallets(ctx: AdminCtx = Depends(admin_ctx),
                    db: Session = Depends(get_db)):
    """Wallet Diary in numbers. Counts only: amounts and notes are locked on
    people's phones (the server can't read them), and My Wallet Diary lives
    on each device — so this is how much it's used, never what's in it."""
    import compat
    from models import (AppInstall, OurWallet, OurWalletEntry,
                        OurWalletJoinRequest, OurWalletMember, PochiWalletName,
                        PochiWalletNameUse, PochiCategoryName)
    now = _now()
    on = db.query(OurWallet).filter(OurWallet.enabled.is_(True))
    groups_on = on.filter(OurWallet.kind == "group").count()
    pairs_on = on.filter(OurWallet.kind == "space").count()
    groups_off = db.query(OurWallet).filter(
        OurWallet.kind == "group", OurWallet.enabled.is_(False)).join(
        OurWalletMember, OurWalletMember.wallet_id == OurWallet.id).distinct().count()
    on_ids = [w.id for w in on.all()]
    people_in = {r.user_id for r in db.query(OurWalletMember.user_id).filter(
        OurWalletMember.wallet_id.in_(on_ids),
        OurWalletMember.status == "in").all()} if on_ids else set()
    # Of those, whose Aluta can't show it yet (invited or not).
    builds = {r.user_id: r.build for r in db.query(AppInstall).filter(
        AppInstall.user_id.in_(people_in)).all()} if people_in else {}
    behind = sum(1 for u in people_in
                 if not compat.build_supports(builds.get(u), "our_wallet"))
    # Chat proposals waiting for the other person (one has agreed, still off).
    from sqlalchemy import func as _f
    waiting_pairs = db.query(OurWalletMember.wallet_id).join(
        OurWallet, OurWallet.id == OurWalletMember.wallet_id).filter(
        OurWallet.kind == "space", OurWallet.enabled.is_(False),
        OurWalletMember.status == "in").group_by(
        OurWalletMember.wallet_id).having(
        _f.count(OurWalletMember.id) == 1).count()

    E = OurWalletEntry
    def entries_since(delta):
        return db.query(E).filter(E.created_at >= now - delta).count()
    active_7d = db.query(E.wallet_id).filter(
        E.created_at >= now - timedelta(days=7)).distinct().count()
    posters_30d = db.query(E.author_id).filter(
        E.created_at >= now - timedelta(days=30),
        E.author_id.isnot(None)).distinct().count()
    ticks = {k: db.query(E).filter(E.confirm == k).count()
             for k in ("waiting", "ok", "no")}
    corrections = db.query(E).filter(E.corrects.isnot(None)).count()

    # Entries per day, last 30 days (East Africa time).
    days = []
    local_today = (now + timedelta(hours=_TZ_OFFSET_H)).date()
    start_local = datetime.combine(local_today - timedelta(days=29),
                                   datetime.min.time())
    start_utc = (start_local - timedelta(hours=_TZ_OFFSET_H)).replace(
        tzinfo=timezone.utc)
    per_day = {}
    for (ts,) in db.query(E.created_at).filter(E.created_at >= start_utc).all():
        d = (_aware(ts) + timedelta(hours=_TZ_OFFSET_H)).date()
        per_day[d] = per_day.get(d, 0) + 1
    for i in range(30):
        d = local_today - timedelta(days=29 - i)
        days.append({"date": d.isoformat(), "count": per_day.get(d, 0)})

    R = OurWalletJoinRequest
    requests_30d = {k: db.query(R).filter(
        R.state == k, R.created_at >= now - timedelta(days=30)).count()
        for k in ("open", "accepted", "declined", "expired", "withdrawn")}

    from models import Feedback
    W = db.query(Feedback).filter(Feedback.area == "wallet")
    reports = {
        "new": W.filter(Feedback.status == "new").count(),
        "open": W.filter(Feedback.status.in_(("new", "seen", "planned", "working"))).count(),
        "done": W.filter(Feedback.status == "done").count(),
        "d30": W.filter(Feedback.created_at >= now - timedelta(days=30)).count(),
        "total": W.count(),
    }

    names_total = db.query(PochiWalletName).count()
    names_hidden = db.query(PochiWalletName).filter(
        PochiWalletName.hidden.is_(True)).count()
    name_adders = db.query(PochiWalletNameUse.user_hash).distinct().count()
    cat_counts = {s: db.query(PochiCategoryName)
                  .filter(PochiCategoryName.status == s).count()
                  for s in ("pending", "held", "live", "hidden", "banned")}

    return {
        "shared": {
            "groups_on": groups_on,
            "groups_off": groups_off,          # turned on once, now off
            "pairs_on": pairs_on,              # couples + two friends' chat wallets
            "pairs_waiting": waiting_pairs,    # proposed, not yet agreed
            "people_in": len(people_in),
            "people_on_old_app": behind,
        },
        "entries": {
            "total": db.query(E).count(),
            "d1": entries_since(timedelta(days=1)),
            "d7": entries_since(timedelta(days=7)),
            "d30": entries_since(timedelta(days=30)),
            "active_wallets_7d": active_7d,
            "posters_30d": posters_30d,
            "corrections": corrections,
            "ticks": ticks,
            "days": days,
        },
        "requests_30d": requests_30d,
        "reports": reports,
        "names": {"total": names_total, "hidden": names_hidden,
                  "people_adding": name_adders},
        "categories": cat_counts,
        "generated_at": _iso(now),
        "note": ("Counts only — amounts and notes are locked on people's "
                 "phones, and My Wallet Diary itself stays on each device."),
    }


@router.get("/metrics/online")
def metrics_online(ctx: AdminCtx = Depends(admin_ctx),
                   db: Session = Depends(get_db)):
    import websocket_manager
    from models import UserDevice
    ids = [uid for uid, socks in websocket_manager.connected_users.items() if socks]
    users = db.query(User).filter(User.id.in_(ids)).all() if ids else []
    plat = {}
    if ids:
        for d in db.query(UserDevice).filter(UserDevice.user_id.in_(ids)).order_by(
                UserDevice.last_seen.desc()).all():
            plat.setdefault(d.user_id, d.platform)
    return {"online": [{"id": u.id, "username": u.username,
                        "platform": plat.get(u.id),
                        "last_seen": _iso(u.last_seen)} for u in users]}


@router.get("/metrics/signups")
def metrics_signups(days: int = 30, ctx: AdminCtx = Depends(admin_ctx),
                    db: Session = Depends(get_db)):
    days = max(7, min(days, 365))
    return {"days": _daily(db, "users", "created_at", days)}


PLATFORM_LABELS = {
    "android": "Android app", "windows": "Windows app", "ios": "iPhone app",
    "macos": "Mac app", "linux": "Linux app", "web-ios": "Web · iPhone/iPad",
    "web-android": "Web · Android", "web-desktop": "Web · computer",
}


@router.get("/metrics/devices")
def metrics_devices(days: int = 30, ctx: AdminCtx = Depends(admin_ctx),
                    db: Session = Depends(get_db)):
    from models import UserDevice
    days = max(1, min(days, 365))
    rows = db.query(UserDevice).filter(
        UserDevice.last_seen >= _now() - timedelta(days=days)).all()
    by_plat, by_ver = {}, {}
    for r in rows:
        by_plat.setdefault(r.platform, set()).add(r.user_id)
        v = r.app_version or "unknown"
        by_ver.setdefault(v, set()).add(r.user_id)
    users = set(r.user_id for r in rows)
    plats = sorted(({"platform": p, "label": PLATFORM_LABELS.get(p, p),
                     "users": len(s)} for p, s in by_plat.items()),
                   key=lambda x: -x["users"])
    vers = sorted(({"version": v, "users": len(s)} for v, s in by_ver.items()),
                  key=lambda x: -x["users"])[:10]
    return {"window_days": days, "users_reporting": len(users),
            "installs": len(rows), "platforms": plats, "versions": vers,
            "note": "Counts start once people open an app version that "
                    "reports its device (26 Oct 2026 onwards)."}


@router.get("/metrics/storage")
def metrics_storage(ctx: AdminCtx = Depends(admin_ctx),
                    db: Session = Depends(get_db)):
    out: dict = {}
    live = ("(data IS NOT NULL OR obj IS NOT NULL) AND purged_at IS NULL")
    cat = ("CASE WHEN mime LIKE 'image/%' THEN 'photos' "
           "WHEN mime LIKE 'video/%' THEN 'videos' "
           "WHEN mime LIKE 'audio/%' THEN 'audio' ELSE 'files' END")
    rows = db.execute(text(
        f"SELECT {cat} AS k, COUNT(*), COALESCE(SUM(size),0) FROM media_assets "
        f"WHERE {live} GROUP BY 1")).fetchall()
    out["media_by_kind"] = [{"kind": r[0], "files": int(r[1]),
                             "bytes": int(r[2])} for r in rows]
    out["media_live_bytes"] = sum(x["bytes"] for x in out["media_by_kind"])
    out["media_live_files"] = sum(x["files"] for x in out["media_by_kind"])
    out["media_purged_rows"] = int(db.execute(text(
        "SELECT COUNT(*) FROM media_assets WHERE (data IS NULL "
        "AND obj IS NULL) OR purged_at IS NOT NULL")).scalar() or 0)
    top = db.execute(text(
        f"SELECT uploader_id, COUNT(*), COALESCE(SUM(size),0) FROM media_assets "
        f"WHERE {live} AND uploader_id IS NOT NULL GROUP BY uploader_id "
        "ORDER BY 3 DESC LIMIT 10")).fetchall()
    names = {u.id: u.username for u in db.query(User).filter(
        User.id.in_([int(r[0]) for r in top])).all()} if top else {}
    out["top_uploaders"] = [{"user_id": int(r[0]),
                             "username": names.get(int(r[0])),
                             "files": int(r[1]), "bytes": int(r[2])} for r in top]
    if _is_pg(db):
        out["database_bytes"] = int(db.execute(text(
            "SELECT pg_database_size(current_database())")).scalar() or 0)
        tables = db.execute(text(
            "SELECT relname, pg_total_relation_size(c.oid) FROM pg_class c "
            "JOIN pg_namespace n ON n.oid = c.relnamespace "
            "WHERE c.relkind = 'r' AND n.nspname = 'public' "
            "ORDER BY 2 DESC LIMIT 8")).fetchall()
        out["largest_tables"] = [{"table": r[0], "bytes": int(r[1])}
                                 for r in tables]
    else:
        out["database_bytes"] = None
        out["largest_tables"] = []
    return out


@router.get("/metrics/relay")
def metrics_relay(ctx: AdminCtx = Depends(admin_ctx),
                  db: Session = Depends(get_db)):
    """The call relay (turn.ozilane.com): the latest report its box pushed
    (see webrtc.relay_report). Online = reported in the last 3 minutes."""
    from models import RelayStatus
    out = []
    now = datetime.now(timezone.utc)
    for r in db.query(RelayStatus).order_by(RelayStatus.name).all():
        at = r.reported_at
        if at is not None and at.tzinfo is None:
            at = at.replace(tzinfo=timezone.utc)
        age = int((now - at).total_seconds()) if at else None
        try:
            data = json.loads(r.payload or "{}")
        except Exception:
            data = {}
        out.append({"name": r.name,
                    "reported_at": at.isoformat() if at else None,
                    "age_s": age,
                    "online": age is not None and age < 180,
                    "data": data})
    return {"configured": bool(os.getenv("TURN_SHARED_SECRET")),
            "relays": out}


@router.get("/metrics/activity")
def metrics_activity(days: int = 14, ctx: AdminCtx = Depends(admin_ctx),
                     db: Session = Depends(get_db)):
    days = max(7, min(days, 90))
    return {
        "messages": _daily(db, "messages", "timestamp", days),
        "hearts": _daily(db, "messages", "timestamp", days,
                         "message_type = 'heart'"),
        "voice_notes": _daily(db, "messages", "timestamp", days,
                              "message_type = 'audio'"),
    }


# ── Feedback (from the app's "Send feedback" page) ──────────────────────────

class FeedbackUpdateIn(BaseModel):
    status: Optional[str] = None     # new | seen | planned | done | wontfix
    reply: Optional[str] = None      # shown to the person in the app


# working: the team has started on it ("Being fixed") — set when an admin
# copies the report for Claude.
_FB_STATUSES = {"new", "seen", "planned", "working", "done", "wontfix"}


@router.get("/feedback")
def admin_feedback(status: Optional[str] = None, kind: Optional[str] = None,
                   area: Optional[str] = None, limit: int = 50, before_id: Optional[int] = None,
                   ctx: AdminCtx = Depends(admin_ctx),
                   db: Session = Depends(get_db)):
    from models import Feedback, UserDevice
    q = db.query(Feedback)
    if status in _FB_STATUSES:
        q = q.filter(Feedback.status == status)
    if kind:
        q = q.filter(Feedback.kind == kind)
    if area:
        q = q.filter(Feedback.area == area)
    if before_id:
        q = q.filter(Feedback.id < before_id)
    rows = q.order_by(Feedback.id.desc()).limit(max(1, min(limit, 100))).all()
    uids = {r.user_id for r in rows}
    users = {u.id: u for u in db.query(User).filter(User.id.in_(uids)).all()} \
        if uids else {}
    counts = {s: 0 for s in _FB_STATUSES}
    cq = db.query(Feedback.status, sa_func.count(Feedback.id))
    if area:
        cq = cq.filter(Feedback.area == area)
    for st, n in cq.group_by(Feedback.status).all():
        counts[st] = int(n)
    avg = db.query(sa_func.avg(Feedback.rating)).filter(
        Feedback.rating.isnot(None)).scalar()
    from routers.feedback import out as fb_out
    entries = []
    for r in rows:
        u = users.get(r.user_id)
        e = fb_out(r)
        e.update({
            "user_id": r.user_id,
            "username": u.username if u else None,
            "platform": r.platform,
            "app_version": r.app_version,
        })
        entries.append(e)
    return {"entries": entries, "counts": counts,
            "average_rating": round(float(avg), 2) if avg is not None else None}


class FeedbackWorkingIn(BaseModel):
    ids: list[int] = []


def _tell_working(bg: BackgroundTasks, rows: list) -> None:
    """One quiet push per person: the team has started fixing it."""
    people = {}
    for r in rows:
        people.setdefault(r.user_id, r)
    if not people:
        return

    def _push(items=tuple((u, r.id, r.kind or "") for u, r in people.items())):
        try:
            from push import send_push_to_user
            for uid, fid, kind in items:
                what = {"idea": "idea", "problem": "problem report",
                        "help": "help request"}.get(kind, "feedback")
                send_push_to_user(uid, {"type": "feedback_update",
                                        "title": f"🛠️ We're working on your {what}",
                                        "body": "You'll hear from us when it's fixed",
                                        "feedback_id": str(fid)})
        except Exception as e:  # noqa: BLE001
            print(f"[feedback] working push failed: {e}")
    bg.add_task(_push)


@router.post("/feedback/working")
def admin_feedback_working(payload: FeedbackWorkingIn, bg: BackgroundTasks,
                           ctx: AdminCtx = Depends(admin_ctx),
                           db: Session = Depends(get_db)):
    """Copied for Claude: these reports are now being fixed. Only ones not
    yet started move (new / seen / planned); the person is told once."""
    from models import Feedback
    ids = [int(i) for i in (payload.ids or [])][:200]
    if not ids:
        return {"ok": True, "updated": 0}
    rows = (db.query(Feedback)
            .filter(Feedback.id.in_(ids),
                    Feedback.status.in_(("new", "seen", "planned")))
            .all())
    now = _now()
    for r in rows:
        r.status = "working"
        r.updated_at = now
    _audit(db, "feedback_working", user_id=ctx.user.id, device_id=ctx.device.id,
           ip=ctx.ip, detail={"ids": [r.id for r in rows]})
    db.commit()
    _tell_working(bg, rows)
    return {"ok": True, "updated": len(rows)}


@router.post("/feedback/{feedback_id}")
def admin_feedback_update(feedback_id: int, payload: FeedbackUpdateIn,
                          bg: BackgroundTasks,
                          ctx: AdminCtx = Depends(admin_ctx),
                          db: Session = Depends(get_db)):
    require_full(ctx)
    from models import Feedback
    from routers.feedback import out as fb_out
    f = db.query(Feedback).filter(Feedback.id == feedback_id).first()
    if not f:
        raise HTTPException(404, "No such feedback")
    changes = {}
    moved = False      # the status really changed
    new_reply = False  # a reply they haven't seen yet
    if payload.status is not None:
        if payload.status not in _FB_STATUSES:
            raise HTTPException(400, "Unknown status")
        moved = payload.status != f.status
        changes["status"] = [f.status, payload.status]
        f.status = payload.status
    if payload.reply is not None:
        reply = payload.reply.strip()[:2000]
        new_reply = bool(reply) and reply != (f.admin_note or "").strip()
        changes["reply"] = bool(reply)
        f.admin_note = reply or None
    f.updated_at = _now()
    # Let the person know their voice was heard (a reply, or it's planned/done).
    tell = None
    what = {"idea": "idea", "problem": "problem report", "praise": "note",
            "help": "help request"}.get(f.kind or "", "feedback")
    snippet = ""
    # Only what changed is told: the same status or reply sent again (a
    # double tap, a reply saved unedited) sends nothing.
    if moved and f.admin_note and payload.status in ("planned", "done", "wontfix"):
        # Resolved, planned or not planned with a reply: one notification
        # saying so, the reply as its text — not "replied" and then the
        # status one after another.
        tell = {"done": f"✅ Fixed — your {what}",
                "planned": f"🛠️ Your {what} is planned",
                "wontfix": f"Your {what}: not planned for now"}[payload.status]
        snippet = f.admin_note[:140]
    elif new_reply:
        tell = f"💬 The Ozily team replied to your {what}"
        snippet = payload.reply.strip()[:140]
    elif moved and payload.status in ("planned", "done"):
        tell = (f"🛠️ Your {what} is planned" if payload.status == "planned"
                else f"✅ Your {what} is done")
        snippet = (f.message or "")[:100]
    if tell:
        def _push(uid=f.user_id, title=tell, body=snippet, fid=f.id):
            try:
                from push import send_push_to_user
                send_push_to_user(uid, {"type": "feedback_update",
                                        "title": title,
                                        "body": body or "Tap to see it",
                                        "feedback_id": str(fid)})
            except Exception as e:  # noqa: BLE001
                print(f"[feedback] user push failed: {e}")
        bg.add_task(_push)
    _audit(db, "feedback_updated", user_id=ctx.user.id, device_id=ctx.device.id,
           target=f.id, ip=ctx.ip, detail=changes)
    db.commit()
    return fb_out(f)


# ── Shared wallet names (My Wallet Diary) ───────────────────────────────────
# Names people add for wallets that aren't built in (a SACCOS, a VICOBA…),
# offered to everyone (routers/pochi_names.py). Only the name, type and
# colour — never who uses it. Hiding one takes it out of everyone's list;
# people who already use it keep their own copy.

class WalletNameUpdateIn(BaseModel):
    hidden: bool


def _wallet_name_out(n) -> dict:
    return {
        "id": n.id, "name": n.name, "kind": n.kind, "color": n.color,
        "users": n.users or 0, "hidden": bool(n.hidden),
        "created_at": n.created_at.isoformat() if n.created_at else None,
    }


@router.get("/wallet-names")
def admin_wallet_names(q: Optional[str] = None, hidden: Optional[bool] = None,
                       limit: int = 100,
                       ctx: AdminCtx = Depends(admin_ctx),
                       db: Session = Depends(get_db)):
    from models import PochiWalletName
    query = db.query(PochiWalletName)
    if q and q.strip():
        query = query.filter(PochiWalletName.name.ilike(f"%{q.strip()[:40]}%"))
    if hidden is not None:
        query = query.filter(PochiWalletName.hidden.is_(bool(hidden)))
    rows = (query.order_by(PochiWalletName.created_at.desc())
            .limit(max(1, min(limit, 300))).all())
    shown = db.query(PochiWalletName).filter(
        PochiWalletName.hidden.is_(False)).count()
    hid = db.query(PochiWalletName).filter(
        PochiWalletName.hidden.is_(True)).count()
    return {"names": [_wallet_name_out(n) for n in rows],
            "counts": {"shown": shown, "hidden": hid}}


@router.post("/wallet-names/{name_id}")
def admin_wallet_name_update(name_id: int, payload: WalletNameUpdateIn,
                             ctx: AdminCtx = Depends(admin_ctx),
                             db: Session = Depends(get_db)):
    require_full(ctx)
    from models import PochiWalletName
    n = db.get(PochiWalletName, name_id)
    if n is None:
        raise HTTPException(404, "No such wallet name")
    n.hidden = bool(payload.hidden)
    _audit(db, "wallet_name_hidden" if n.hidden else "wallet_name_shown",
           user_id=ctx.user.id, device_id=ctx.device.id, target=n.id,
           ip=ctx.ip, detail={"name": n.name})
    db.commit()
    return _wallet_name_out(n)


# ── "This is my number now" (routers/phone_claims.py) ───────────────────────
# Someone's new SIM carries a number another account holds. The holder can
# let it go themselves; when they say it's still theirs (or don't answer),
# the team decides here.

class PhoneClaimActionIn(BaseModel):
    action: str  # approve | reject


@router.get("/phone-claims")
def admin_phone_claims(status: Optional[str] = None,
                       ctx: AdminCtx = Depends(admin_ctx),
                       db: Session = Depends(get_db)):
    from models import PhoneClaim, User as _U
    from routers.phone_claims import claim_out
    q = db.query(PhoneClaim)
    if status in ("open", "disputed", "approved", "rejected"):
        q = q.filter(PhoneClaim.status == status)
    rows = q.order_by(PhoneClaim.id.desc()).limit(200).all()
    holders = {u.id: u for u in db.query(_U).filter(
        _U.id.in_([c.holder_id for c in rows if c.holder_id])).all()} if rows else {}
    out = []
    for c in rows:
        o = claim_out(c)
        h = holders.get(c.holder_id)
        o["holder"] = ({"username": h.username, "email": h.email,
                        "last_seen": _iso(h.last_seen) if getattr(h, "last_seen", None) else None,
                        "still_has_number": h.phone == c.phone} if h else None)
        out.append(o)
    counts = {s: db.query(PhoneClaim).filter(PhoneClaim.status == s).count()
              for s in ("open", "disputed")}
    return {"claims": out, "counts": counts}


@router.post("/phone-claims/{claim_id}")
def admin_phone_claim_action(claim_id: int, payload: PhoneClaimActionIn,
                             ctx: AdminCtx = Depends(admin_ctx),
                             db: Session = Depends(get_db)):
    require_full(ctx)
    from models import PhoneClaim
    from routers.phone_claims import claim_out, move_number, _notify
    c = db.get(PhoneClaim, claim_id)
    if c is None or c.status not in ("open", "disputed"):
        raise HTTPException(404, "No open claim")
    if payload.action == "approve":
        move_number(db, c)
        if c.holder_id:
            _notify(c.holder_id, "📱 Your number was moved",
                    f"{c.phone} now belongs to its new owner. Add your current "
                    "number in Profile — everything else stays.")
    elif payload.action == "reject":
        c.status = "rejected"
        c.decided_at = _now()
    else:
        raise HTTPException(400, "Unknown action")
    _audit(db, f"phone_claim_{payload.action}", user_id=ctx.user.id,
           device_id=ctx.device.id, target=c.id, ip=ctx.ip,
           detail={"phone": c.phone})
    db.commit()
    return claim_out(c)


# ── Shared category names (My Wallet Diary) ─────────────────────────────────
# Category names people added, shared by agreement (routers/pochi_categories
# .py): live once THRESHOLD people added the same name, keywords once
# THRESHOLD gave the same word; hidden after reports until looked at. Here
# the team sees everything, including names not shared yet, and can show,
# hide or ban a name, ban a keyword, and keep the block list.

class CategoryNameActionIn(BaseModel):
    action: str  # show | hide | ban | unban


class CategoryWordActionIn(BaseModel):
    banned: bool


class BlockedWordsIn(BaseModel):
    words: List[str]


def _category_out(c, words) -> dict:
    return {
        "id": c.id, "sw": c.sw, "en": c.en, "income": c.side == "in",
        "icon": c.icon, "color": c.color, "users": c.users or 0,
        "reports": c.reports or 0, "status": c.status,
        "reviewed": bool(c.reviewed),
        "created_at": _iso(c.created_at), "live_at": _iso(c.live_at),
        "words": [{"id": w.id, "word": w.word, "users": w.users or 0,
                   "banned": bool(w.banned)} for w in words],
    }


@router.get("/category-names")
def admin_category_names(q: Optional[str] = None, status: Optional[str] = None,
                         limit: int = 150,
                         ctx: AdminCtx = Depends(admin_ctx),
                         db: Session = Depends(get_db)):
    from models import PochiCategoryName, PochiCategoryWord
    from routers.pochi_categories import THRESHOLD, REPORTS_TO_HIDE
    query = db.query(PochiCategoryName)
    if q and q.strip():
        like = f"%{q.strip()[:40]}%"
        query = query.filter((PochiCategoryName.sw.ilike(like))
                             | (PochiCategoryName.en.ilike(like)))
    if status in ("pending", "held", "live", "hidden", "banned"):
        query = query.filter(PochiCategoryName.status == status)
    rows = (query.order_by(PochiCategoryName.reports.desc(),
                           PochiCategoryName.users.desc(),
                           PochiCategoryName.created_at.desc())
            .limit(max(1, min(limit, 300))).all())
    words = {}
    if rows:
        for w in (db.query(PochiCategoryWord)
                  .filter(PochiCategoryWord.cat_id.in_([c.id for c in rows]))
                  .order_by(PochiCategoryWord.users.desc())):
            words.setdefault(w.cat_id, []).append(w)
    counts = {s: db.query(PochiCategoryName)
              .filter(PochiCategoryName.status == s).count()
              for s in ("pending", "held", "live", "hidden", "banned")}
    return {"categories": [_category_out(c, words.get(c.id, [])[:30]) for c in rows],
            "counts": counts, "threshold": THRESHOLD,
            "reports_to_hide": REPORTS_TO_HIDE}


@router.post("/category-names/{cat_id}")
def admin_category_name_action(cat_id: int, payload: CategoryNameActionIn,
                               ctx: AdminCtx = Depends(admin_ctx),
                               db: Session = Depends(get_db)):
    require_full(ctx)
    from models import PochiCategoryName, PochiCategoryWord
    from routers.pochi_categories import THRESHOLD
    c = db.get(PochiCategoryName, cat_id)
    if c is None:
        raise HTTPException(404, "No such category name")
    a = payload.action
    if a == "show":
        # Kept by the team: live even before THRESHOLD, and reports no
        # longer hide it by themselves.
        c.status, c.reviewed = "live", True
        c.live_at = c.live_at or _now()
    elif a == "hide":
        c.status = "hidden"
    elif a == "ban":
        c.status = "banned"
    elif a == "unban":
        c.status = "live" if (c.users or 0) >= THRESHOLD else "pending"
        c.reviewed = True
    else:
        raise HTTPException(400, "Unknown action")
    _audit(db, f"category_name_{a}", user_id=ctx.user.id, device_id=ctx.device.id,
           target=c.id, ip=ctx.ip, detail={"sw": c.sw, "en": c.en})
    db.commit()
    words = (db.query(PochiCategoryWord).filter(PochiCategoryWord.cat_id == c.id)
             .order_by(PochiCategoryWord.users.desc()).limit(30).all())
    return _category_out(c, words)


@router.post("/category-words/{word_id}")
def admin_category_word(word_id: int, payload: CategoryWordActionIn,
                        ctx: AdminCtx = Depends(admin_ctx),
                        db: Session = Depends(get_db)):
    require_full(ctx)
    from models import PochiCategoryWord
    w = db.get(PochiCategoryWord, word_id)
    if w is None:
        raise HTTPException(404, "No such keyword")
    w.banned = bool(payload.banned)
    _audit(db, "category_word_banned" if w.banned else "category_word_allowed",
           user_id=ctx.user.id, device_id=ctx.device.id, target=w.id,
           ip=ctx.ip, detail={"word": w.word})
    db.commit()
    return {"id": w.id, "word": w.word, "users": w.users or 0, "banned": w.banned}


@router.get("/blocked-words")
def admin_blocked_words(ctx: AdminCtx = Depends(admin_ctx),
                        db: Session = Depends(get_db)):
    from models import PochiBlockedWord
    from routers.pochi_categories import DEFAULT_BLOCKED
    return {"builtin": len(DEFAULT_BLOCKED),
            "words": sorted(w for (w,) in db.query(PochiBlockedWord.word).all())}


@router.post("/blocked-words")
def admin_set_blocked_words(payload: BlockedWordsIn,
                            ctx: AdminCtx = Depends(admin_ctx),
                            db: Session = Depends(get_db)):
    require_full(ctx)
    from models import PochiBlockedWord
    want = sorted({" ".join(w.lower().split()) for w in payload.words
                   if w and w.strip() and len(w.strip()) <= 40})[:500]
    have = {b.word: b for b in db.query(PochiBlockedWord).all()}
    for word, b in have.items():
        if word not in want:
            db.delete(b)
    for word in want:
        if word not in have:
            db.add(PochiBlockedWord(word=word))
    _audit(db, "blocked_words_set", user_id=ctx.user.id, device_id=ctx.device.id,
           target=None, ip=ctx.ip, detail={"count": len(want)})
    db.commit()
    return {"words": want}


# ── Wallet Diary formats learned together ───────────────────────────────────
# What people's apps taught (routers/wallet_formats.py): shapes only — words
# and tags, never values or who. Shared automatically when 5 people agree
# with no one disagreeing within 30 days; here the team sees the rest
# (disagreements, too few yet) and can promote, revoke or reset one.

class WalletFormatActionIn(BaseModel):
    action: str  # promote | revoke | reset


@router.get("/wallet-formats")
def admin_wallet_formats(ctx: AdminCtx = Depends(admin_ctx),
                         db: Session = Depends(get_db)):
    from models import WalletFormat, WalletFormatVote
    from routers.wallet_formats import AGREE, WINDOW_DAYS, tally
    import trust
    since = datetime.now(timezone.utc) - timedelta(days=WINDOW_DAYS)
    fps = {fp for (fp,) in db.query(WalletFormatVote.fp).filter(
        WalletFormatVote.created_at >= since).distinct()}
    formats = {f.fp: f for f in db.query(WalletFormat).all()}
    fps |= set(formats)
    items = []
    for fp in fps:
        by = tally(db, fp)
        lessons = sorted(
            # People as the rules count them (trust.py: established, one
            # person per number or install), and the raw accounts.
            ({"people": trust.distinct_people(db, [v.user_id for v in vs]),
              "accounts": len({v.user_id for v in vs}),
              "roles": json.loads(vs[-1].roles), "kind": vs[-1].kind,
              "provider": vs[-1].provider or "", "shape": vs[-1].shape}
             for vs in by.values()), key=lambda x: -x["people"])
        f = formats.get(fp)
        status = (f.status if f is not None
                  else "disagree" if len(lessons) > 1 else "waiting")
        last = max((v.created_at for vs in by.values() for v in vs), default=None)
        items.append({
            "fp": fp, "status": status, "lessons": lessons,
            "people": sum(x["people"] for x in lessons),
            "shape": f.shape if f is not None else (lessons[0]["shape"] if lessons else ""),
            "source": (f.source if f is not None else None) or "sms",
            "last_at": _iso(_aware(last)) if last else None,
        })
    order = {"held": 0, "disagree": 1, "waiting": 2, "learned": 3, "revoked": 4}
    items.sort(key=lambda x: (order.get(x["status"], 9), -x["people"]))
    return {"formats": items, "agree": AGREE, "days": WINDOW_DAYS,
            "health": _reading_health(db, items)}


def _reading_health(db: Session, items: list) -> dict:
    """Reading health, counts only: unread-format reports (from the
    one-tap report — a redacted shape, never a message or a receipt image)
    this week and this month by source, how many different formats they
    are, the most reported ones, and how many formats are learned."""
    from models import Feedback
    now = datetime.now(timezone.utc)
    rows = (db.query(Feedback.context, Feedback.created_at)
            .filter(Feedback.context.like("unread format · %"),
                    Feedback.created_at >= now - timedelta(days=30))
            .all())
    week = now - timedelta(days=7)
    by_source = {}
    by_fp = {}
    for ctx_, at in rows:
        parts = [p.strip() for p in (ctx_ or "").split("·")]
        source = parts[1] if len(parts) > 1 else "sms"
        fp = parts[2] if len(parts) > 2 else ""
        s = by_source.setdefault(source, {"week": 0, "month": 0})
        s["month"] += 1
        if _aware(at) >= week:
            s["week"] += 1
        if fp:
            f = by_fp.setdefault(fp, {"fp": fp, "source": source, "reports": 0, "last_at": at})
            f["reports"] += 1
            if _aware(at) > _aware(f["last_at"]):
                f["last_at"] = at
    top = sorted(by_fp.values(), key=lambda x: -x["reports"])[:10]
    for f in top:
        f["last_at"] = _iso(_aware(f["last_at"]))
    count = {}
    for it in items:
        count[it["status"]] = count.get(it["status"], 0) + 1
    return {
        "reports": by_source,
        "formats_reported": len(by_fp),
        "top": top,
        "learned": count.get("learned", 0),
        "waiting": count.get("waiting", 0),
        "disagree": count.get("disagree", 0),
    }


@router.post("/wallet-formats/{fp}")
def admin_wallet_format_action(fp: str, payload: WalletFormatActionIn,
                               ctx: AdminCtx = Depends(admin_ctx),
                               db: Session = Depends(get_db)):
    require_full(ctx)
    from models import WalletFormat
    from routers.wallet_formats import tally
    f = db.query(WalletFormat).filter(WalletFormat.fp == fp).first()
    if payload.action == "reset":
        # Back to deciding by people's agreement.
        if f is not None:
            db.delete(f)
    elif payload.action == "revoke":
        if f is None:
            f = WalletFormat(fp=fp)
            db.add(f)
        f.status = "revoked"
        f.updated_at = datetime.now(timezone.utc)
    elif payload.action == "promote":
        by = tally(db, fp)
        if by:
            # The lesson most people taught.
            vs = max(by.values(), key=lambda vs: len({v.user_id for v in vs}))
            v = max(vs, key=lambda v: v.created_at)
            if f is None:
                f = WalletFormat(fp=fp)
                db.add(f)
            f.shape, f.roles, f.kind = v.shape, v.roles, v.kind
            f.provider, f.source, f.currency = v.provider, v.source, v.currency
        elif f is None or not f.shape:
            raise HTTPException(404, "Nothing to promote for this format")
        f.status = "learned"
        f.updated_at = datetime.now(timezone.utc)
    else:
        raise HTTPException(400, "promote, revoke or reset")
    _audit(db, f"wallet_format_{payload.action}", user_id=ctx.user.id,
           device_id=ctx.device.id, ip=ctx.ip, detail={"fp": fp})
    db.commit()
    return {"ok": True}



# ── Unread-format reports: one format's reports, ready to hand to Claude ────
# A report is the person's own redacted copy (every name, number, amount and
# date replaced on their phone, the amount / fee / balance they tapped kept
# as <AMT role=…>). The detail groups them by shape and builds a plain text
# to paste into the Claude conversation that maintains the Wallet Diary's
# readers; "Mark fixed" then answers every person who sent it.

def _format_reports(db: Session, fp: str) -> list:
    from models import Feedback
    fp = (fp or "").strip()
    if not fp or not re.fullmatch(r"[0-9a-z]{1,16}", fp):
        raise HTTPException(400, "Not a format fingerprint")
    return (db.query(Feedback)
            .filter(Feedback.context.like("unread format · %"),
                    Feedback.context.like(f"% · {fp}"))
            .order_by(Feedback.created_at.desc())
            .limit(200).all())


def _report_shape(message: str) -> str:
    # "Format the Wallet Diary can’t read yet (sms):\n<shape>"
    m = message or ""
    return m.split("\n", 1)[1].strip() if "\n" in m else m.strip()


def _claude_text(fp: str, source: str, groups: list, rows: list) -> str:
    apps = {}
    for r in rows:
        k = f"{r.platform or '?'} · {r.app_version or '?'}"
        apps[k] = apps.get(k, 0) + 1
    last = max((_aware(r.created_at) for r in rows), default=None)
    first = min((_aware(r.created_at) for r in rows), default=None)
    kind = {
        "receipt": "receipt (photo / PDF, read by on-device text recognition)",
        "statement": "bank statement PDF (rows read from the page layout; "
                     "web: pdf.js text, Android/Windows: on-device text recognition)",
    }.get(source, "money SMS")
    out = [
        "Ozily Wallet Diary — a format it can't read yet",
        f"Fingerprint: {fp} · Source: {kind}",
        f"Reports: {len(rows)} from the app, {len(groups)} different shape(s)"
        + (f" · first {first:%Y-%m-%d} · last {last:%Y-%m-%d %H:%M} UTC" if last else ""),
        "Apps: " + ", ".join(f"{k} ({n})" for k, n in sorted(apps.items())),
        "",
        "Each shape is the person's own redacted copy: every name, number,",
        "amount and date was replaced on their phone. <AMT role=paid|fee|balance>",
        "is the amount they tapped as that; a plain <AMT> wasn't marked.",
    ]
    for i, g in enumerate(groups, 1):
        out += ["", f"--- shape {i} ({g['count']} report{'s' if g['count'] != 1 else ''}) ---",
                g["shape"]]
    if source == "statement":
        out += [
            "",
            "Each shape says what went wrong (serial numbers missing, totals that",
            "don't match, balances that don't follow), then the lines that look like",
            "a row but weren't read, then a few rows that were (the layout).",
            "",
            "Please teach the statement reader this layout (D:\\CoinDiary:",
            "web/statement.js readStatement and coin_core statement_items.dart —",
            "keep the two in step; statement_reader.dart for grouping charges and",
            "naming who was paid). Add a test made from the shape with realistic",
            "made-up values (test/statement_test.dart; tool/check_ocr_statement.js",
            "must still say SAME RESULT), then audit, and tell me what to release",
            "(Coin Diary and Aluta) and a short reply for the people who reported it.",
        ]
        return "\n".join(out)
    out += [
        "",
        "Please teach coin_core to read this format (D:\\CoinDiary: sms_patterns /",
        "sms_parser for SMS, receipt_parser for receipts). Add a sample made from",
        "the shape with realistic made-up values to test/fixtures (samples.json for",
        "SMS, receipts.json for receipts), keep the JS mirrors in tool/ passing",
        "(check_patterns.js / check_receipts.js / check_format_shape.js), and keep",
        "the general-rule reading marked 'check every line' for formats still",
        "unknown. Then audit, and tell me what to release (Coin Diary and Aluta).",
    ]
    return "\n".join(out)


@router.get("/wallet-formats/reports/{fp}")
def admin_wallet_format_reports(fp: str, ctx: AdminCtx = Depends(admin_ctx),
                                db: Session = Depends(get_db)):
    rows = _format_reports(db, fp)
    if not rows:
        raise HTTPException(404, "No reports for this format")
    parts = [p.strip() for p in (rows[0].context or "").split("·")]
    source = parts[1] if len(parts) > 1 else "sms"
    groups = {}
    for r in rows:
        sh = _report_shape(r.message)
        g = groups.setdefault(sh, {"shape": sh, "count": 0})
        g["count"] += 1
    ordered = sorted(groups.values(), key=lambda g: -g["count"])
    open_ = sum(1 for r in rows if r.status in ("new", "seen", "planned", "working"))
    return {
        "fp": fp, "source": source, "reports": len(rows), "open": open_,
        "shapes": ordered,
        "statuses": {s: sum(1 for r in rows if r.status == s)
                     for s in {r.status for r in rows}},
        "claude_text": _claude_text(fp, source, ordered, rows),
    }


@router.post("/wallet-formats/reports/{fp}/working")
def admin_wallet_format_working(fp: str, bg: BackgroundTasks,
                                ctx: AdminCtx = Depends(admin_ctx),
                                db: Session = Depends(get_db)):
    """Copied for Claude: everyone who sent this format sees "Being fixed"."""
    rows = [r for r in _format_reports(db, fp) if r.status in ("new", "seen", "planned")]
    now = _now()
    for r in rows:
        r.status = "working"
        r.updated_at = now
    _audit(db, "wallet_format_reports_working", user_id=ctx.user.id,
           device_id=ctx.device.id, ip=ctx.ip, detail={"fp": fp, "count": len(rows)})
    db.commit()
    _tell_working(bg, rows)
    return {"ok": True, "updated": len(rows)}


class FormatResolveIn(BaseModel):
    status: str = "done"          # done | planned | wontfix
    note: Optional[str] = None    # shown to each person as "Our reply"


@router.post("/wallet-formats/reports/{fp}/resolve")
def admin_wallet_format_resolve(fp: str, payload: FormatResolveIn,
                                bg: BackgroundTasks,
                                ctx: AdminCtx = Depends(admin_ctx),
                                db: Session = Depends(get_db)):
    require_full(ctx)
    if payload.status not in ("done", "planned", "wontfix"):
        raise HTTPException(400, "done, planned or wontfix")
    note = (payload.note or "").strip()[:500] or None
    now = datetime.now(timezone.utc)
    n = 0
    people = set()
    for r in _format_reports(db, fp):
        if r.status == payload.status and (note is None or r.admin_note == note):
            continue
        r.status = payload.status
        if note is not None:
            r.admin_note = note
        r.updated_at = now
        n += 1
        people.add(r.user_id)
    # As a single feedback's reply does: tell each person once (a push),
    # so nobody has to open Help & feedback to find out.
    if payload.status in ("done", "planned") and people:
        title = ("✅ Your Wallet Diary can read the format you sent"
                 if payload.status == "done"
                 else "🛠️ The format you sent is being taught to your Wallet Diary")
        body = (note or "Tap to see it")[:140]

        def _push(uids=tuple(people), title=title, body=body):
            try:
                from push import send_push_to_user
                for uid in uids:
                    send_push_to_user(uid, {"type": "feedback_update",
                                            "title": title, "body": body})
            except Exception as e:  # noqa: BLE001
                print(f"[wallet formats] push failed: {e}")
        bg.add_task(_push)
    _audit(db, "wallet_format_reports_resolve", user_id=ctx.user.id,
           device_id=ctx.device.id, ip=ctx.ip,
           detail={"fp": fp, "status": payload.status, "count": n})
    db.commit()
    return {"ok": True, "updated": n}

# ── Phase 2: user management ────────────────────────────────────────────────
# Search → a person's card (profile, devices, last seen, storage, plan) and
# four actions: reset sign-in, pause / un-pause, delete (7-day freeze, then
# gone) / restore. Every action needs a full (non-probation) device + the
# owner's password, never targets the owner's own account, and is audited.

def _acct_state(c) -> dict:
    if c is None:
        return {"status": "active"}
    if c.delete_after is not None:
        return {"status": "deleting", "delete_after": _iso(_aware(c.delete_after)),
                "reason": c.reason}
    if c.disabled:
        return {"status": "paused", "since": _iso(_aware(c.disabled_at)),
                "reason": c.reason}
    return {"status": "active"}


def _plan_of(u: User) -> str:
    try:
        import billing
        return billing.tier_of(u)
    except Exception:
        return getattr(u, "plan_tier", None) or "free"


def _user_row(u: User, c) -> dict:
    # "Online" = a live socket right now (users.is_online can be left stale
    # by a dropped connection).
    import websocket_manager
    live = bool(websocket_manager.connected_users.get(u.id))
    return {
        "id": u.id,
        "username": u.username,
        "email": u.email,
        "phone": u.phone,
        "avatar_url": u.avatar_url,
        "online": live,
        "last_seen": _iso(_aware(u.last_seen)),
        "created_at": _iso(_aware(getattr(u, "created_at", None))),
        "plan": _plan_of(u),
        "beta": bool(getattr(u, "beta_circle", False)),
        **_acct_state(c),
    }


@router.get("/users")
def admin_users(q: str = "", ctx: AdminCtx = Depends(admin_ctx),
                db: Session = Depends(get_db)):
    from models import AccountControl
    term = " ".join((q or "").split())[:80]
    query = db.query(User)
    if term:
        like = f"%{term}%"
        query = query.filter(or_(User.username.ilike(like),
                                 User.email.ilike(like),
                                 User.phone.ilike(like)))
    users = query.order_by(User.id.desc()).limit(40).all()
    ctrl = {c.user_id: c for c in db.query(AccountControl).filter(
        AccountControl.user_id.in_([u.id for u in users])).all()} if users else {}
    # Paused / deleting accounts first, so nothing waiting is missed.
    rows = [_user_row(u, ctrl.get(u.id)) for u in users]
    rows.sort(key=lambda r: 0 if r["status"] != "active" else 1)
    return {"users": rows}


@router.get("/users/{user_id}")
def admin_user(user_id: int, ctx: AdminCtx = Depends(admin_ctx),
               db: Session = Depends(get_db)):
    from models import AccountControl, UserDevice, AppInstall
    u = db.query(User).filter(User.id == user_id).first()
    if not u:
        raise HTTPException(404, "No such user")
    c = db.query(AccountControl).filter(AccountControl.user_id == u.id).first()
    out = _user_row(u, c)
    out["devices"] = [{
        "platform": d.platform,
        "os": getattr(d, "os_version", None),
        "app_version": getattr(d, "app_version", None),
        "last_seen": _iso(_aware(getattr(d, "last_seen", None))),
    } for d in db.query(UserDevice).filter(UserDevice.user_id == u.id)
        .order_by(UserDevice.id.desc()).limit(10).all()]
    inst = db.get(AppInstall, u.id)
    out["app"] = ({"version": inst.version, "slot": inst.slot,
                   "seen": _iso(_aware(inst.updated_at))} if inst else None)
    live = "(data IS NOT NULL OR obj IS NOT NULL) AND purged_at IS NULL"
    row = db.execute(text(
        f"SELECT COUNT(*), COALESCE(SUM(size),0) FROM media_assets "
        f"WHERE {live} AND uploader_id = :u"), {"u": u.id}).fetchone()
    out["storage"] = {"files": int(row[0] or 0), "bytes": int(row[1] or 0)}
    try:
        import crud
        out["friends"] = len(crud._get_friend_ids(db, u.id))
    except Exception:
        out["friends"] = None
    out["two_factor"] = bool(getattr(u, "totp_enabled", False))
    out["ozilane_key"] = bool(getattr(u, "ozkey_subject", None))
    out["is_you"] = u.id == ctx.user.id
    return out


class UserActionIn(BaseModel):
    password: str
    reason: Optional[str] = None
    confirm: Optional[str] = None  # delete: type the username


def _act_target(db: Session, ctx: AdminCtx, user_id: int,
                payload: UserActionIn) -> User:
    require_full(ctx)
    _step_up(ctx, payload.password)
    u = db.query(User).filter(User.id == user_id).first()
    if not u:
        raise HTTPException(404, "No such user")
    if u.id == ctx.user.id or (u.email or "").lower() in _owner_emails():
        raise HTTPException(403, "Not on the owner's own account")
    return u


class BetaIn(BaseModel):
    password: str
    on: bool


@router.get("/beta")
def admin_beta(ctx: AdminCtx = Depends(admin_ctx),
               db: Session = Depends(get_db)):
    """Who's in the beta circle (the strategy aims for 20–50 people)."""
    rows = db.query(User).filter(User.beta_circle.is_(True)).order_by(
        User.username).limit(200).all()
    return {"count": len(rows),
            "members": [{"id": u.id, "username": u.username} for u in rows]}


@router.post("/users/{user_id}/beta")
def admin_user_beta(user_id: int, payload: BetaIn,
                    ctx: AdminCtx = Depends(admin_ctx),
                    db: Session = Depends(get_db)):
    """Add someone to the beta circle, or take them out. Unlike the account
    actions this works on the owner's own account too (you test first)."""
    require_full(ctx)
    _step_up(ctx, payload.password)
    u = db.query(User).filter(User.id == user_id).first()
    if not u:
        raise HTTPException(404, "No such user")
    u.beta_circle = bool(payload.on)
    _audit(db, "beta_circle_on" if payload.on else "beta_circle_off",
           user_id=ctx.user.id, device_id=ctx.device.id,
           target=f"user:{u.id}", ip=ctx.ip, detail={})
    db.commit()
    count = db.query(User.id).filter(User.beta_circle.is_(True)).count()
    return {"ok": True, "beta": u.beta_circle, "circle": count}


def _control(db: Session, user_id: int):
    from models import AccountControl
    c = db.query(AccountControl).filter(AccountControl.user_id == user_id).first()
    if c is None:
        c = AccountControl(user_id=user_id, disabled=False)
        db.add(c)
    return c


def _save_control(db: Session, c) -> None:
    import account_control
    db.commit()
    db.refresh(c)
    account_control.refresh(c, c.user_id)
    _kick(int(c.user_id))


def _kick(user_id: int) -> None:
    """Close the person's live sockets now (their tokens are already
    refused; this stops an open app from carrying on until it reconnects)."""
    try:
        import anyio
        from websocket_manager import connected_users

        async def go():
            for ws in list(connected_users.get(user_id, [])):
                try:
                    await ws.close(code=4401)
                except Exception:
                    pass
        anyio.from_thread.run(go)
    except Exception:
        pass


@router.post("/users/{user_id}/reset-signin")
def admin_user_reset(user_id: int, payload: UserActionIn,
                     ctx: AdminCtx = Depends(admin_ctx),
                     db: Session = Depends(get_db)):
    """Reset password / sign-in: a one-time temporary password (shown once,
    here), every device signed out, and the app asks them to choose their
    own password right after signing in. Nothing is deleted."""
    from auth import get_password_hash
    u = _act_target(db, ctx, user_id, payload)
    alphabet = "ABCDEFGHJKMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789"
    temp = "".join(secrets.choice(alphabet) for _ in range(10))
    u.hashed_password = get_password_hash(temp)
    u.must_change_password = True
    u.refresh_token = None
    import device_sessions as sessions
    sessions.revoke_all(db, u.id)  # every device, linked ones too
    c = _control(db, u.id)
    c.signed_out_at = _now()
    _save_control(db, c)
    _audit(db, "user_reset_signin", user_id=ctx.user.id,
           device_id=ctx.device.id, target=f"user:{u.id}", ip=ctx.ip)
    db.commit()
    return {"ok": True, "temp_password": temp, "username": u.username}


@router.post("/users/{user_id}/pause")
def admin_user_pause(user_id: int, payload: UserActionIn,
                     ctx: AdminCtx = Depends(admin_ctx),
                     db: Session = Depends(get_db)):
    u = _act_target(db, ctx, user_id, payload)
    c = _control(db, u.id)
    c.disabled = True
    c.disabled_at = _now()
    c.reason = (payload.reason or "").strip()[:200] or None
    _save_control(db, c)
    _audit(db, "user_paused", user_id=ctx.user.id, device_id=ctx.device.id,
           target=f"user:{u.id}", ip=ctx.ip,
           detail={"reason": c.reason})
    db.commit()
    return {"ok": True, **_acct_state(c)}


@router.post("/users/{user_id}/unpause")
def admin_user_unpause(user_id: int, payload: UserActionIn,
                       ctx: AdminCtx = Depends(admin_ctx),
                       db: Session = Depends(get_db)):
    u = _act_target(db, ctx, user_id, payload)
    c = _control(db, u.id)
    if c.delete_after is not None:
        raise HTTPException(409, "This account is being deleted — restore it")
    c.disabled = False
    c.reason = None
    _save_control(db, c)
    _audit(db, "user_unpaused", user_id=ctx.user.id, device_id=ctx.device.id,
           target=f"user:{u.id}", ip=ctx.ip)
    db.commit()
    return {"ok": True, **_acct_state(c)}


DELETE_FREEZE = timedelta(days=7)


@router.post("/users/{user_id}/delete")
def admin_user_delete(user_id: int, payload: UserActionIn,
                      ctx: AdminCtx = Depends(admin_ctx),
                      db: Session = Depends(get_db)):
    """Full delete (the person asked, or abuse): typed username → frozen for
    7 days (restorable), then the server deletes it for good. Shared chats
    then show a deleted user; the other person's own messages stay."""
    u = _act_target(db, ctx, user_id, payload)
    if (payload.confirm or "").strip() != (u.username or ""):
        raise HTTPException(400, "Type the username exactly to confirm")
    c = _control(db, u.id)
    c.disabled = True
    c.disabled_at = c.disabled_at or _now()
    c.delete_after = _now() + DELETE_FREEZE
    c.reason = (payload.reason or "").strip()[:200] or None
    u.refresh_token = None
    import device_sessions as sessions
    sessions.revoke_all(db, u.id)
    _save_control(db, c)
    _audit(db, "user_delete_scheduled", user_id=ctx.user.id,
           device_id=ctx.device.id, target=f"user:{u.id}",
           ip=ctx.ip,
           detail={"delete_after": _iso(c.delete_after), "reason": c.reason})
    db.commit()
    return {"ok": True, **_acct_state(c)}


@router.post("/users/{user_id}/restore")
def admin_user_restore(user_id: int, payload: UserActionIn,
                       ctx: AdminCtx = Depends(admin_ctx),
                       db: Session = Depends(get_db)):
    u = _act_target(db, ctx, user_id, payload)
    c = _control(db, u.id)
    c.delete_after = None
    c.disabled = False
    c.reason = None
    _save_control(db, c)
    _audit(db, "user_restored", user_id=ctx.user.id, device_id=ctx.device.id,
           target=f"user:{u.id}", ip=ctx.ip)
    db.commit()
    return {"ok": True, **_acct_state(c)}


# ── Phase 3: storage & server tools ─────────────────────────────────────────
# A health card, and three clean-up tools. Every tool shows a dry-run preview
# first ("would free 412 files · 1.3 GB"); running one needs a full device +
# your password and is audited. None of them touches a live shared memory:
# * Sweep expired files — the same rule as the hourly sweep (relay files past
#   their 24 h / 7 days, never Our Space keepsakes), run now.
# * Orphaned files — stored bytes that NOTHING in the database points to any
#   more (every text column of every table is checked for the file's id),
#   older than 2 days so a file mid-send is never caught. Only the bytes go;
#   the row stays as a tombstone.
# * Tidy the database — VACUUM (ANALYZE) of the biggest tables, so space freed
#   by purges is reused. (Postgres only.)
_STARTED_AT = datetime.now(timezone.utc)
_HEX_ID = r"[0-9a-f]{32}"
ORPHAN_MIN_AGE = timedelta(days=2)


@router.get("/tools/health")
def admin_tools_health(ctx: AdminCtx = Depends(admin_ctx),
                       db: Session = Depends(get_db)):
    import platform
    from routers.attachments import expired_preview
    out: dict = {
        "server": {
            "started_at": _iso(_STARTED_AT),
            "uptime_s": int((_now() - _STARTED_AT).total_seconds()),
            "python": platform.python_version(),
            "commit": (os.getenv("RAILWAY_GIT_COMMIT_SHA") or "")[:7] or None,
            "commit_message": (os.getenv("RAILWAY_GIT_COMMIT_MESSAGE")
                               or "")[:120] or None,
            "environment": os.getenv("RAILWAY_ENVIRONMENT_NAME") or None,
        },
        "errors": {
            "sentry": bool(os.getenv("SENTRY_DSN")),
            "link": os.getenv("SENTRY_ISSUES_URL") or None,
        },
    }
    try:
        from websocket_manager import connected_users
        out["live_connections"] = sum(1 for v in connected_users.values() if v)
    except Exception:
        out["live_connections"] = None
    live = "(data IS NOT NULL OR obj IS NOT NULL) AND purged_at IS NULL"
    row = db.execute(text(
        f"SELECT COUNT(*), COALESCE(SUM(size),0) FROM media_assets WHERE {live}"
    )).fetchone()
    out["media"] = {"files": int(row[0] or 0), "bytes": int(row[1] or 0)}
    try:
        out["expired_now"] = expired_preview(db)
    except Exception:
        db.rollback()
        out["expired_now"] = None
    out["database_bytes"] = int(db.execute(text(
        "SELECT pg_database_size(current_database())")).scalar() or 0) \
        if _is_pg(db) else None
    try:
        from routers.releases import latest_versions
        out["apps"] = latest_versions()
    except Exception:
        out["apps"] = {}
    return out


class ToolIn(BaseModel):
    dry_run: bool = True
    password: Optional[str] = None


def _tool_guard(ctx: AdminCtx, payload: ToolIn) -> None:
    if not payload.dry_run:
        require_full(ctx)
        _step_up(ctx, payload.password)


@router.post("/tools/sweep-expired")
def admin_tool_sweep(payload: ToolIn, ctx: AdminCtx = Depends(admin_ctx),
                     db: Session = Depends(get_db)):
    from routers.attachments import expired_preview, purge_expired_ephemeral
    _tool_guard(ctx, payload)
    before = expired_preview(db)
    if payload.dry_run:
        return {"dry_run": True, **before}
    n = purge_expired_ephemeral(db)
    _audit(db, "tool_sweep_expired", user_id=ctx.user.id,
           device_id=ctx.device.id, ip=ctx.ip,
           detail={"files": n, "bytes_estimate": before["bytes"]})
    db.commit()
    return {"dry_run": False, "files": n, "bytes": before["bytes"]}


def _text_columns(db: Session) -> list:
    """(table, column, is_json) for every text-ish column in the database.
    On Postgres straight from the live schema (so a column added by a boot
    ALTER or a table outside the models is never missed); elsewhere from
    the models."""
    if _is_pg(db):
        rows = db.execute(text(
            "SELECT table_name, column_name, data_type "
            "FROM information_schema.columns WHERE table_schema = 'public' "
            "AND data_type IN ('text', 'character varying', 'json', 'jsonb')"
        )).fetchall()
        return [(r[0], r[1], r[2] in ("json", "jsonb")) for r in rows]
    from models import Base
    from sqlalchemy import JSON, String, Text
    return [(t.name, c.name, isinstance(c.type, JSON))
            for t in Base.metadata.sorted_tables for c in t.columns
            if isinstance(c.type, (String, Text, JSON))]


def _referenced_ids(db: Session) -> set:
    """Every 32-hex id mentioned in any text column of any table except
    media_assets itself — what something still points to."""
    import re as _re
    pat = _re.compile(_HEX_ID)
    pg = _is_pg(db)
    refs: set = set()
    for tname, cname, is_json in _text_columns(db):
        if tname in ("media_assets", "backup_files", "bucket_trash"):
            continue
        col = f'"{cname}"'
        expr = f"{col}::text" if is_json and pg else col
        where = f"{expr} ~ '{_HEX_ID}'" if pg else f"{expr} IS NOT NULL"
        try:
            rows = db.execute(text(
                f'SELECT {expr} FROM "{tname}" WHERE {where}')).fetchall()
        except Exception:
            db.rollback()  # a table not created yet / odd column
            continue
        for (v,) in rows:
            if v:
                refs.update(pat.findall(str(v).lower()))
    return refs


def _orphans(db: Session) -> list:
    cutoff = _now() - ORPHAN_MIN_AGE
    rows = db.execute(text(
        "SELECT id, COALESCE(size, 0) FROM media_assets "
        "WHERE (data IS NOT NULL OR obj IS NOT NULL) AND purged_at IS NULL "
        "AND created_at < :cut"), {"cut": cutoff}).fetchall()
    if not rows:
        return []
    refs = _referenced_ids(db)
    return [(r[0], int(r[1])) for r in rows if str(r[0]).lower() not in refs]


@router.post("/tools/orphans")
def admin_tool_orphans(payload: ToolIn, ctx: AdminCtx = Depends(admin_ctx),
                       db: Session = Depends(get_db)):
    _tool_guard(ctx, payload)
    found = _orphans(db)
    total = sum(b for _, b in found)
    if payload.dry_run:
        return {"dry_run": True, "files": len(found), "bytes": total,
                "sample": [i for i, _ in found[:5]]}
    ids = [i for i, _ in found][:5000]
    n = 0
    for k in range(0, len(ids), 500):
        chunk = ids[k:k + 500]
        res = db.execute(
            text("UPDATE media_assets SET data = NULL, obj = NULL, "
                 "purged_at = :now WHERE id IN :ids "
                 "AND (data IS NOT NULL OR obj IS NOT NULL)").bindparams(
                bindparam("ids", expanding=True)),
            {"now": _now(), "ids": chunk})
        n += res.rowcount or 0
    _audit(db, "tool_orphans_purged", user_id=ctx.user.id,
           device_id=ctx.device.id, ip=ctx.ip,
           detail={"files": n, "bytes": total})
    db.commit()
    return {"dry_run": False, "files": n, "bytes": total}


_VACUUM_TABLES = ("media_assets", "messages", "story_views", "stories")


@router.post("/tools/vacuum")
def admin_tool_vacuum(payload: ToolIn, ctx: AdminCtx = Depends(admin_ctx),
                      db: Session = Depends(get_db)):
    if not _is_pg(db):
        return {"dry_run": payload.dry_run, "supported": False, "tables": []}
    _tool_guard(ctx, payload)
    rows = db.execute(text(
        "SELECT relname, n_dead_tup, n_live_tup, "
        "pg_total_relation_size(relid) FROM pg_stat_user_tables "
        "WHERE relname = ANY(:t)"), {"t": list(_VACUUM_TABLES)}).fetchall()
    tables = [{"table": r[0], "dead_rows": int(r[1] or 0),
               "live_rows": int(r[2] or 0), "bytes": int(r[3] or 0)}
              for r in rows]
    if payload.dry_run:
        return {"dry_run": True, "supported": True, "tables": tables}
    names = [t["table"] for t in tables]

    def _vacuum():
        # In the background: on a big table it can take minutes, longer than
        # a request should wait. Safe while Aluta runs (plain VACUUM, no lock
        # that blocks reads/writes).
        from database import engine
        with engine.connect().execution_options(
                isolation_level="AUTOCOMMIT") as conn:
            for n in names:
                try:
                    conn.execute(text(f'VACUUM (ANALYZE) "{n}"'))
                except Exception as e:  # noqa: BLE001
                    print(f"[admin] vacuum {n} failed: {e}")
    threading.Thread(target=_vacuum, daemon=True).start()
    _audit(db, "tool_vacuum", user_id=ctx.user.id, device_id=ctx.device.id,
           ip=ctx.ip, detail={"tables": names})
    db.commit()
    return {"dry_run": False, "supported": True, "tables": tables,
            "started": names}
