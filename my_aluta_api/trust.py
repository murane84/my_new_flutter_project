"""Who counts as one real person when people agree on something.

Shared category names and Wallet Diary formats go to everyone once enough
different people agree (routers/pochi_categories.py, routers/wallet_formats.py).
So that one person can't be "enough people" alone:

* Only established accounts count: at least ESTABLISHED_DAYS old and opened
  on at least ACTIVE_DAYS different days — or OLD_ENOUGH_DAYS old.
* One person is every key known for them: the account, its phone number (one
  number can't move between emails — phone_binding.py), and every app install
  it was used from (a random id each install makes for itself). Accounts that
  share any key are one person.

All keys are keyed hashes (HMAC): nothing here can be read back into who.
"""
import hashlib
import hmac
import re
from datetime import date, datetime, timedelta, timezone
from typing import Iterable, Optional, Set

from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from config import SECRET_KEY

ESTABLISHED_DAYS = 7
ACTIVE_DAYS = 2
OLD_ENOUGH_DAYS = 30
KEEP_DAYS = 120

INSTALL_HEADER = "x-aluta-install"
_INSTALL_OK = re.compile(r"^[A-Za-z0-9_-]{16,64}$")


def _h(kind: str, value: str) -> str:
    return hmac.new(SECRET_KEY.encode(), f"trust:{kind}:{value}".encode(),
                    hashlib.sha256).hexdigest()[:40]


def phone_key(phone: str) -> str:
    return _h("phone", (phone or "").strip())


def install_of(request) -> Optional[str]:
    """The install's own random id from the request, as a key (or None)."""
    if request is None:
        return None
    raw = (request.headers.get(INSTALL_HEADER) or "").strip()
    return _h("install", raw) if _INSTALL_OK.match(raw) else None


def note_activity(db: Session, user, request=None) -> None:
    """The account opened the app today (and from this install). Cheap and
    quiet: never raises, commits only what it added."""
    from models import ActiveDay, UserInstall
    try:
        today = datetime.now(timezone.utc).date()
        if not db.query(ActiveDay.id).filter(
                ActiveDay.user_id == user.id, ActiveDay.day == today).first():
            db.add(ActiveDay(user_id=user.id, day=today))
            db.query(ActiveDay).filter(
                ActiveDay.user_id == user.id,
                ActiveDay.day < today - timedelta(days=KEEP_DAYS)).delete(
                    synchronize_session=False)
        key = install_of(request)
        if key:
            row = db.query(UserInstall).filter(
                UserInstall.user_id == user.id,
                UserInstall.install_key == key).first()
            if row is None:
                db.add(UserInstall(user_id=user.id, install_key=key))
            else:
                row.last_seen = datetime.now(timezone.utc)
        db.commit()
    except IntegrityError:
        db.rollback()
    except Exception:  # noqa: BLE001
        db.rollback()


def _aware(dt: Optional[datetime]) -> Optional[datetime]:
    if dt is None:
        return None
    return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)


def established(db: Session, user) -> bool:
    from models import ActiveDay
    made = _aware(getattr(user, "created_at", None))
    if made is None:
        return True  # from before sign-ups were dated: long-standing
    age = datetime.now(timezone.utc) - made
    if age >= timedelta(days=OLD_ENOUGH_DAYS):
        return True
    if age < timedelta(days=ESTABLISHED_DAYS):
        return False
    days = db.query(ActiveDay.id).filter(ActiveDay.user_id == user.id).count()
    return days >= ACTIVE_DAYS


def keys_of(db: Session, user, request=None) -> Set[str]:
    """Every key known for this person: account, number, installs."""
    from models import UserInstall
    keys = {"u:" + _h("user", str(user.id))}
    if getattr(user, "phone", None):
        keys.add("p:" + phone_key(user.phone))
    for (k,) in db.query(UserInstall.install_key).filter(UserInstall.user_id == user.id):
        keys.add("i:" + k)
    here = install_of(request)
    if here:
        keys.add("i:" + here)
    return keys


def distinct_people(db: Session, user_ids: Iterable[int]) -> int:
    """How many different people these accounts are (established ones only):
    accounts sharing a number or an install are one."""
    from models import User
    ids = sorted(set(user_ids))
    if not ids:
        return 0
    users = [u for u in db.query(User).filter(User.id.in_(ids)).all()
             if established(db, u)]
    parent = {u.id: u.id for u in users}

    def find(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    owner = {}
    for u in users:
        for k in keys_of(db, u):
            if k.startswith("u:"):
                continue
            if k in owner:
                a, b = find(owner[k]), find(u.id)
                if a != b:
                    parent[a] = b
            else:
                owner[k] = u.id
    return len({find(u.id) for u in users})
