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
