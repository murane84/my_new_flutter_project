"""Our Wallet Diary — the shared money record of a group or an Our Space bond.

The rules (Design spec rev. 3, 4 Dec 2026):
* Kept apart from chat. Entries are their own rows, never messages.
* A group's wallet is OFF until a group admin turns it on. Turning it on
  puts every current group member IN.
* A member may LEAVE (or an admin removes them). Out members get no wallet
  notifications and see the menu item greyed out.
* To (re)join, a group member sends a REQUEST. Every member who is in votes
  (whoever is in at the time — someone accepted meanwhile gets a say, someone
  who left doesn't); it is accepted only when ALL of them say yes. Any no declines it. After
  14 days unanswered it expires — never auto-approved.
* Every member who is in posts, counted at once. An entry that puts a debt on
  another member names them and waits for their ✓.
* Our Space (a 1:1 bond): always on, both partners in, nothing to request.
* Entries are always sealed by the app ("🔒s1.…"); the server refuses a
  readable one, so it never holds an amount or a note. Nothing is deleted; a mistake is
  fixed with a correcting entry.

Everything here takes a SQLAlchemy session and plain values, so the router
stays thin and this file can be tested on its own (tests/test_our_wallet.py).
"""
import json
from datetime import datetime, timedelta, timezone
from typing import Iterable, Optional

from models import (OurWallet, OurWalletEntry, OurWalletJoinRequest,
                    OurWalletMember)

SEALED_PREFIX = "🔒s1."
MAX_PAYLOAD = 16000
REQUEST_DAYS = 14
# One new join request a day per person and wallet, so asking again right
# after a no (or withdrawing and asking again) can't keep pinging everyone.
REQUEST_GAP = timedelta(hours=24)
KINDS = ("group", "space")


# Who can take part in a vote. The router sets this to "their Aluta has Our
# Wallet Diary" (compat.py), so a member still on an older app can't stall a
# join request they can't even see. Tests leave it open to everyone.
def _anyone(db, uid: int) -> bool:
    return True


can_vote = _anyone


class WalletError(Exception):
    """A rule was broken; `status` is the HTTP code to answer with."""

    def __init__(self, message: str, status: int = 400):
        super().__init__(message)
        self.status = status


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _aware(dt):
    if dt is None:
        return None
    return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)


# ── wallets and who is in ────────────────────────────────────────────────────

def find(db, kind: str, ref: str) -> Optional[OurWallet]:
    return (db.query(OurWallet)
            .filter(OurWallet.kind == kind, OurWallet.ref == str(ref)).first())


def ensure(db, kind: str, ref: str) -> OurWallet:
    if kind not in KINDS:
        raise WalletError("Unknown wallet kind")
    w = find(db, kind, ref)
    if w is None:
        w = OurWallet(kind=kind, ref=str(ref), enabled=False)
        db.add(w)
        db.flush()
    return w


def _row(db, w: OurWallet, uid: int) -> Optional[OurWalletMember]:
    return (db.query(OurWalletMember)
            .filter(OurWalletMember.wallet_id == w.id,
                    OurWalletMember.user_id == uid).first())


def _set(db, w: OurWallet, uid: int, status: str, by: Optional[int]) -> None:
    r = _row(db, w, uid)
    if r is None:
        db.add(OurWalletMember(wallet_id=w.id, user_id=uid, status=status,
                               changed_by=by, changed_at=_now()))
    elif r.status != status:
        r.status = status
        r.changed_by = by
        r.changed_at = _now()
    db.flush()


def members_in(db, w: OurWallet) -> set:
    return {r.user_id for r in db.query(OurWalletMember)
            .filter(OurWalletMember.wallet_id == w.id,
                    OurWalletMember.status == "in").all()}


def is_in(db, w: Optional[OurWallet], uid: int) -> bool:
    if w is None or not w.enabled:
        return False
    r = _row(db, w, uid)
    return r is not None and r.status == "in"


