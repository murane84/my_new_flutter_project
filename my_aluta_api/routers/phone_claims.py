""""This is my number now" — a new SIM carries a number another account holds.

Networks recycle numbers, so the person signing up with one may not be the
person whose account still has it. Without a code by SMS nobody can prove
who holds the SIM, so:

POST /phone-claims                         (no account yet) {phone, email, name, note}
    The holder is told at once (a notification, and a card in Profile).
GET  /users/me/phone-claims                claims on my number, still open
POST /users/me/phone-claims/{id}/answer    {still_mine, note}
    "Not mine any more" → the number moves now, no one else involved.
    "Still mine" → the team decides (admin: approve / reject).

When it moves, the holder's account keeps everything but the number; the
number is bound to the claimant's email (phone_binding.py), so they can sign
up with it. Claims are deleted 90 days after they're decided.
"""
import re
from datetime import datetime, timedelta, timezone
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel
from sqlalchemy.orm import Session

from auth import get_current_user
from database import get_db
from models import PhoneBinding, PhoneClaim, User

router = APIRouter(tags=["Phone numbers"])

_E164 = re.compile(r"^\+\d{8,15}$")
_EMAIL = re.compile(r"^[^@\s]{1,64}@[^@\s]{1,255}\.[^@\s]{2,}$")
PER_EMAIL_PER_DAY = 3
KEEP_DAYS = 90


class ClaimIn(BaseModel):
    phone: str
    email: str
    name: Optional[str] = None
    note: Optional[str] = None


class AnswerIn(BaseModel):
    still_mine: bool
    note: Optional[str] = None


def claim_out(c: PhoneClaim, *, for_holder: bool = False) -> dict:
    out = {"id": c.id, "phone": c.phone, "status": c.status,
           "created_at": c.created_at.isoformat() if c.created_at else None}
    if not for_holder:  # the holder sees the number, not who asks
        out.update({"email": c.email, "name": c.name, "note": c.note,
                    "holder_id": c.holder_id, "holder_note": c.holder_note,
                    "decided_at": c.decided_at.isoformat() if c.decided_at else None})
    return out


def _tidy(db: Session) -> None:
    old = datetime.now(timezone.utc) - timedelta(days=KEEP_DAYS)
    db.query(PhoneClaim).filter(PhoneClaim.decided_at.isnot(None),
                                PhoneClaim.decided_at < old).delete(synchronize_session=False)


def _notify(user_id: int, title: str, body: str) -> None:
    try:
        from push import send_push_to_user
        send_push_to_user(user_id, {"type": "phone_claim", "title": title, "body": body})
    except Exception as e:  # noqa: BLE001
        print(f"[phone-claims] push failed: {e}")


def move_number(db: Session, c: PhoneClaim) -> None:
    """The number leaves its holder and is bound to the claimant's email."""
    import phone_binding
    from trust import phone_key
    holder = db.get(User, c.holder_id) if c.holder_id else None
    if holder is not None and holder.phone == c.phone:
        holder.phone = None
    key = phone_key(c.phone)
    b = db.query(PhoneBinding).filter(PhoneBinding.phone_key == key).first()
    if b is None:
        b = PhoneBinding(phone_key=key, email_key="")
        db.add(b)
    b.email_key = phone_binding.email_key(c.email)
    b.user_id = None
    # Reserved for the claimant's email for the hold, then free to anyone if
    # they never sign up with it.
    b.released_at = datetime.now(timezone.utc)
    c.status = "approved"
    c.decided_at = datetime.now(timezone.utc)
    # Any other open claim on that number is settled by this one.
    db.query(PhoneClaim).filter(
        PhoneClaim.phone == c.phone, PhoneClaim.id != c.id,
        PhoneClaim.status.in_(("open", "disputed"))).update(
        {PhoneClaim.status: "rejected", PhoneClaim.decided_at: c.decided_at},
        synchronize_session=False)


@router.post("/phone-claims")
def make_claim(body: ClaimIn, db: Session = Depends(get_db)):
    phone = (body.phone or "").strip()
    email = (body.email or "").strip()
    if not _E164.match(phone):
        raise HTTPException(400, "Enter the number with its country code (e.g. +255…).")
    if not _EMAIL.match(email):
        raise HTTPException(400, "Enter the email you're signing up with.")
    if db.query(User).filter(User.email == email).first() is not None:
        raise HTTPException(400, "That email already has an account — sign in, then "
                                 "change the number in Profile.")
    holder = db.query(User).filter(User.phone == phone).first()
    if holder is None:
        raise HTTPException(400, "No account holds that number now — try signing up again.")
    _tidy(db)
    if db.query(PhoneClaim).filter(PhoneClaim.phone == phone,
                                   PhoneClaim.status.in_(("open", "disputed"))).first():
        return {"ok": True, "already": True}
    since = datetime.now(timezone.utc) - timedelta(days=1)
    if db.query(PhoneClaim).filter(PhoneClaim.email == email,
                                   PhoneClaim.created_at >= since).count() >= PER_EMAIL_PER_DAY:
        raise HTTPException(429, "Too many requests today — try again tomorrow.")
    c = PhoneClaim(phone=phone, email=email,
                   name=(body.name or "").strip()[:60] or None,
                   note=(body.note or "").strip()[:500] or None,
                   holder_id=holder.id, status="open")
    db.add(c)
    db.commit()
    _notify(holder.id, "📱 Is your number still yours?",
            f"Someone says {phone} is now their number. Open Profile to answer.")
    return {"ok": True}


@router.get("/users/me/phone-claims")
def my_claims(db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    rows = (db.query(PhoneClaim)
            .filter(PhoneClaim.holder_id == current_user.id,
                    PhoneClaim.status == "open")
            .order_by(PhoneClaim.id.desc()).limit(5).all())
    return {"claims": [claim_out(c, for_holder=True) for c in rows
                       if c.phone == current_user.phone]}


@router.post("/users/me/phone-claims/{claim_id}/answer")
def answer_claim(claim_id: int, body: AnswerIn, db: Session = Depends(get_db),
                 current_user: User = Depends(get_current_user)):
    c = db.get(PhoneClaim, claim_id)
    if c is None or c.holder_id != current_user.id or c.status != "open":
        raise HTTPException(404, "Nothing to answer")
    c.holder_note = (body.note or "").strip()[:500] or None
    if body.still_mine:
        c.status = "disputed"  # the team decides
    else:
        move_number(db, c)
    db.commit()
    return claim_out(c, for_holder=True)
