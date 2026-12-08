"""Wallet Diary formats learned together.

When someone records a message or receipt in a format the app didn't know
(it guessed, and they confirmed the reading), their app sends what that
teaches: the format's *shape* — its words, with every value replaced by a
tag (<AMT>, <WORDS:3>, <REF:16> …) — and which tag was the amount, the fee,
the balance, the payee… Never a value, a name or a number.

POST /wallet-formats/learned   one person's lesson (one vote per format).
GET  /wallet-formats/pack      the formats everyone's app reads.

A format is shared with everyone once 5 different people taught the same
lesson within 30 days and no one taught a different one — established
accounts only, one person however many accounts, numbers or installs
(trust.py); 5 within an hour are held for the team. Disagreements and
formats still short of 5 wait in the admin panel (Wallet formats), where
the team can promote or revoke one.
"""
import json
import re
from datetime import datetime, timedelta, timezone
from typing import Dict, Optional

from fastapi import APIRouter, Depends, HTTPException, Request
from pydantic import BaseModel
from sqlalchemy.orm import Session

import trust

from auth import get_current_user
from database import get_db
from models import User, WalletFormat, WalletFormatVote

router = APIRouter(tags=["Wallet formats"])

AGREE = 5          # different people teaching the same lesson
WINDOW_DAYS = 30   # within this many days
ROLES = {"amount", "fee", "balance", "payee", "number", "ref", "date", "time"}
KINDS = {"expense", "income", "withdrawal"}
_TAG = re.compile(r"<(?:AMT|DATE|TIME|EMAIL|LINK|WORDS|PHONE|REF|NUM)(?::\d+)?>")


def fingerprint(shape: str) -> str:
    """The same as coin_core's formatFingerprint (Dart): one id per format,
    whatever the names, lengths or amounts."""
    key = shape.lower()
    key = re.sub(r"<(words|ref|phone):\d+>", r"<\1>", key)
    key = re.sub(r"<amt>|<num:\d+>", "<n>", key)
    key = re.sub(r"\s+", " ", key)
    h = 7
    data = key.encode("utf-16-le")
    for i in range(0, len(data), 2):  # Dart's codeUnits are UTF-16
        h = (h * 31 + (data[i] | (data[i + 1] << 8))) % 2147483647
    s = ""
    n = h
    digits = "0123456789abcdefghijklmnopqrstuvwxyz"
    while True:
        s = digits[n % 36] + s
        n //= 36
        if n == 0:
            break
    return s.rjust(6, "0")


def keeps_nothing_personal(shape: str) -> bool:
    """Defence in depth: a shape with a value still in it is refused."""
    bare = _TAG.sub(" ", shape)
    return not re.search(r"\d{3,}", bare) and "@" not in bare


class LearnedIn(BaseModel):
    fp: Optional[str] = None
    shape: str
    roles: Dict[str, int]
    kind: str = "expense"
    provider: str = ""
    source: str = "sms"
    currency: str = "TZS"


def _variant(roles: dict, kind: str, provider: str, currency: str) -> str:
    return json.dumps({"roles": {k: roles[k] for k in sorted(roles)},
                       "kind": kind, "provider": provider,
                       "currency": currency}, sort_keys=True)


def format_out(f: WalletFormat) -> dict:
    return {"fp": f.fp, "shape": f.shape, "roles": json.loads(f.roles or "{}"),
            "kind": f.kind, "provider": f.provider or "", "source": f.source,
            "currency": f.currency or "TZS"}


def tally(db: Session, fp: str) -> dict:
    """Votes on [fp] in the last 30 days: people per lesson."""
    since = datetime.now(timezone.utc) - timedelta(days=WINDOW_DAYS)
    votes = db.query(WalletFormatVote).filter(
        WalletFormatVote.fp == fp, WalletFormatVote.created_at >= since).all()
    by = {}
    for v in votes:
        by.setdefault(v.variant, []).append(v)
    return by