def member_rows(db, w: OurWallet) -> list:
    return db.query(OurWalletMember).filter(OurWalletMember.wallet_id == w.id).all()


# ── a group's switch, leaving and removing ───────────────────────────────────

def set_enabled(db, w: OurWallet, on: bool, admin_id: int,
                group_members: Iterable[int]) -> OurWallet:
    """An admin turns a group's wallet on or off. The first time it is turned
    on, everyone in the group is in. Turning it off hides it; nothing is
    lost, and turning it on again keeps who was in and out."""
    if w.kind != "group":
        raise WalletError("Only a group's wallet has a switch")
    first = on and not member_rows(db, w)
    w.enabled = bool(on)
    w.enabled_by = admin_id
    w.updated_at = _now()
    if first:
        for uid in set(group_members):
            _set(db, w, uid, "in", admin_id)
    db.flush()
    return w


def open_bond(db, pair_key: str, a: int, b: int) -> OurWallet:
    """An Our Space bond's wallet: always on, both partners in. The same
    wallet two friends may have started in their chat (one per pair of
    people), so bonding later keeps everything they recorded."""
    w = ensure(db, "space", pair_key)
    if not w.enabled:
        w.enabled = True
        w.updated_at = _now()
    for uid in (a, b):
        _set(db, w, uid, "in", None)
    db.flush()
    return w


# ── two friends in their chat (not bonded): on only when both agree ─────────
#
# The pair's wallet is the same row an Our Space bond uses (kind 'space',
# ref 'lo:hi'). Not bonded, it is off until one proposes and the other
# agrees; a member row 'in' = "I agreed". Either can turn it off (both must
# agree again to turn it on); nothing recorded is lost.

PROPOSE_GAP = timedelta(hours=24)


def pair_proposal_by(db, w: OurWallet, a: int, b: int) -> Optional[int]:
    """Who proposed and waits for the other (off, exactly one agreed)."""
    if w.enabled:
        return None
    agreed = [u for u in (a, b) if (_row(db, w, u) or OurWalletMember(status="out")).status == "in"]
    return agreed[0] if len(agreed) == 1 else None


def pair_propose(db, w: OurWallet, me: int, other: int) -> bool:
    """Propose (or agree to their proposal). True when it is now on."""
    if w.enabled:
        raise WalletError("It's already on")
    # After a "not now" (their answer to my proposal), wait a day before
    # asking again — agreeing to THEIR proposal is always fine.
    mine = _row(db, w, me)
    theirs_waiting = pair_proposal_by(db, w, me, other) == other
    if (not theirs_waiting and mine is not None and mine.status == "out"
            and mine.changed_by == other
            and _now() - _aware(mine.changed_at) < PROPOSE_GAP):
        raise WalletError("They said not now — you can ask again tomorrow", 429)
    _set(db, w, me, "in", me)
    if pair_proposal_by(db, w, me, other) is None and is_in_row(db, w, other):
        w.enabled = True  # they had proposed: both agree now
        w.updated_at = _now()
    db.flush()
    return w.enabled


def is_in_row(db, w: OurWallet, uid: int) -> bool:
    r = _row(db, w, uid)
    return r is not None and r.status == "in"


def pair_answer(db, w: OurWallet, me: int, other: int, yes: bool) -> bool:
    if pair_proposal_by(db, w, me, other) != other:
        raise WalletError("Nothing to answer")
    if yes:
        return pair_propose(db, w, me, other)
    _set(db, w, other, "out", me)  # "not now": their proposal ends
    return False


def pair_withdraw(db, w: OurWallet, me: int, other: int) -> None:
    if pair_proposal_by(db, w, me, other) != me:
        raise WalletError("Nothing to withdraw")
    _set(db, w, me, "out", me)


