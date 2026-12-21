"""Memory backup: space counted right, nothing lost when a plan ends, nothing
left behind when it should go. (A stand-in bucket: no network.)

Run from my_aluta_api:  python -m pytest tests/test_backup_media.py -q
"""
import os
import sys
from datetime import timedelta

import pytest
from fastapi import HTTPException
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import backup_media as bm  # noqa: E402
import billing  # noqa: E402
import database  # noqa: E402
import tries  # noqa: E402
from models import BackupFile, Base, BucketTrash, User  # noqa: E402

MB = 1024 * 1024


class Bucket:
    def __init__(self):
        self.has = {}

    def on(self):
        return True

    def put_url(self, key, size):
        return f"put:{key}"

    def get_url(self, key):
        return f"get:{key}"

    def size_of(self, key):
        return self.has.get(key)

    def delete(self, key):
        self.has.pop(key, None)


@pytest.fixture
def world(monkeypatch):
    engine = create_engine("sqlite://", connect_args={"check_same_thread": False},
                           poolclass=__import__("sqlalchemy.pool", fromlist=["x"]).StaticPool)
    Base.metadata.create_all(engine)
    make = sessionmaker(bind=engine)
    db = make()
    for i in (1, 2):
        db.add(User(id=i, username=f"u{i}", email=f"u{i}@x.co", hashed_password="x"))
    db.commit()
    bucket = Bucket()
    for name in ("on", "put_url", "get_url", "size_of", "delete"):
        monkeypatch.setattr(bm.bucket_store, name, getattr(bucket, name))
    monkeypatch.setattr(database, "SessionLocal", make)
    monkeypatch.setattr(billing, "_seeded", False)
    monkeypatch.setenv("BACKUP_MEDIA_LIVE", "1")
    tries._tries.clear()
    yield db, db.get(User, 1), bucket
    db.close()


def fid(n):
    return f"{n:032x}"


def send(db, me, bucket, n, size=MB, kind="voice"):
    r = bm.start(bm.StartIn(fid=fid(n), kind=kind, size=size), db, me)
    if "url" in r:
        bucket.has[r["url"][4:]] = size
        bm.done(bm.FidIn(fid=fid(n)), db, me)
    return r


def plan(db, code):
    billing.ensure_seed(db)
    e = billing.Entitlement(plan_code=code, user_id=1, starts_at=billing.now(),
                            ends_at=billing.now() + timedelta(days=30), source="admin")
    db.add(e)
    db.commit()
    return e


def test_voice_notes_are_for_everyone_the_rest_is_paid(world):
    db, me, b = world
    assert "url" in send(db, me, b, 1)
    assert send(db, me, b, 2, kind="video") == {"why": "plan"}
    plan(db, "together")
    assert "url" in send(db, me, b, 2, kind="video")
    assert send(db, me, b, 2, kind="video") == {"have": True}


def test_space_counts_what_is_on_its_way(world):
    db, me, b = world
    bm.start(bm.StartIn(fid=fid(1), kind="voice", size=150 * MB), db, me)
    assert send(db, me, b, 2, size=60 * MB) == {"why": "full"}
    assert "url" in send(db, me, b, 3, size=50 * MB)


def test_a_plan_that_ends_deletes_nothing(world):
    db, me, b = world
    e = plan(db, "together")
    send(db, me, b, 1, size=190 * MB, kind="video")
    send(db, me, b, 2, size=190 * MB, kind="video")
    e.revoked_at = billing.now()
    db.commit()
    assert send(db, me, b, 3) == {"why": "full"}
    assert set(bm.fetch(bm.FetchIn(fids=[fid(1), fid(2)]), db, me)["urls"]) == {fid(1), fid(2)}


