"""A number the search hid stays hidden: adding someone by @username takes
nobody's permission, so it must not show it.

Run from my_aluta_api:  python -m pytest tests/test_hidden_phone.py -q
"""
import os
import sys

import pytest
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import crud  # noqa: E402
import schemas  # noqa: E402
from models import Base, Friend, User  # noqa: E402
from routers import users  # noqa: E402

THEIRS = "+255712000002"


@pytest.fixture
def world():
    engine = create_engine("sqlite://")
    Base.metadata.create_all(engine)
    db = sessionmaker(bind=engine)()
    for i in (1, 2):
        db.add(User(id=i, username=f"u{i}", email=f"u{i}@x.co",
                    phone=f"+25571200000{i}", hashed_password="x"))
    db.commit()
    users._looked_up.clear()
    yield db, db.get(User, 1), db.get(User, 2)
    db.close()


def add(db, me, who):
    return users.add_friend(schemas.FriendAdd(user_id=who.id), db, me)["user"]["phone"]


def seen(db, me):
    a = crud.get_friends_with_unread_counts(db, me.id)[0].phone
    b = users.get_all_users_except_current(me, db)[0].phone
    assert a == b
    return a


def test_by_username_it_stays_hidden_until_they_add_me(world):
    db, me, them = world
    assert users.lookup_user("u2", db, me)["user"]["phone"] is None
    assert add(db, me, them) is None and seen(db, me) is None
    assert users.get_user_status(2, db, me)["phone"] is None
    add(db, them, me)
    assert seen(db, me) == THEIRS


def test_by_number_i_have_it_already(world):
    db, me, them = world
    assert users.lookup_user("0712000002", db, me)["user"]["phone"] == THEIRS
    assert add(db, me, them) == THEIRS and seen(db, me) == THEIRS


def test_my_phone_book_or_a_search_by_number_shows_it_later(world):
    db, me, them = world
    add(db, me, them)
    assert seen(db, me) is None
    users.sync_contacts(schemas.ContactsSync(phones=["0712000002"]), db, me)
    assert seen(db, me) == THEIRS
    db.query(Friend).update({"by_name": True})
    db.commit()
    assert seen(db, me) is None
    users.lookup_user(THEIRS, db, me)
    assert seen(db, me) == THEIRS


def test_contacts_from_before_stay_as_they_were(world):
    db, me, them = world
    db.add(Friend(user_id=1, friend_id=2))
    db.commit()
    assert seen(db, me) == THEIRS