def pair_stop(db, w: OurWallet, me: int, other: int) -> None:
    """Either of two (unbonded) friends turns it off for both."""
    if not w.enabled:
        raise WalletError("It's already off")
    w.enabled = False
    w.updated_at = _now()
    for uid in (me, other):
        _set(db, w, uid, "out", None)  # (not a "not now": no wait after it)
    db.flush()


def leave(db, w: OurWallet, uid: int) -> None:
    if w.kind != "group":
        raise WalletError("An Our Space wallet is shared by both of you")
    if not is_in(db, w, uid):
        raise WalletError("You are not in this wallet")
    _set(db, w, uid, "out", uid)
    _recheck_open_requests(db, w)


def remove(db, w: OurWallet, admin_id: int, uid: int) -> None:
    if w.kind != "group":
        raise WalletError("An Our Space wallet is shared by both of you")
    if not is_in(db, w, uid):
        raise WalletError("Not in this wallet")
    _set(db, w, uid, "out", admin_id)
    _recheck_open_requests(db, w)


# ── asking to (re)join, and the all-yes vote ─────────────────────────────────

def _votes(req) -> dict:
    try:
        return {str(k): bool(v) for k, v in json.loads(req.votes or "{}").items()}
    except Exception:
        return {}


def open_request(db, w: OurWallet, uid: int) -> Optional[OurWalletJoinRequest]:
    reqs = (db.query(OurWalletJoinRequest)
            .filter(OurWalletJoinRequest.wallet_id == w.id,
                    OurWalletJoinRequest.user_id == uid,
                    OurWalletJoinRequest.state == "open").all())
    for r in reqs:
        evaluate(db, r)
    return next((r for r in reqs if r.state == "open"), None)


def open_requests(db, w: OurWallet) -> list:
    reqs = (db.query(OurWalletJoinRequest)
            .filter(OurWalletJoinRequest.wallet_id == w.id,
                    OurWalletJoinRequest.state == "open")
            .order_by(OurWalletJoinRequest.id).all())
    for r in reqs:
        evaluate(db, r)
    return [r for r in reqs if r.state == "open"]


def request_join(db, w: OurWallet, uid: int) -> OurWalletJoinRequest:
    if w.kind != "group":
        raise WalletError("Nothing to ask: both of you are in")
    if not w.enabled:
        raise WalletError("This group's wallet is off")
    if is_in(db, w, uid):
        raise WalletError("You are already in")
    if open_request(db, w, uid) is not None:
        raise WalletError("Your request is already waiting")
    last = (db.query(OurWalletJoinRequest)
            .filter(OurWalletJoinRequest.wallet_id == w.id,
                    OurWalletJoinRequest.user_id == uid)
            .order_by(OurWalletJoinRequest.id.desc()).first())
    if last is not None and _now() - _aware(last.created_at) < REQUEST_GAP:
        raise WalletError("You can ask again tomorrow", 429)
    voters = sorted(members_in(db, w))
    req = OurWalletJoinRequest(
        wallet_id=w.id, user_id=uid, state="open",
        voters=json.dumps(voters), votes="{}",
        created_at=_now(), expires_at=_now() + timedelta(days=REQUEST_DAYS))
    db.add(req)
    db.flush()
    evaluate(db, req)  # nobody in → nobody to ask: accepted at once
    return req


def withdraw(db, req: OurWalletJoinRequest, uid: int) -> None:
    if req.user_id != uid:
        raise WalletError("Not your request", 403)
    if req.state != "open":
        raise WalletError("This request is already decided")
    req.state = "withdrawn"
    req.decided_at = _now()
    db.flush()


def vote(db, req: OurWalletJoinRequest, uid: int, yes: bool) -> OurWalletJoinRequest:
    w = db.get(OurWallet, req.wallet_id)
    evaluate(db, req)
    if req.state != "open":
        raise WalletError("This request is already decided")
    if uid == req.user_id or not is_in(db, w, uid) or not can_vote(db, uid):
        raise WalletError("Only members who are in decide", 403)
    v = _votes(req)
    v[str(uid)] = bool(yes)
    req.votes = json.dumps(v)
    db.flush()
    evaluate(db, req)
    return req