def test_only_what_really_arrived_is_kept(world):
    db, me, b = world
    r = bm.start(bm.StartIn(fid=fid(1), kind="voice", size=100), db, me)
    for there in (None, 99):
        b.has[r["url"][4:]] = there
        with pytest.raises(HTTPException):
            bm.done(bm.FidIn(fid=fid(1)), db, me)
    assert bm.listing(0, 10, db, me)["files"] == []


def test_nobody_reaches_anothers_files(world):
    db, me, b = world
    send(db, me, b, 1)
    other = db.get(User, 2)
    assert bm.fetch(bm.FetchIn(fids=[fid(1)]), db, other)["urls"] == {}
    bm.forget(bm.FetchIn(fids=[fid(1)]), db, other)
    assert len(bm.listing(0, 10, db, me)["files"]) == 1


def test_a_deleted_message_takes_its_copy(world):
    db, me, b = world
    send(db, me, b, 1)
    send(db, me, b, 2)
    bm.forget(bm.FetchIn(fids=[fid(1), fid(9)]), db, me)
    assert [f["fid"] for f in bm.listing(0, 10, db, me)["files"]] == [fid(2)]
    assert bm.housekeeping_once() == 1 and len(b.has) == 1


def test_the_offer_names_the_next_plan(world):
    db, me, b = world
    o = bm.space(db, me)["offer"]
    assert (o["code"], o["mb"], o["all"], o["price_tzs"]) == ("together", 5120, True, 3000)
    plan(db, "together")
    assert bm.space(db, me)["offer"]["code"] == "together_plus"
    plan(db, "together_plus")
    assert bm.space(db, me)["offer"] is None


def test_switched_off_takes_nothing_new_but_gives_back(world, monkeypatch):
    db, me, b = world
    send(db, me, b, 1)
    monkeypatch.setenv("BACKUP_MEDIA_LIVE", "")
    assert bm.space(db, me)["on"] is False
    with pytest.raises(HTTPException):
        send(db, me, b, 2)
    assert bm.fetch(bm.FetchIn(fids=[fid(1)]), db, me)["urls"]
    # Tried with a few people first.
    monkeypatch.setenv("BACKUP_MEDIA_LIVE", "Someone, U1")
    assert bm.space(db, me)["on"] is True
    assert bm.space(db, db.get(User, 2))["on"] is False


def test_deleted_files_leave_the_bucket(world):
    db, me, b = world
    send(db, me, b, 1)
    send(db, me, b, 2)
    bm.delete_all(db, me)
    assert bm.used_bytes(db, 1) == 0 and len(b.has) == 2
    assert bm.housekeeping_once() == 2 and b.has == {}


def test_an_unfinished_upload_gives_its_place_back(world):
    db, me, b = world
    bm.start(bm.StartIn(fid=fid(1), kind="voice", size=MB), db, me)
    bm.housekeeping_once()
    assert bm.used_bytes(db, 1) == MB  # may still be sending
    db.query(BackupFile).update({"started_at": bm._now() - bm.PENDING * 2})
    db.commit()
    assert bm.housekeeping_once() == 1 and bm.used_bytes(db, 1) == 0


def test_a_bucket_that_fails_keeps_the_list(world, monkeypatch):
    db, me, b = world
    send(db, me, b, 1)
    bm.delete_all(db, me)

    def no(_):
        raise RuntimeError("down")
    monkeypatch.setattr(bm.bucket_store, "delete", no)
    assert bm.housekeeping_once() == 0
    db.expire_all()
    assert db.query(BucketTrash).count() == 1


def test_people_see_it_only_once_it_is_live(monkeypatch):
    keys = lambda: {m["key"] for m in billing.public_meters()}  # noqa: E731
    monkeypatch.delenv("BACKUP_MEDIA_LIVE", raising=False)
    assert "backup_mb" not in keys() and "spaces" in keys()
    import bucket_store
    monkeypatch.setenv("BACKUP_MEDIA_LIVE", "1")
    monkeypatch.setattr(bucket_store, "on", lambda: True)
    assert "backup_mb" in keys()
