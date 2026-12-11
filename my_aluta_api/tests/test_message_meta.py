"""message_meta.clean_meta: what a message's extras keep and drop.

Run from my_aluta_api:  python -m pytest tests/test_message_meta.py -q
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from message_meta import clean_meta  # noqa: E402


def _m(**kw):
    out = clean_meta(json.dumps(kw))
    return json.loads(out) if out else None


def test_album_kept_with_position_and_count():
    assert _m(album={"id": "a1b2c3d4", "i": 2, "n": 5}) == {
        "album": {"id": "a1b2c3d4", "i": 2, "n": 5}}


def test_album_alongside_other_extras():
    got = _m(quiet=1, album={"id": "abcdef", "i": 0, "n": 2})
    assert got == {"quiet": 1, "album": {"id": "abcdef", "i": 0, "n": 2}}


def test_album_bad_id_dropped():
    assert _m(album={"id": "x", "i": 0, "n": 2}) is None
    assert _m(album={"id": "has space!", "i": 0}) is None
    assert _m(album={"i": 0, "n": 2}) is None


def test_album_out_of_range_numbers_dropped_id_kept():
    assert _m(album={"id": "abcdefgh", "i": 500, "n": 1}) == {
        "album": {"id": "abcdefgh"}}
    assert _m(album={"id": "abcdefgh", "i": "z"}) == {
        "album": {"id": "abcdefgh"}}


def test_unknown_keys_still_dropped():
    assert _m(album="not-a-dict", hacker=1) is None


class _Q:
    def __init__(self, hit): self.hit = hit; self.likes = []
    def filter(self, *a): return self
    def first(self): return (1,) if self.hit else None


class _DB:
    def __init__(self, hit): self.q = _Q(hit)
    def query(self, *a): return self.q


class _Msg:
    def __init__(self, meta, conv=None):
        self.meta, self.id, self.sender_id = meta, 9, 1
        self.receiver_id, self.conversation_id = 2, conv


def test_album_followup_needs_an_album():
    from message_meta import album_followup
    assert album_followup(_DB(True), _Msg(None)) is False
    assert album_followup(_DB(True), _Msg('{"quiet":1}')) is False


def test_album_followup_finds_an_earlier_photo():
    from message_meta import album_followup
    meta = '{"album":{"id":"abc123","i":1,"n":3}}'
    assert album_followup(_DB(True), _Msg(meta)) is True
    assert album_followup(_DB(False), _Msg(meta, conv=5)) is False


def test_resent_of_kept_when_a_positive_id():
    import json
    assert json.loads(_m(resent_of=42)) == {"resent_of": 42}
    assert _m(resent_of=0) is None
    assert _m(resent_of="nope") is None