def tally(db, req: OurWalletJoinRequest) -> dict:
    """Who decides: EVERY member who is in right now (someone accepted
    meanwhile gets a say too; someone who left no longer counts), except
    members whose app can't show the wallet. And how they voted."""
    w = db.get(OurWallet, req.wallet_id)
    still = sorted(u for u in members_in(db, w)
                   if u != req.user_id and can_vote(db, u))
    v = _votes(req)
    return {
        "needed": len(still),
        "yes": sum(1 for u in still if v.get(str(u)) is True),
        "no": sum(1 for u in still if v.get(str(u)) is False),
        "waiting_for": [u for u in still if str(u) not in v],
        "voters": still,
    }


def evaluate(db, req: OurWalletJoinRequest) -> str:
    """Decide the request if it can be decided. Returns its state."""
    if req.state != "open":
        return req.state
    w = db.get(OurWallet, req.wallet_id)
    t = tally(db, req)
    if t["no"] > 0:
        req.state = "declined"
    elif t["yes"] == t["needed"]:  # every member still in said yes (or none left)
        req.state = "accepted"
        _set(db, w, req.user_id, "in", None)
    elif _now() > _aware(req.expires_at):
        req.state = "expired"
    else:
        return req.state
    req.decided_at = _now()
    db.flush()
    return req.state


def to_announce(db, wallet_id: Optional[int] = None) -> list:
    """Requests that ended but nobody was told yet: decides the open ones
    whose 14 days are up first. Withdrawn ones need no news (marked told)."""
    q = db.query(OurWalletJoinRequest).filter(OurWalletJoinRequest.state == "open",
                                             OurWalletJoinRequest.expires_at <= _now())
    if wallet_id is not None:
        q = q.filter(OurWalletJoinRequest.wallet_id == wallet_id)
    for r in q.all():
        evaluate(db, r)
    q = db.query(OurWalletJoinRequest).filter(OurWalletJoinRequest.state != "open",
                                             OurWalletJoinRequest.told_at.is_(None))
    if wallet_id is not None:
        q = q.filter(OurWalletJoinRequest.wallet_id == wallet_id)
    out = []
    for r in q.order_by(OurWalletJoinRequest.id).all():
        if r.state == "withdrawn":
            r.told_at = _now()
        else:
            out.append(r)
    db.flush()
    return out


def mark_told(db, req: OurWalletJoinRequest) -> None:
    req.told_at = _now()
    db.flush()


def _recheck_open_requests(db, w: OurWallet) -> None:
    """Someone left: a request they were the last 'yes' for may now pass."""
    for r in (db.query(OurWalletJoinRequest)
              .filter(OurWalletJoinRequest.wallet_id == w.id,
                      OurWalletJoinRequest.state == "open").all()):
        evaluate(db, r)


# ── entries ──────────────────────────────────────────────────────────────────

def add_entry(db, w: OurWallet, author: int, payload: str,
              tagged_user_id: Optional[int] = None, needs_ok: bool = False,
              corrects: Optional[int] = None) -> OurWalletEntry:
    if not is_in(db, w, author):
        raise WalletError("Only members who are in can post", 403)
    text = str(payload or "")
    if not text.strip():
        raise WalletError("Empty entry")
    if len(text) > MAX_PAYLOAD:
        raise WalletError("Entry is too large")
    # Always sealed: every Aluta with Our Wallet Diary seals (build 29+), so
    # the server never holds a readable amount or note.
    if not text.startswith(SEALED_PREFIX):
        raise WalletError("Entry must be sealed")
    if corrects is not None:
        old = db.get(OurWalletEntry, int(corrects))
        if old is None or old.wallet_id != w.id:
            raise WalletError("The entry to correct is not in this wallet")
        # Only who wrote it fixes it; anyone else says "I don't agree"
        # (a tagged member) or asks the author — never crosses it out.
        if old.author_id != author:
            raise WalletError("Only the person who added it can correct it", 403)
        if db.query(OurWalletEntry).filter(OurWalletEntry.corrects == old.id).first():
            raise WalletError("This entry was already corrected — correct the newer one")
    confirm = "none"
    if tagged_user_id is not None:
        tagged_user_id = int(tagged_user_id)
        if tagged_user_id != author and not is_in(db, w, tagged_user_id):
            raise WalletError("The tagged member is not in this wallet")
        # A debt put on someone else waits for their ✓.
        if needs_ok and tagged_user_id != author:
            confirm = "waiting"
    e = OurWalletEntry(
        wallet_id=w.id, author_id=author, payload=text,
        sealed=text.startswith(SEALED_PREFIX), corrects=corrects,
        tagged_user_id=tagged_user_id, confirm=confirm, created_at=_now())
    db.add(e)
    db.flush()
    return e


