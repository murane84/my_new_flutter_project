"""Our Wallet Diary rules (our_wallet.py) on an in-memory database.

Run from my_aluta_api:  python -m pytest tests/test_our_wallet.py -q
"""
import os
import sys
from datetime import timedelta

import pytest
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import our_wallet as ow  # noqa: E402
from models import Base, User  # noqa: E402

ALICE, BOB, CARO, DAN = 1, 2, 3, 4


@pytest.fixture
def db():
    engine = create_engine("sqlite://")
    Base.metadata.create_all(engine)
    s = sessionmaker(bind=engine)()
    for uid, name in [(ALICE, "alice"), (BOB, "bob"), (CARO, "caro"), (DAN, "dan")]:
        s.add(User(id=uid, username=name, email=f"{name}@x", hashed_password="x"))
    s.commit()
    yield s
    s.close()


def group_on(db, members=(ALICE, BOB, CARO)):
    w = ow.ensure(db, "group", "10")
    ow.set_enabled(db, w, True, ALICE, members)
    return w


def test_off_until_an_admin_turns_it_on(db):
    w = ow.ensure(db, "group", "10")
    assert not w.enabled
    assert not ow.is_in(db, w, ALICE)
    with pytest.raises(ow.WalletError):
        ow.add_entry(db, w, ALICE, "{}")


def test_turning_on_puts_every_member_in(db):
    w = group_on(db)
    assert ow.members_in(db, w) == {ALICE, BOB, CARO}


def test_off_and_on_again_keeps_who_left(db):
    w = group_on(db)
    ow.leave(db, w, BOB)
    ow.set_enabled(db, w, False, ALICE, [ALICE, BOB, CARO])
    assert not ow.is_in(db, w, ALICE)  # hidden while off
    ow.set_enabled(db, w, True, ALICE, [ALICE, BOB, CARO])
    assert ow.members_in(db, w) == {ALICE, CARO}


def test_leaving_and_removing(db):
    w = group_on(db)
    ow.leave(db, w, BOB)
    ow.remove(db, w, ALICE, CARO)
    assert ow.members_in(db, w) == {ALICE}
    with pytest.raises(ow.WalletError):
        ow.add_entry(db, w, BOB, "{}")


def test_rejoin_needs_every_member_yes(db):
    w = group_on(db)
    ow.leave(db, w, CARO)
    req = ow.request_join(db, w, CARO)
    assert req.state == "open"
    ow.vote(db, req, ALICE, True)
    assert req.state == "open"  # Bob hasn't answered
    ow.vote(db, req, BOB, True)
    assert req.state == "accepted"
    assert ow.is_in(db, w, CARO)


def test_any_no_declines(db):
    w = group_on(db)
    ow.leave(db, w, CARO)
    req = ow.request_join(db, w, CARO)
    ow.vote(db, req, ALICE, True)
    ow.vote(db, req, BOB, False)
    assert req.state == "declined"
    assert not ow.is_in(db, w, CARO)


def test_late_group_joiner_must_ask(db):
    w = group_on(db)
    assert not ow.is_in(db, w, DAN)  # joined the group after: out
    req = ow.request_join(db, w, DAN)
    assert sorted(ow.tally(db, req)["voters"]) == [ALICE, BOB, CARO]


def test_only_members_in_vote_and_once_decided_no_more(db):
    w = group_on(db)
    ow.leave(db, w, CARO)
    req = ow.request_join(db, w, CARO)
    with pytest.raises(ow.WalletError):
        ow.vote(db, req, DAN, True)  # not in the wallet
    with pytest.raises(ow.WalletError):
        ow.vote(db, req, CARO, True)  # can't vote on yourself
    ow.vote(db, req, ALICE, False)
    with pytest.raises(ow.WalletError):
        ow.vote(db, req, BOB, True)


def test_someone_accepted_meanwhile_gets_a_say(db):
    w = group_on(db)
    ow.leave(db, w, CARO)
    ow.leave(db, w, BOB)
    r_caro = ow.request_join(db, w, CARO)
    r_bob = ow.request_join(db, w, BOB)
    ow.vote(db, r_bob, ALICE, True)
    assert r_bob.state == "accepted"  # Bob is in now…
    ow.vote(db, r_caro, ALICE, True)
    assert r_caro.state == "open"     # …so Caro needs his yes too
    ow.vote(db, r_caro, BOB, True)
    assert r_caro.state == "accepted"


