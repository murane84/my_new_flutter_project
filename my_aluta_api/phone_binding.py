"""A phone number belongs to one email.

Every number an account uses is bound to its email (keyed hashes only, in
PhoneBinding). The binding outlives a change of number, clearing it and even
deleting the account, so a number can't hop to a new account to look like
another person (trust.py counts people by number too).

What stays easy:
* A new SIM: change the number in Profile — the new one binds to your email;
  the old one stays yours for HOLD_DAYS (switch back any time), then anyone
  may register it (networks recycle numbers that sit unused).
* At most MAX_CHANGES changes in CHANGE_WINDOW_DAYS.
* Your own email again (re-registering after deleting): your numbers are
  still yours.
* A number another account still holds: "This is my number now" — a claim
  the team decides (PhoneClaim); the holder is told and can answer.
"""
import hashlib
import hmac
from datetime import datetime, timedelta, timezone
from typing import Optional

from fastapi import HTTPException
from sqlalchemy.orm import Session

from config import SECRET_KEY
from trust import phone_key

HOLD_DAYS = 90
# On "already registered" when another account holds the number now: the app
# offers "This is my number now". (A header, so older apps still show the text.)
CLAIMABLE = {"X-Phone-Claimable": "1"}
MAX_CHANGES = 2
CHANGE_WINDOW_DAYS = 30


def email_key(email: str) -> str:
    return hmac.new(SECRET_KEY.encode(), f"bind:email:{(email or '').strip().lower()}".encode(),
                    hashlib.sha256).hexdigest()[:40]


def _aware(dt):
    if dt is None:
        return None
    return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)


def check_free(db: Session, phone: str, email: str, user_id: Optional[int] = None) -> None:
    """Raises HTTPException(400) unless [phone] may go on the account with
    [email]. The detail says why; the CLAIMABLE header marks that another
    account holds it now (then "This is my number now" applies)."""
    from models import PhoneBinding, User
    # A live account holding it (also from before bindings existed).
    q = db.query(User).filter(User.phone == phone)
    if user_id is not None:
        q = q.filter(User.id != user_id)
    if q.first() is not None:
        raise HTTPException(400, detail=("That phone number is already registered."), headers=CLAIMABLE)
    b = db.query(PhoneBinding).filter(PhoneBinding.phone_key == phone_key(phone)).first()
    if b is None or b.email_key == email_key(email):
        return
    left = _aware(b.released_at)
    if b.user_id is None and left is not None:
        free_at = left + timedelta(days=HOLD_DAYS)
        if datetime.now(timezone.utc) >= free_at:
            return
        raise HTTPException(400, detail=("That number was used by another account until recently. "
                        f"It can be registered again from {free_at:%d %B %Y}."))
    raise HTTPException(400, detail=("That phone number is already registered."), headers=CLAIMABLE)


def bind(db: Session, user, phone: str) -> None:
    """[phone] is [user]'s now (call after check_free)."""
    from models import PhoneBinding
    key = phone_key(phone)
    b = db.query(PhoneBinding).filter(PhoneBinding.phone_key == key).first()
    if b is None:
        b = PhoneBinding(phone_key=key, email_key=email_key(user.email))
        db.add(b)
    b.email_key = email_key(user.email)
    b.user_id = user.id
    b.released_at = None


def release(db: Session, user, phone: Optional[str]) -> None:
    """[user] left [phone] behind: still theirs for HOLD_DAYS, then free."""
    from models import PhoneBinding
    if not phone:
        return
    b = db.query(PhoneBinding).filter(PhoneBinding.phone_key == phone_key(phone)).first()
    if b is not None and b.user_id == user.id:
        b.user_id = None
        b.released_at = datetime.now(timezone.utc)


def check_change_allowed(db: Session, user) -> None:
    from models import PhoneChange
    since = datetime.now(timezone.utc) - timedelta(days=CHANGE_WINDOW_DAYS)
    n = db.query(PhoneChange).filter(PhoneChange.user_id == user.id,
                                     PhoneChange.created_at >= since).count()
    if n >= MAX_CHANGES:
        raise HTTPException(429, detail=(f"You've changed your number {MAX_CHANGES} times in the last "
                        f"{CHANGE_WINDOW_DAYS} days. Try again later, or ask us in "
                        "Settings → Report a problem."))


def note_change(db: Session, user) -> None:
    from models import PhoneChange
    db.add(PhoneChange(user_id=user.id))


def move_email(db: Session, old_email: str, new_email: str) -> None:
    """An account changed its email: its numbers — held, and left behind but
    still on hold — follow it."""
    from models import PhoneBinding
    db.query(PhoneBinding).filter(PhoneBinding.email_key == email_key(old_email)).update(
        {PhoneBinding.email_key: email_key(new_email)}, synchronize_session=False)


def backfill(db: Session) -> int:
    """Bind every account's current number to its email (first deploy, and
    any number set before this existed), and forget numbers whose hold is
    over (every boot). Returns how many were bound."""
    from models import PhoneBinding, User
    have = {k for (k,) in db.query(PhoneBinding.phone_key).all()}
    n = 0
    for u in db.query(User).filter(User.phone.isnot(None)).all():
        if not u.phone or not u.email:
            continue
        key = phone_key(u.phone)
        if key in have:
            continue
        db.add(PhoneBinding(phone_key=key, email_key=email_key(u.email), user_id=u.id))
        have.add(key)
        n += 1
    # A number left behind longer than the hold binds nothing any more: gone.
    db.query(PhoneBinding).filter(
        PhoneBinding.user_id.is_(None),
        PhoneBinding.released_at < datetime.now(timezone.utc) - timedelta(days=HOLD_DAYS),
    ).delete(synchronize_session=False)
    db.commit()
    return n
