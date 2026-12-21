"""How often a password / reset code may be guessed (tries.py).

Run from my_aluta_api:  python -m pytest tests/test_tries.py -q
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import tries  # noqa: E402


def setup_function():
    tries._tries.clear()


def test_stops_after_the_limit_and_opens_again_later():
    assert all(tries.take("a", (5, 600), now=1000.0 + i) for i in range(5))
    assert not tries.take("a", (5, 600), now=1006.0)
    assert tries.take("b", (5, 600), now=1006.0)  # someone else isn't held
    assert tries.take("a", (5, 600), now=1601.0)


def test_a_slow_guesser_meets_the_day_limit():
    ok = sum(tries.take("a", (5, 600), (20, 86400), now=1000.0 + i * 700)
             for i in range(100))
    assert ok == 20


def test_the_right_answer_starts_again():
    for i in range(5):
        tries.take("a", (5, 600), now=1000.0 + i)
    tries.clear("a")
    assert tries.take("a", (5, 600), now=1006.0)