def test_members_on_an_older_app_dont_stall_a_vote(db, monkeypatch):
    w = group_on(db)
    ow.leave(db, w, CARO)
    monkeypatch.setattr(ow, "can_vote", lambda db, uid: uid != BOB)
    req = ow.request_join(db, w, CARO)
    with pytest.raises(ow.WalletError):
        ow.vote(db, req, BOB, True)
    ow.vote(db, req, ALICE, True)
    assert req.state == "accepted"


def test_a_voter_who_leaves_no_longer_counts(db):
    w = group_on(db)
    ow.leave(db, w, CARO)
    req = ow.request_join(db, w, CARO)
    ow.vote(db, req, ALICE, True)
    ow.leave(db, w, BOB)  # the last one we were waiting for
    assert req.state == "accepted"


def test_expires_after_14_days_never_auto_approved(db):
    w = group_on(db)
    ow.leave(db, w, CARO)
    req = ow.request_join(db, w, CARO)
    ow.vote(db, req, ALICE, True)
    req.expires_at = ow._now() - timedelta(seconds=1)
    assert ow.evaluate(db, req) == "expired"
    assert not ow.is_in(db, w, CARO)


def test_every_ended_request_is_announced_once(db):
    w = group_on(db)
    ow.leave(db, w, CARO)
    ow.leave(db, w, DAN) if ow.is_in(db, w, DAN) else None
    req = ow.request_join(db, w, CARO)
    ow.vote(db, req, ALICE, True)
    req.expires_at = ow._now() - timedelta(seconds=1)
    due = ow.to_announce(db)
    assert [r.id for r in due] == [req.id] and req.state == "expired"
    ow.mark_told(db, req)
    assert ow.to_announce(db) == []
    # Decided because the last voter left: announced too.
    ow.leave(db, w, BOB)
    req2 = ow.request_join(db, w, DAN)
    ow.vote(db, req2, ALICE, True)
    assert req2.state == "accepted" and [r.id for r in ow.to_announce(db)] == [req2.id]


def test_withdrawn_needs_no_news(db):
    w = group_on(db)
    ow.leave(db, w, CARO)
    req = ow.request_join(db, w, CARO)
    ow.withdraw(db, req, CARO)
    assert ow.to_announce(db) == [] and req.told_at is not None


def test_one_open_request_at_a_time_and_withdraw(db):
    w = group_on(db)
    ow.leave(db, w, CARO)
    req = ow.request_join(db, w, CARO)
    with pytest.raises(ow.WalletError):
        ow.request_join(db, w, CARO)
    ow.withdraw(db, req, CARO)
    with pytest.raises(ow.WalletError):
        ow.request_join(db, w, CARO)  # not again the same day
    req.created_at = ow._now() - timedelta(hours=25)
    assert ow.request_join(db, w, CARO).state == "open"


def test_entries_sealed_kept_and_corrected(db):
    w = group_on(db)
    a = ow.add_entry(db, w, ALICE, "🔒s1.abc")
    assert a.sealed
    b = ow.add_entry(db, w, ALICE, "🔒s1.def", corrects=a.id)
    assert [e.id for e in ow.entries(db, w)] == [a.id, b.id]
    assert [e.id for e in ow.entries(db, w, after=a.id)] == [b.id]
    with pytest.raises(ow.WalletError):
        ow.add_entry(db, w, CARO, "🔒s1.x", corrects=a.id)  # not her entry
    with pytest.raises(ow.WalletError):
        ow.add_entry(db, w, ALICE, "🔒s1.again", corrects=a.id)  # already corrected
    with pytest.raises(ow.WalletError):
        ow.add_entry(db, w, ALICE, "🔒bad")
    with pytest.raises(ow.WalletError):
        ow.add_entry(db, w, ALICE, '{"amount": 5000}')  # never readable
    with pytest.raises(ow.WalletError):
        ow.add_entry(db, w, ALICE, ow.SEALED_PREFIX + "x" * ow.MAX_PAYLOAD)


def test_debt_on_someone_waits_for_their_ok(db):
    w = group_on(db)
    e = ow.add_entry(db, w, ALICE, "🔒s1.loan", tagged_user_id=BOB, needs_ok=True)
    assert e.confirm == "waiting"
    with pytest.raises(ow.WalletError):
        ow.confirm_entry(db, e, CARO, True)
    ow.confirm_entry(db, e, BOB, True)
    assert e.confirm == "ok"
    # A refund to someone (no debt on them) counts at once.
    r = ow.add_entry(db, w, ALICE, "🔒s1.refund", tagged_user_id=BOB)
    assert r.confirm == "none"
    with pytest.raises(ow.WalletError):
        ow.add_entry(db, w, ALICE, "🔒s1.x", tagged_user_id=DAN)  # not in


