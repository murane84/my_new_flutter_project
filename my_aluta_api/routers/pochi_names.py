"""Wallet names shared between My Wallet Diary users.

When someone adds a wallet that isn't in the built-in list (a SACCOS, a
VICOBA group, PayPal…), the app offers just its name, type and colour here
so other users can pick it too. Nothing else about anyone's money ever
reaches the server — My Wallet Diary's records stay on the device and in the
encrypted backup.

GET  /pochi/wallet-names   names others added (most-used first)
POST /pochi/wallet-names   {name, kind, color} — add a name or count me in

Which person uses which name is kept only as an HMAC of their id, so the
table can't be read back into "who banks where". Names that look like
personal data (phone or account numbers, emails, links) are refused.
"""
import hashlib
import hmac
import re
from datetime import datetime, timedelta, timezone

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from auth import get_current_user
from config import SECRET_KEY
from database import get_db
from models import PochiWalletName, PochiWalletNameUse, User, WalletVaultKey

router = APIRouter(prefix="/pochi", tags=["My Wallet Diary"])

KINDS = {"bank", "mobile", "other"}
MAX_LEN = 40
LIST_LIMIT = 500
DAILY_LIMIT = 30          # new names + uses per person per day
_NAME_OK = re.compile(r"^[\w &'().,+\-/]+$", re.UNICODE)
_LOOKS_PRIVATE = re.compile(r"\d{5,}|@|https?:|www\.", re.IGNORECASE)


class NameIn(BaseModel):
    name: str
    kind: str = "other"
    color: int = 0xFF64748B


def _key(name: str) -> str:
    """Same slug the app uses ('Mbeya  Saccos' → 'mbeya-saccos')."""
    return re.sub(r"^-+|-+$", "", re.sub(r"[^a-z0-9]+", "-", name.strip().lower()))


def _who(user_id: int) -> str:
    return hmac.new(SECRET_KEY.encode(), f"pochi-name:{user_id}".encode(),
                    hashlib.sha256).hexdigest()


def _out(n: PochiWalletName) -> dict:
    return {"name": n.name, "kind": n.kind, "color": n.color, "users": n.users}


@router.get("/wallet-names")
def list_names(db: Session = Depends(get_db),
               user: User = Depends(get_current_user)):
    rows = (db.query(PochiWalletName)
            .filter(PochiWalletName.hidden.is_(False))
            .order_by(PochiWalletName.users.desc(), PochiWalletName.name)
            .limit(LIST_LIMIT).all())
    return {"names": [_out(n) for n in rows]}


@router.post("/wallet-names")
def add_name(body: NameIn, db: Session = Depends(get_db),
             user: User = Depends(get_current_user)):
    name = " ".join(body.name.split())
    key = _key(name)
    if not key or len(name) > MAX_LEN or not _NAME_OK.match(name) \
            or _LOOKS_PRIVATE.search(name):
        raise HTTPException(400, "Use a plain wallet name.")
    kind = body.kind if body.kind in KINDS else "other"
    color = (int(body.color) & 0xFFFFFF) | 0xFF000000
    who = _who(user.id)

    since = datetime.now(timezone.utc) - timedelta(days=1)
    today = (db.query(PochiWalletNameUse)
             .filter(PochiWalletNameUse.user_hash == who,
                     PochiWalletNameUse.created_at >= since).count())
    if today >= DAILY_LIMIT:
        raise HTTPException(429, "Too many names today.")

    row = db.query(PochiWalletName).filter(PochiWalletName.key == key).first()
    if row is None:
        row = PochiWalletName(key=key, name=name, kind=kind, color=color, users=0)
        db.add(row)
        try:
            db.flush()
        except IntegrityError:   # someone added it at the same moment
            db.rollback()
            row = db.query(PochiWalletName).filter(PochiWalletName.key == key).first()
    seen = (db.query(PochiWalletNameUse)
            .filter(PochiWalletNameUse.key == key,
                    PochiWalletNameUse.user_hash == who).first())
    if seen is None:
        db.add(PochiWalletNameUse(key=key, user_hash=who))
        row.users = (row.users or 0) + 1
    db.commit()
    return _out(row)


@router.get("/vault-key")
def vault_key(db: Session = Depends(get_db),
              current_user: User = Depends(get_current_user)):
    """The key that locks this account's My Wallet Diary on a phone while
    signed out, and opens it again at sign-in. Only the signed-in account
    gets its own key; the locked money itself never leaves the phone."""
    import base64
    import secrets
    row = db.query(WalletVaultKey).filter(
        WalletVaultKey.user_id == current_user.id).first()
    if row is None:
        row = WalletVaultKey(user_id=current_user.id,
                             key=base64.b64encode(secrets.token_bytes(32)).decode())
        db.add(row)
        try:
            db.commit()
        except IntegrityError:  # two devices asked at once
            db.rollback()
            row = db.query(WalletVaultKey).filter(
                WalletVaultKey.user_id == current_user.id).first()
    return {"key": row.key}