def entries(db, w: OurWallet, after: int = 0, limit: int = 500) -> list:
    return (db.query(OurWalletEntry)
            .filter(OurWalletEntry.wallet_id == w.id, OurWalletEntry.id > after)
            .order_by(OurWalletEntry.id).limit(max(1, min(limit, 1000))).all())


def confirm_entry(db, e: OurWalletEntry, uid: int, ok: bool) -> OurWalletEntry:
    if e.tagged_user_id != uid or e.confirm == "none":
        raise WalletError("Nothing for you to confirm", 403)
    e.confirm = "ok" if ok else "no"
    e.confirm_at = _now()
    db.flush()
    return e


def entry_dict(e: OurWalletEntry) -> dict:
    return {
        "id": e.id,
        "author_id": e.author_id,
        "payload": e.payload,
        "sealed": e.sealed,
        "corrects": e.corrects,
        "tagged_user_id": e.tagged_user_id,
        "confirm": e.confirm,
        "created_at": _aware(e.created_at).isoformat() if e.created_at else None,
    }


def request_dict(db, r: OurWalletJoinRequest) -> dict:
    t = tally(db, r)
    return {
        "id": r.id,
        "user_id": r.user_id,
        "state": r.state,
        "needed": t["needed"],
        "yes": t["yes"],
        "no": t["no"],
        "waiting_for": t["waiting_for"],
        "voters": t["voters"],
        "expires_at": _aware(r.expires_at).isoformat() if r.expires_at else None,
    }


# ── an account is deleted ────────────────────────────────────────────────────

def forget_user(db, uid: int) -> None:
    """Before an account is deleted: it leaves every wallet (open join
    requests are re-counted without it), two-person wallets it was in turn
    off, debts still waiting for its ✓ become "not agreed" (they can't be
    confirmed any more), and its own requests go. The group's entries stay —
    they're the group's record — with no author."""
    rows = db.query(OurWalletMember).filter(OurWalletMember.user_id == uid).all()
    wallets = {r.wallet_id for r in rows}
    for r in rows:
        r.status = "out"
        r.changed_at = _now()
    for w in db.query(OurWallet).filter(OurWallet.id.in_(wallets)).all() \
            if wallets else []:
        if w.kind == "space" and w.enabled:
            w.enabled = False
            w.updated_at = _now()
    for e in db.query(OurWalletEntry).filter(
            OurWalletEntry.tagged_user_id == uid,
            OurWalletEntry.confirm == "waiting").all():
        e.confirm = "no"
        e.confirm_at = _now()
    for r in db.query(OurWalletJoinRequest).filter(
            OurWalletJoinRequest.user_id == uid,
            OurWalletJoinRequest.state == "open").all():
        r.state = "withdrawn"
        r.decided_at = _now()
    db.flush()
    for w in db.query(OurWallet).filter(OurWallet.id.in_(wallets)).all() \
            if wallets else []:
        _recheck_open_requests(db, w)
    db.flush()