def test_our_space_bond_is_always_on_for_both(db):
    w = ow.open_bond(db, "1:2", ALICE, BOB)
    assert w.enabled and ow.members_in(db, w) == {ALICE, BOB}
    with pytest.raises(ow.WalletError):
        ow.leave(db, w, ALICE)
    with pytest.raises(ow.WalletError):
        ow.request_join(db, w, CARO)
    assert ow.open_bond(db, "1:2", BOB, ALICE).id == w.id


# ── two friends in their chat ────────────────────────────────────────────

def test_chat_wallet_starts_only_when_both_agree(db):
    w = ow.ensure(db, "space", "1:3")
    assert not ow.pair_propose(db, w, ALICE, CARO)
    assert not w.enabled and ow.pair_proposal_by(db, w, ALICE, CARO) == ALICE
    with pytest.raises(ow.WalletError):
        ow.add_entry(db, w, ALICE, "🔒s1.x")  # not on yet
    assert ow.pair_answer(db, w, CARO, ALICE, True)
    assert w.enabled and ow.members_in(db, w) == {ALICE, CARO}


def test_chat_wallet_not_now_then_wait_a_day(db):
    w = ow.ensure(db, "space", "1:3")
    ow.pair_propose(db, w, ALICE, CARO)
    ow.pair_answer(db, w, CARO, ALICE, False)
    assert not w.enabled and ow.pair_proposal_by(db, w, ALICE, CARO) is None
    with pytest.raises(ow.WalletError):
        ow.pair_propose(db, w, ALICE, CARO)
    # Caro may still propose herself; Alice agreeing turns it on.
    ow.pair_propose(db, w, CARO, ALICE)
    assert ow.pair_propose(db, w, ALICE, CARO) and w.enabled


def test_chat_wallet_either_turns_off_and_both_agree_again(db):
    w = ow.ensure(db, "space", "1:3")
    ow.pair_propose(db, w, ALICE, CARO)
    ow.pair_answer(db, w, CARO, ALICE, True)
    e = ow.add_entry(db, w, ALICE, "🔒s1.kept")
    ow.pair_stop(db, w, CARO, ALICE)
    assert not w.enabled and not ow.is_in(db, w, ALICE)
    ow.pair_propose(db, w, ALICE, CARO)
    ow.pair_answer(db, w, CARO, ALICE, True)
    assert [x.id for x in ow.entries(db, w)] == [e.id]  # nothing lost


def test_bonding_later_keeps_the_chat_wallet(db):
    w = ow.ensure(db, "space", "1:2")
    ow.pair_propose(db, w, ALICE, BOB)
    ow.pair_answer(db, w, BOB, ALICE, True)
    e = ow.add_entry(db, w, BOB, "🔒s1.before")
    ow.pair_stop(db, w, ALICE, BOB)
    b = ow.open_bond(db, "1:2", ALICE, BOB)  # they bond: always on, both in
    assert b.id == w.id and b.enabled and ow.members_in(db, b) == {ALICE, BOB}
    assert [x.id for x in ow.entries(db, b)] == [e.id]


# ── an account is deleted ────────────────────────────────────────────────────

def test_deleted_account_leaves_and_its_waiting_debts_stop_waiting(db):
    w = group_on(db)
    loan = ow.add_entry(db, w, ALICE, "🔒s1.loan", tagged_user_id=BOB, needs_ok=True)
    assert loan.confirm == "waiting"
    ow.leave(db, w, CARO)
    req = ow.request_join(db, w, CARO)
    ow.forget_user(db, BOB)
    assert ow.members_in(db, w) == {ALICE}
    assert loan.confirm == "no"           # can't be confirmed any more
    # Caro's request is re-counted without Bob: Alice alone decides now.
    assert req.state == "open"
    ow.vote(db, req, ALICE, True)
    assert req.state == "accepted"


def test_deleted_account_turns_off_its_two_person_wallets(db):
    w = ow.open_bond(db, "1:2", ALICE, BOB)
    assert w.enabled
    ow.add_entry(db, w, ALICE, "🔒s1.x")
    ow.forget_user(db, BOB)
    assert not w.enabled
    # The record stays for the other person's history.
    assert len(ow.entries(db, w)) == 1


def test_deleted_accounts_own_request_is_withdrawn(db):
    w = group_on(db)
    ow.leave(db, w, CARO)
    req = ow.request_join(db, w, CARO)
    ow.forget_user(db, CARO)
    assert req.state == "withdrawn"

