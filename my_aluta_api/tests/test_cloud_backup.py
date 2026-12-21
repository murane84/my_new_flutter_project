"""The chats' backup: whose recovery key locked it decides who may replace it.

Run from my_aluta_api:  python -m pytest tests/test_cloud_backup.py -q
"""
import base64
import os
import sys

import pytest
from fastapi import HTTPException
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import e2ee_backup as eb  # noqa: E402
from models import Base, User  # noqa: E402

NEW, OLD = "a" * 16, "b" * 16


@pytest.fixture
def world():
    engine = create_engine("sqlite://")
    Base.metadata.create_all(engine)
    db = sessionmaker(bind=engine)()
    me = User(id=1, username="u", email="u@x.co", hashed_password="x")
    db.add(me)
    db.commit()
    yield db, me
    db.close()


def put(world, what, **more):
    blob = base64.b64encode(b"ACB1" + b"0" * 40 + what).decode()
    return eb.put_backup({"blob": blob, **more}, *world)


def holds(world, what):
    return base64.b64decode(eb.get_backup(*world)["blob"]).endswith(what)


def test_an_old_phone_never_replaces_the_new_ones(world):
    put(world, b"new", kid=NEW)
    for old in ({"kid": OLD}, {}, {"kid": "?"}):  # also an app before marks
        with pytest.raises(HTTPException) as e:
            put(world, b"old", **old)
        assert e.value.status_code == 409
    assert holds(world, b"new") and eb.backup_info(*world)["kid"] == NEW
    put(world, b"newer", kid=NEW)
    assert holds(world, b"newer")


def test_unless_the_person_says_so(world):
    put(world, b"new", kid=NEW)
    put(world, b"mine", kid=OLD, replace=True)
    assert holds(world, b"mine") and eb.backup_info(*world)["kid"] == OLD


def test_apps_before_marks_keep_working(world):
    put(world, b"one")
    put(world, b"two")
    assert holds(world, b"two") and eb.backup_info(*world)["kid"] is None
    put(world, b"three", kid=NEW)  # updated: marked from now on
    assert eb.backup_info(*world)["kid"] == NEW
