"""Who counts as one person (trust.py) and phone numbers bound to their email
(phone_binding.py), on an in-memory database.

Run from my_aluta_api:  python -m pytest tests/test_trust.py -q
"""
import os
import sys
from datetime import date, datetime, timedelta, timezone

import pytest
from fastapi import HTTPException
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import phone_binding as pb  # noqa: E402
import trust  # noqa: E402
from models import ActiveDay, Base, PhoneBinding, User, UserInstall  # noqa: E402

OLD = datetime.now(timezone.utc) - timedelta(days=60)


@pytest.fixture
def db():
    engine = create_engine("sqlite://")
    Base.metadata.create_all(engine)
    s = sessionmaker(bind=engine)()
    for i in range(1, 9):
        s.add(User(id=i, username=f"u{i}", email=f"u{i}@x.co", hashed_password="x",
                   phone=f"+2557000000{i:02d}", created_at=OLD))
    s.commit()
    yield s
    s.close()


def _refused(db, phone, email, uid=None):
    try:
        pb.check_free(db, phone, email, uid)
        return None
    except HTTPException as e:
        return e


# ── Who counts ──────────────────────────────────────────────────────────────

def test_new_accounts_count_once_established(db):
    db.add(User(id=20, username="new", email="new@x.co", hashed_password="x",
                created_at=datetime.now(timezone.utc) - timedelta(days=1)))
    db.commit()
    assert trust.distinct_people(db, [20]) == 0
    u = db.get(User, 20)
    u.created_at = datetime.now(timezone.utc) - timedelta(days=8)
    db.add(ActiveDay(user_id=20, day=date(2026, 12, 1)))
    db.commit()
    assert trust.distinct_people(db, [20]) == 0      # one active day only
    db.add(ActiveDay(user_id=20, day=date(2026, 12, 2)))
    db.commit()
    assert trust.distinct_people(db, [20]) == 1


def test_accounts_sharing_an_install_or_number_are_one_person(db):
    for uid, key in [(1, "X"), (2, "X"), (3, "Y"), (4, "Y"), (4, "Z"), (5, "Z")]:
        db.add(UserInstall(user_id=uid, install_key=key))
    db.get(User, 7).phone = db.get(User, 6).phone
    db.commit()
    # {1,2} · {3,4,5} (chained by Y and Z) · {6,7} (one number) · {8}
    assert trust.distinct_people(db, range(1, 9)) == 4


# ── A number belongs to its email ───────────────────────────────────────────

def test_backfill_binds_current_numbers(db):
    assert pb.backfill(db) == 8
    assert pb.backfill(db) == 0


def test_held_number_is_claimable_for_another_email(db):
    pb.backfill(db)
    e = _refused(db, "+255700000001", "someone@x.co")
    assert e is not None and e.status_code == 400
    assert e.headers == pb.CLAIMABLE


def test_left_behind_number_stays_with_its_email_for_the_hold(db):
    pb.backfill(db)
    u = db.get(User, 1)
    pb.release(db, u, u.phone)
    u.phone = "+255799999999"
    pb.bind(db, u, u.phone)
    db.commit()
    e = _refused(db, "+255700000001", "someone@x.co")
    assert e is not None and not e.headers            # not claimable: on hold
    assert _refused(db, "+255700000001", "u1@x.co") is None   # theirs to take back
    b = db.query(PhoneBinding).filter(
        PhoneBinding.phone_key == trust.phone_key("+255700000001")).first()
    b.released_at = datetime.now(timezone.utc) - timedelta(days=pb.HOLD_DAYS + 1)
    db.commit()
    assert _refused(db, "+255700000001", "someone@x.co") is None
    pb.backfill(db)                                    # hold over: forgotten
    assert db.query(PhoneBinding).filter(
        PhoneBinding.phone_key == trust.phone_key("+255700000001")).first() is None


def test_two_changes_a_month(db):
    u = db.get(User, 1)
    pb.check_change_allowed(db, u)
    pb.note_change(db, u)
    pb.note_change(db, u)
    db.commit()
    with pytest.raises(HTTPException) as e:
        pb.check_change_allowed(db, u)
    assert e.value.status_code == 429
