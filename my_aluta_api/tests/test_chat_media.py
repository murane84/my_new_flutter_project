"""Chat files in the bucket: opened by the same address, by the same people,
gone when they should be. (A stand-in bucket: no network.)

Run from my_aluta_api:  python -m pytest tests/test_chat_media.py -q
"""
import io
import os
import sys
from datetime import datetime, timedelta, timezone

import pytest
from fastapi import Depends, FastAPI
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import auth  # noqa: E402
import billing  # noqa: E402
import bucket_store  # noqa: E402
import chat_media  # noqa: E402
import database  # noqa: E402
from models import (  # noqa: E402
    BackupFile, Base, BucketOwner, BucketTrash, MediaAsset, User)
from routers import attachments  # noqa: E402

BIG = os.urandom(700_000)
HERE = datetime.now(timezone.utc)


@pytest.fixture
def world(monkeypatch):
    engine = create_engine("sqlite://", poolclass=StaticPool,
                           connect_args={"check_same_thread": False})
    Base.metadata.create_all(engine)
    make = sessionmaker(bind=engine)
    db = make()
    for i in (1, 2):
        db.add(User(id=i, username=f"u{i}", email=f"u{i}@x.co", hashed_password="x"))
    db.commit()
    has = {}

    def put(key, body, size):
        has[key] = body if isinstance(body, bytes) else body.read()

    def read(key, a, b):
        d = has[key][a:b + 1]
        for i in range(0, len(d), 100_000):
            yield d[i:i + 100_000]

    monkeypatch.setattr(bucket_store, "on", lambda: True)
    monkeypatch.setattr(bucket_store, "put", put)
    monkeypatch.setattr(bucket_store, "read", read)
    monkeypatch.setattr(bucket_store, "size_of", lambda k: len(has[k]) if k in has else None)
    monkeypatch.setattr(bucket_store, "delete", lambda k: has.pop(k, None))
    monkeypatch.setattr(bucket_store, "listing",
                        lambda p: [(k, HERE - timedelta(days=1))
                                   for k in list(has) if k.startswith(p)])
    monkeypatch.setattr(database, "SessionLocal", make)
    monkeypatch.setattr(billing, "_seeded", False)
    monkeypatch.setenv("CHAT_MEDIA_BUCKET", "1")
    app = FastAPI()
    app.include_router(attachments.router)

    def session():
        s = make()
        try:
            yield s
        finally:
            s.close()

    who = {"id": 1}

    def me(s=Depends(session)):
        return s.get(User, who["id"])
    app.dependency_overrides[database.get_db] = session
    app.dependency_overrides[auth.get_current_user_flexible] = me
    app.dependency_overrides[attachments.get_current_user] = me
    yield TestClient(app), db, has, who
    db.close()


def send(c, data=BIG, mime="image/jpeg"):
    r = c.post("/upload/media", files={"file": ("a.jpg", io.BytesIO(data), mime)})
    assert r.status_code == 200, r.text
    assert r.json()["size"] == len(data)
    return r.json()["url"]


@pytest.mark.parametrize("where", ["bucket", "database"])
def test_whole_and_in_parts_wherever_it_is(world, monkeypatch, where):
    c, db, has, _ = world
    if where == "database":
        monkeypatch.setenv("CHAT_MEDIA_BUCKET", "")
    url = send(c)
    assert bool(has) == (where == "bucket")
    r = c.get(url)
    assert r.content == BIG and r.headers["content-length"] == str(len(BIG))
    n = len(BIG)
    for want, a, b in (("bytes=0-0", 0, 0), ("bytes=1000-", 1000, n - 1),
                       ("bytes=5-300000", 5, 300000), ("bytes=-10", n - 10, n - 1)):
        r = c.get(url, headers={"Range": want})
        assert r.status_code == 206 and r.content == BIG[a:b + 1]
        assert r.headers["content-range"] == f"bytes {a}-{b}/{n}"
    assert c.get(url, headers={"Range": f"bytes={n}-"}).status_code == 416
    assert c.get(url, headers={"Range": "bytes=x-y"}).content == BIG


def test_small_ones_stay_and_strangers_are_refused(world):
    c, db, has, who = world
    assert c.get(send(c, b"hello")).content == b"hello" and not has
    url = send(c)
    who["id"] = 2
    assert c.get(url).status_code == 403


def test_a_bucket_that_fails_falls_back(world, monkeypatch):
    c, db, has, _ = world

    def no(*_):
        raise RuntimeError("down")
    monkeypatch.setattr(bucket_store, "put", no)
    assert c.get(send(c)).content == BIG and not has


def test_a_bucket_that_cannot_answer_says_so(world, monkeypatch):
    c, db, has, _ = world
    url = send(c)

    def no(*_):
        raise RuntimeError("down")
        yield
    monkeypatch.setattr(bucket_store, "read", no)
    assert c.get(url).status_code == 503


def test_old_ones_move_and_let_go_ones_leave(world, monkeypatch):
    c, db, has, _ = world
    monkeypatch.setenv("CHAT_MEDIA_BUCKET", "")
    url = send(c)
    monkeypatch.setenv("CHAT_MEDIA_BUCKET", "1")
    chat_media.housekeeping_once()
    a = db.query(MediaAsset).one()
    assert a.data is None and a.obj and a.obj in has
    assert c.get(url).content == BIG
    db.query(MediaAsset).update({"ephemeral": True, "created_at": HERE - timedelta(days=9)})
    db.commit()
    attachments.media_housekeeping_once()
    assert c.get(url).status_code == 410
    chat_media.housekeeping_once()
    assert list(has) == [chat_media.OWNER]


def test_a_backup_upload_that_outlived_its_place_leaves(world):
    c, db, has, _ = world
    send(c)
    db.add(BackupFile(user_id=1, fid="a" * 64, kind="voice", size=1,
                      obj="m/mine", started_at=HERE))
    db.add(BucketTrash(obj="m/waiting", due_at=HERE))
    db.commit()
    has.update({"m/mine": b"1", "m/waiting": b"2", "m/lost": b"3"})
    chat_media.housekeeping_once()
    assert {k for k in has if k.startswith("m/")} == {"m/mine", "m/waiting"}


def test_a_file_moves_in_pieces(world, monkeypatch):
    c, db, has, _ = world
    monkeypatch.setenv("CHAT_MEDIA_BUCKET", "")
    url = send(c)
    monkeypatch.setenv("CHAT_MEDIA_BUCKET", "1")
    for piece in (100_000, len(BIG)):  # uneven, and ending exactly on one
        monkeypatch.setattr(chat_media, "PIECE", piece)
        chat_media.housekeeping_once()
        assert c.get(url).content == BIG
        db.query(MediaAsset).update({"obj": None, "data": BIG})
        db.commit()


def test_another_database_never_tidies_this_bucket(world):
    c, db, has, _ = world
    send(c)
    chat_media.housekeeping_once()  # marked as this database's
    n = len(has)
    db.query(MediaAsset).delete()
    db.query(BucketOwner).update({"token": "someone else"})
    db.commit()
    chat_media.housekeeping_once()
    assert len(has) == n
    # …nor claims one that's full of files it doesn't know.
    has.pop(chat_media.OWNER)
    chat_media.housekeeping_once()
    assert len(has) == n - 1