def settle(db: Session, fp: str) -> Optional[WalletFormat]:
    """Share [fp] with everyone when 5 people agree and no one disagrees."""
    f = db.query(WalletFormat).filter(WalletFormat.fp == fp).first()
    if f is not None and f.status in ("learned", "revoked", "held"):
        return f  # decided, or waiting for the team (which can still change it)
    by = tally(db, fp)
    if len(by) != 1:
        return f  # no votes yet, or people disagree: the team looks
    variant, votes = next(iter(by.items()))
    # Different people: established accounts, one per number or install
    # however many accounts (trust.py).
    if trust.distinct_people(db, [v.user_id for v in votes]) < AGREE:
        return f
    hour = datetime.now(timezone.utc) - timedelta(hours=1)
    recent = [v.user_id for v in votes if (
        v.created_at if v.created_at.tzinfo else v.created_at.replace(tzinfo=timezone.utc)) >= hour]
    rushed = trust.distinct_people(db, recent) >= AGREE
    # Compared as UTC wall-clock: a row just written carries its zone, rows
    # read back may not (SQLite) — never compare the two kinds.
    latest = max(votes, key=lambda v: (
        v.created_at.astimezone(timezone.utc).replace(tzinfo=None)
        if v.created_at.tzinfo else v.created_at))
    now = datetime.now(timezone.utc)
    if f is None:
        f = WalletFormat(fp=fp)
        db.add(f)
    f.shape = latest.shape
    f.roles = latest.roles
    f.kind = latest.kind
    f.provider = latest.provider
    f.source = latest.source
    f.currency = latest.currency
    # Agreed in a rush: the team looks first (admin: promote).
    f.status = "held" if rushed else "learned"
    f.updated_at = now
    return f


@router.post("/wallet-formats/learned")
def share_learned(payload: LearnedIn, request: Request, db: Session = Depends(get_db),
                  current_user: User = Depends(get_current_user)):
    trust.note_activity(db, current_user, request)  # this install, for who's who
    shape = (payload.shape or "").strip()
    if not shape or len(shape) > 2000 or not keeps_nothing_personal(shape):
        raise HTTPException(400, "Only a format without values can be shared")
    roles = {k: int(v) for k, v in (payload.roles or {}).items()
             if k in ROLES and isinstance(v, int) and 0 <= v < 200}
    if "amount" not in roles:
        raise HTTPException(400, "The amount's place is needed")
    kind = payload.kind if payload.kind in KINDS else "expense"
    source = "receipt" if payload.source == "receipt" else "sms"
    provider = re.sub(r"[^a-z0-9_]", "", (payload.provider or "").lower())[:20]
    currency = re.sub(r"[^A-Z]", "", (payload.currency or "TZS").upper())[:3] or "TZS"
    fp = fingerprint(shape)

    # Forget lessons older than the window.
    old = datetime.now(timezone.utc) - timedelta(days=WINDOW_DAYS)
    db.query(WalletFormatVote).filter(WalletFormatVote.created_at < old).delete()

    v = db.query(WalletFormatVote).filter(
        WalletFormatVote.fp == fp, WalletFormatVote.user_id == current_user.id).first()
    if v is None:
        v = WalletFormatVote(fp=fp, user_id=current_user.id)
        db.add(v)
    v.shape = shape
    v.roles = json.dumps(roles, sort_keys=True)
    v.kind = kind
    v.provider = provider
    v.source = source
    v.currency = currency
    v.variant = _variant(roles, kind, provider, currency)
    v.created_at = datetime.now(timezone.utc)
    db.flush()
    f = settle(db, fp)
    db.commit()
    return {"fp": fp, "status": f.status if f is not None else "waiting"}


@router.get("/wallet-formats/pack")
def pack(db: Session = Depends(get_db),
         current_user: User = Depends(get_current_user)):
    rows = db.query(WalletFormat).filter(WalletFormat.status == "learned").all()
    return {"formats": [format_out(f) for f in rows]}
