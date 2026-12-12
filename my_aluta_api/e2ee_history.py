"""🔒 "Bring my messages from my other device" (end-to-end encryption).

A phone or computer set up after some sealed messages can't open them — the
server only ever held copies sealed for the devices of that moment. When the
person still has another device of theirs that CAN open them:

  1. The new device makes a one-time X25519 key and asks for a code
     (POST /e2ee/history/new with seal_pub). It shows
     "<code>~<fingerprint of its key>" as a QR and as text.
  2. The other device (same account, a different session) reads the key
     (GET /e2ee/history/pub), checks its fingerprint against the one in the
     code it scanned or typed, seals the texts it has unlocked to it and
     uploads the package (POST /e2ee/history).
  3. The new device collects the package ONCE (GET /e2ee/history) and opens
     it locally.

Same shape as the link-time hand-over (e2ee_handover.py), for devices that
didn't come in by QR. The server stores ciphertext only, deletes it when
collected, and forgets the request after WAIT either way.
"""
import base64
import binascii
import secrets
from datetime import datetime, timedelta, timezone

from fastapi import APIRouter, Body, Depends, HTTPException
from jose import JWTError, jwt
from sqlalchemy.orm import Session

from auth import get_current_user, oauth2_scheme
from config import ALGORITHM, SECRET_KEY
from database import get_db
from e2ee_handover import MAX_PACKAGE, clean_pub
from models import HistoryRequest, User

router = APIRouter(prefix="/e2ee/history", tags=["E2EE"])

WAIT = timedelta(minutes=15)
_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"   # no 0/O/1/I


def _now():
    return datetime.now(timezone.utc)


def _aware(dt):
    return dt.replace(tzinfo=timezone.utc) if dt and dt.tzinfo is None else dt


def _sid(token: str):
    try:
        return jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM]).get("sid")
    except JWTError:
        return None


def _open_request(db: Session, code: str, me: User, sid):
    """The waiting request [code] of MY account, asked by ANOTHER session."""
    req = db.query(HistoryRequest).filter(
        HistoryRequest.code == str(code or "").strip().upper()).first()
    if (req is None or req.user_id != me.id or not sid or req.sid == sid
            or req.state != "wait" or _aware(req.expires_at) < _now()):
        return None
    return req


@router.post("/new")
def new_request(body: dict = Body(...), db: Session = Depends(get_db),
                me: User = Depends(get_current_user),
                token: str = Depends(oauth2_scheme)):
    """The device that can't open older messages asks for them."""
    pub = clean_pub((body or {}).get("seal_pub"))
    sid = _sid(token)
    if pub is None or not sid:
        raise HTTPException(status_code=400, detail="Bad request")
    now = _now()
    db.query(HistoryRequest).filter(HistoryRequest.expires_at < now).delete()
    # One open request per session: a new one replaces the old.
    db.query(HistoryRequest).filter(HistoryRequest.user_id == me.id,
                                    HistoryRequest.sid == sid).delete()
    for _ in range(8):
        code = "".join(secrets.choice(_ALPHABET) for _ in range(8))
        if not db.query(HistoryRequest).filter(
                HistoryRequest.code == code).first():
            break
    db.add(HistoryRequest(code=code, user_id=me.id, sid=sid, seal_pub=pub,
                          state="wait", expires_at=now + WAIT))
    db.commit()
    return {"code": code, "expires_in": int(WAIT.total_seconds())}


@router.get("/pub")
def request_key(code: str, db: Session = Depends(get_db),
                me: User = Depends(get_current_user),
                token: str = Depends(oauth2_scheme)):
    """Another device of mine reads the asking device's key (it checks the
    fingerprint itself before sealing anything)."""
    req = _open_request(db, code, me, _sid(token))
    if req is None:
        raise HTTPException(status_code=404, detail="Nothing waiting")
    return {"seal_pub": req.seal_pub}


@router.post("")
def put_package(body: dict = Body(...), db: Session = Depends(get_db),
                me: User = Depends(get_current_user),
                token: str = Depends(oauth2_scheme)):
    """Another device of mine uploads the sealed package (or None: nothing
    to send, stop the wait)."""
    req = _open_request(db, (body or {}).get("code"), me, _sid(token))
    if req is None:
        raise HTTPException(status_code=404, detail="Nothing waiting")
    pkg = (body or {}).get("package")
    if pkg is None:
        req.state = "none"
        db.commit()
        return {"ok": True}
    if not isinstance(pkg, str) or len(pkg) > MAX_PACKAGE:
        raise HTTPException(status_code=413, detail="Package too large")
    try:
        raw = base64.b64decode(pkg, validate=True)
    except (binascii.Error, ValueError):
        raise HTTPException(status_code=400, detail="Bad package")
    if len(raw) < 2 + 32 + 12 + 16 or raw[0] != 1:
        raise HTTPException(status_code=400, detail="Bad package")
    req.package = pkg
    req.state = "ready"
    db.commit()
    return {"ok": True}


@router.get("")
def get_package(code: str, db: Session = Depends(get_db),
                me: User = Depends(get_current_user),
                token: str = Depends(oauth2_scheme)):
    """The asking device collects its package, once."""
    req = db.query(HistoryRequest).filter(
        HistoryRequest.code == str(code or "").strip().upper()).first()
    sid = _sid(token)
    if req is None or req.user_id != me.id or not sid or req.sid != sid:
        return {"status": "none"}
    if req.state == "ready":
        pkg = req.package
        db.delete(req)
        db.commit()
        return {"status": "ready", "package": pkg}
    if req.state == "wait" and _aware(req.expires_at) >= _now():
        return {"status": "wait"}
    return {"status": "none"}
