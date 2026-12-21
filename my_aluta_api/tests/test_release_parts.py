"""A release sent in pieces: goes on after a break, never half-published.

Run from my_aluta_api:  python -m pytest tests/test_release_parts.py -q
"""
import hashlib
import os
import sys

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from routers import releases as rel  # noqa: E402

KEY = {"X-Release-Key": "k" * 20}
DATA = os.urandom(300_000)
SHA = hashlib.sha256(DATA).hexdigest()


@pytest.fixture
def c(tmp_path, monkeypatch):
    monkeypatch.setenv("RAILWAY_VOLUME_MOUNT_PATH", str(tmp_path))
    monkeypatch.setenv("RELEASE_KEY", "k" * 20)
    told = []
    monkeypatch.setattr(rel, "_announce", lambda m: told.append(m) or 0)
    rel._fails.clear()
    app = FastAPI()
    app.include_router(rel.router)
    client = TestClient(app)
    client.told = told
    yield client
    rel._fails.clear()


def part(c, a, b, at=None, sha=SHA):
    return c.post(f"/admin/release/part?sha={sha}&at={a if at is None else at}",
                  content=DATA[a:b], headers=KEY).json()["have"]


def finish(c, sha=SHA, **more):
    return c.post("/admin/release/finish", headers=KEY, json={
        "sha": sha, "platform": "android", "version": "1.2.3", "build": 9,
        "channel": "beta", **more})


def test_goes_on_after_a_break_and_publishes_to_beta_only(c):
    assert part(c, 0, 100_000) == 100_000
    assert part(c, 0, 100_000) == 100_000  # the answer got lost: sent again
    assert c.get(f"/admin/release/part?sha={SHA}", headers=KEY).json()["have"] == 100_000
    assert finish(c).status_code == 422  # not whole: nothing published
    assert rel._meta("android", "beta") is None and not c.told
    assert part(c, 0, 200_000) == 200_000 and part(c, 200_000, 300_000) == 300_000
    r = finish(c, notes="habari")
    assert r.status_code == 200 and r.json()["size"] == len(DATA)
    assert rel._meta("android") is None  # not everyone's
    m = rel._meta("android", "beta")
    assert (m["sha256"], m["notes"], len(c.told)) == (SHA, "habari", 1)
    with open(os.path.join(rel._dir("beta"), "aluta.apk"), "rb") as f:
        assert f.read() == DATA
    # Its last answer got lost: told so, announced once.
    assert finish(c).json()["already"] is True and len(c.told) == 1


def test_only_with_the_key_and_a_proper_name(c):
    assert c.get(f"/admin/release/part?sha={SHA}").status_code == 403
    assert c.post("/admin/release/finish", json={
        "sha": SHA, "platform": "android", "version": "1", "build": 1}).status_code == 403
    assert c.get("/admin/release/part?sha=../../x", headers=KEY).status_code == 400
    assert finish(c, channel="everyone").status_code == 400


def test_an_upload_given_up_on_leaves(c):
    part(c, 0, 1000)
    f = rel._part_file(SHA)
    os.utime(f, (1, 1))
    c.get(f"/admin/release/part?sha={'0' * 64}", headers=KEY)
    assert not os.path.exists(f)
