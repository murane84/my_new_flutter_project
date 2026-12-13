"""Our Wallet Diary endpoints. The rules live in our_wallet.py.

{kind}/{ref}: `group/<conversation id>`, `space/<my Space id>` (an Our
Space bond; both partners' Spaces share one wallet) or `pair/<friend id>`
(the wallet of two people from their chat: for a bonded pair it IS their
Our Space wallet; for two friends it is on only when both agree).

GET  /our-wallet/{kind}/{ref}                 state: on?, am I in, members, requests
POST /our-wallet/group/{cid}/enable           {on}         admins only
POST /our-wallet/group/{cid}/leave
POST /our-wallet/group/{cid}/members/{uid}/remove          admins only
POST /our-wallet/group/{cid}/request          ask to (re)join
POST /our-wallet/requests/{rid}/withdraw
POST /our-wallet/requests/{rid}/vote          {yes}        members who are in
GET  /our-wallet/{kind}/{ref}/entries?after=  entries (always sealed)
POST /our-wallet/{kind}/{ref}/entries         {payload, tagged_user_id?, needs_ok?, corrects?}
POST /our-wallet/entries/{eid}/confirm        {ok}         the tagged member
POST /our-wallet/pair/{fid}/propose           propose (or agree to theirs)
POST /our-wallet/pair/{fid}/answer            {yes}        their proposal
POST /our-wallet/pair/{fid}/withdraw          my proposal
POST /our-wallet/pair/{fid}/stop              either turns it off (not bonded)
POST /our-wallet/group/{cid}/invite-updates   invite the group's members on an
                                              older Aluta (also done on turning on)
POST /our-wallet/pair/{fid}/invite-update     their Aluta is too old: invite
                                              them to update, for this reason

Every change tells the members who are in, by socket (`our_wallet` event)
and push. How a join request ended (accepted, declined, or ran out of time
after 14 days) is told once to the requester and the members — when a vote
or someone leaving decides it, or by the hourly check (announce_due_once). A push never carries amounts or notes — only who did what and
where to open: the app opens that group's (or Our Space's) wallet screen.
"""
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel
import time
from sqlalchemy.orm import Session

import compat
import crud_conversations as cc
import our_wallet as ow
from auth import get_current_user
from database import get_db
from models import (AppInstall, OurWallet, OurWalletEntry,
                    OurWalletJoinRequest, RelationshipSpace, User)
from websocket_manager import safe_notify_user

try:
    from push import send_push_to_user
except Exception:  # pragma: no cover - push is optional
    send_push_to_user = None

router = APIRouter(prefix="/our-wallet", tags=["Our Wallet Diary"])

TITLE = "Our Wallet Diary"
# The first Aluta with it (compat.py 'our_wallet', build 29) — what an
# invitation to update asks for when no newer published build is known
# (a web Aluta, which updates itself on reload).
WALLET_VERSION = "1.0.28"


def _has_wallet(db: Session, uid: int) -> bool:
    """Does this person's Aluta have Our Wallet Diary (compat.py)? An older
    one would show our push as a blank "new message" and can't vote."""
    row = db.get(AppInstall, uid)
    return bool(compat.build_supports(row.build if row else None, "our_wallet"))


# Members on an older Aluta never stall a join vote.
ow.can_vote = _has_wallet


class EnableIn(BaseModel):
    on: bool = True


class VoteIn(BaseModel):
    yes: bool


class EntryIn(BaseModel):
    payload: str
    tagged_user_id: Optional[int] = None
    needs_ok: bool = False
    corrects: Optional[int] = None


class ConfirmIn(BaseModel):
    ok: bool = True


class AnswerIn(BaseModel):
    yes: bool


def _fail(e: ow.WalletError):
    raise HTTPException(status_code=e.status, detail=str(e))


# ── which wallet, and who is around it ───────────────────────────────────────

class _Place:
    """A wallet seen from the current user: the wallet, and for each person
    who is told about it, the ref their app opens it with."""

    def __init__(self, wallet: OurWallet, kind: str, open_ref: dict,
                 title: str = "", is_admin: bool = False,
                 group_members: Optional[list] = None,
                 space: Optional[RelationshipSpace] = None,
                 other: Optional[int] = None, bonded: bool = False):
        self.space = space
        self.other = other        # a pair: the friend
        self.bonded = bonded      # a pair: their Our Space bond is active
        self.wallet = wallet
        self.kind = kind
        self.open_ref = open_ref       # uid -> ref string for that user's app
        self.title = title
        self.is_admin = is_admin
        self.group_members = group_members or []


def _group(db: Session, cid: int, me: Optional[int], create: bool = True) -> _Place:
    """A group's wallet seen by [me] (a member). me=None: by the server
    itself (the hourly check), no membership needed."""
    conv = cc.get_conversation(db, cid)
    if not conv or not conv.is_group or (me is not None and not cc.is_member(db, cid, me)):
        raise HTTPException(status_code=404, detail="Group not found")
    w = ow.ensure(db, "group", str(cid)) if create else ow.find(db, "group", str(cid))
    members = cc.member_ids(db, cid)
    # As the other group pushes send it: a sealed name ("🔒s1.…") whole —
    # the phone opens it — a plain one cut to 80.
    title = conv.title or ""
    if not title.startswith("🔒s1."):
        title = title[:80]
    return _Place(w, "group", {u: str(cid) for u in members}, title,
                  me is not None and cc.is_admin(db, cid, me), members)


def _space(db: Session, sid: int, me: int) -> _Place:
    from routers import spaces as sp  # local import: avoids an import cycle
    space = sp._owned_space_or_404(db, sid, me)
    pk, partner = sp._bond_pair_key(space, me)
    if pk is None:
        raise HTTPException(status_code=400,
                            detail="This space has no partner to share a wallet with")
    # Only an accepted bond (and nobody blocked) turns it on for both — the
    # same wallet two friends would otherwise have to agree to in their chat.
    if sp._active_partner(db, space, me) is None:
        raise HTTPException(status_code=409,
                            detail="Our Wallet Diary starts once your bond is accepted")
    w = ow.open_bond(db, pk, me, partner)
    sib = sp._sibling_space(db, space, me)
    refs = {me: str(sid)}
    if sib is not None:
        refs[partner] = str(sib.id)
    return _Place(w, "space", refs, space=space, other=partner, bonded=True)


def _space_read_only(db: Session, me: User, space: RelationshipSpace) -> bool:
    """Like Our Diary and Our Playlist: a Space past the plan's limit is
    read-only until the plan is renewed (routers/spaces.py _lapse_guard)."""
    try:
        import billing
        cap = billing.limit(db, me, "spaces")
        if cap == billing.UNLIMITED:
            return False
        ids = [sid for (sid,) in (
            db.query(RelationshipSpace.id)
            .filter(RelationshipSpace.owner_id == me.id)
            .order_by(RelationshipSpace.is_primary.desc(),
                      RelationshipSpace.created_at, RelationshipSpace.id)
            .all())]
        return space.id in ids[cap:]
    except Exception:
        return False


def _writable(db: Session, place: _Place, me: User) -> None:
    if place.space is not None and _space_read_only(db, me, place.space):
        raise HTTPException(
            status_code=402,
            detail="This Our Space is read-only until your plan is renewed "
                   "— everything in it is safe.")


def _bond_space(db: Session, me: int, fid: int) -> Optional[RelationshipSpace]:
    """My Space of an ACTIVE bond with [fid], if we have one."""
    from models import SpaceMember
    from routers import spaces as sp
    mine = (db.query(RelationshipSpace)
            .join(SpaceMember, SpaceMember.space_id == RelationshipSpace.id)
            .filter(RelationshipSpace.owner_id == me).all())
    for s in mine:
        _pk, partner = sp._bond_pair_key(s, me)
        if partner == fid and sp._space_status(db, s, me) == "active":
            return s
    return None


def _pair(db: Session, fid: int, me: int) -> _Place:
    """The wallet I share with [fid] from our chat. Bonded: our Our Space
    wallet (always on). Otherwise on only when we both agree."""
    import bonding
    import crud
    if fid == me or db.get(User, fid) is None:
        raise HTTPException(status_code=404, detail="Not found")
    if crud.blocked_either(db, me, fid):
        raise HTTPException(status_code=403, detail="Not available")
    pk = bonding.pair_key(me, fid)
    space = _bond_space(db, me, fid)
    # Two friends need a chat; bonded partners share Our Space already.
    if space is None and cc.find_dm_conversation(db, me, fid) is None:
        raise HTTPException(status_code=404, detail="Start a chat first")
    w = ow.open_bond(db, pk, me, fid) if space is not None else ow.ensure(db, "space", pk)
    return _Place(w, "pair", {me: str(fid), fid: str(me)},
                  space=space, other=fid, bonded=space is not None)


def _place(db: Session, kind: str, ref: int, me: int) -> _Place:
    if kind == "group":
        return _group(db, ref, me)
    if kind == "space":
        return _space(db, ref, me)
    if kind == "pair":
        return _pair(db, ref, me)
    raise HTTPException(status_code=404, detail="Unknown wallet")


def _name(db: Session, uid: int) -> str:
    u = db.get(User, uid)
    return (u.username if u else None) or "Someone"


def _tell(db: Session, place: _Place, who: Optional[User], event: str, line: str,
          to: Optional[set] = None, extra: Optional[dict] = None) -> None:
    """Socket + push to the members who are in (or [to]), never [who].
    who=None: news from Aluta itself (a request that ran out of time)."""
    targets = set(to) if to is not None else ow.members_in(db, place.wallet)
    if who is not None:
        targets.discard(who.id)
    from_id = who.id if who is not None else 0
    from_name = (who.username or "") if who is not None else ""
    # My OTHER devices (phone + computer) with this wallet open reload too —
    # quietly: no toast line, no push (I did it).
    mine = place.open_ref.get(who.id) if who is not None else None
    if mine is not None:
        try:
            safe_notify_user(who.id, {"type": "our_wallet", "data": {
                "event": event, "kind": place.kind, "ref": mine,
                "wallet_id": place.wallet.id, "from_id": from_id,
                "from_username": from_name,
                **(extra or {}),
                "line": "",
            }})
        except Exception:
            pass
    for uid in targets:
        ref = place.open_ref.get(uid)
        if ref is None:
            continue
        data = {
            "event": event,
            "kind": place.kind,
            "ref": ref,
            "wallet_id": place.wallet.id,
            "from_id": from_id,
            "from_username": from_name,
            "line": line,
            **(extra or {}),
        }
        try:
            safe_notify_user(uid, {"type": "our_wallet", "data": data})
        except Exception:
            pass
        # Only to an Aluta that knows this push; the app shows it (and keeps
        # quiet for a muted group), so the line names no amounts.
        if send_push_to_user is not None and _has_wallet(db, uid):
            push = {
                "type": "our_wallet",
                "body": line,
                "wallet_kind": place.kind,
                "wallet_ref": ref,
                "wallet_event": event,
            }
            if who is not None:  # → the phone-book name on the phone
                push["from_id"] = str(from_id)
                push["from_name"] = from_name
            if place.kind == "group":
                push["conversation_id"] = ref
                push["group_title"] = place.title or "Your group"
            elif place.kind == "pair":
                push["friend_id"] = ref  # the chat it belongs to
            else:
                push["space_id"] = ref
            for k in ("entry_id", "request_id"):
                if extra and k in extra:
                    push[k] = str(extra[k])
            try:
                send_push_to_user(uid, push)
            except Exception:
                pass


def _announce(db: Session, place: _Place, by: Optional[User] = None) -> None:
    """Tell the requester and the members how each ended request went —
    once (told_at). Votes, leaving and the hourly check all come here."""
    for r in ow.to_announce(db, place.wallet.id):
        who = _name(db, r.user_id)
        members = ow.members_in(db, place.wallet) - {r.user_id}
        if r.state == "accepted":
            mine = f"You're in {TITLE} — everyone said yes"
            theirs = f"{who} joined {TITLE} — everyone said yes"
        elif r.state == "declined":
            mine = f"Your request to join {TITLE} was declined"
            theirs = f"{who}'s request to join {TITLE} was declined"
        else:  # expired
            mine = (f"Your request to join {TITLE} ran out of time — not everyone "
                    f"answered within {ow.REQUEST_DAYS} days. You can ask again.")
            theirs = (f"{who}'s request to join {TITLE} ran out of time — not "
                      f"everyone answered within {ow.REQUEST_DAYS} days")
        extra = {"request_id": r.id}
        # From the person whose action decided it; from Aluta when time did.
        sender = by if r.state != "expired" else None
        _tell(db, place, sender, r.state, mine, to={r.user_id}, extra=extra)
        _tell(db, place, sender, r.state, theirs, to=members, extra=extra)
        ow.mark_told(db, r)
    db.commit()


def announce_due_once() -> int:
    """Hourly (main.py): requests whose 14 days ran out, and any ended
    request nobody was told about, are announced. Returns how many."""
    from database import SessionLocal
    db = SessionLocal()
    n = 0
    try:
        ids = {r.wallet_id for r in ow.to_announce(db)}
        db.commit()
        for wid in ids:
            w = db.get(OurWallet, wid)
            if w is None or w.kind != "group":
                continue
            try:
                place = _group(db, int(w.ref), None)
            except HTTPException:
                continue  # the group is gone
            before = len(ow.to_announce(db, wid))
            _announce(db, place)
            n += before
        return n
    finally:
        db.close()


def _state(db: Session, place: _Place, me: int) -> dict:
    w = place.wallet
    mine = ow.open_request(db, w, me) if w.kind == "group" else None
    rows = ow.member_rows(db, w)
    in_ids = {r.user_id for r in rows if r.status == "in"}
    out = {
        "kind": place.kind,
        "wallet_id": w.id,
        "enabled": bool(w.enabled),
        "am_in": ow.is_in(db, w, me),
        "is_admin": place.is_admin,
        "members": [
            {"user_id": r.user_id, "username": _name(db, r.user_id), "status": r.status}
            for r in rows
            if place.kind == "space" or r.user_id in place.group_members
        ],
        # Group members with no row joined after it was turned on: out.
        "never_in": [u for u in place.group_members
                     if u not in {r.user_id for r in rows}],
        "my_request": ow.request_dict(db, mine) if mine else None,
        "requests": [],
        "last_entry_id": 0,
    }
    if ow.is_in(db, w, me) or place.is_admin:
        out["requests"] = [
            {**ow.request_dict(db, r), "username": _name(db, r.user_id)}
            for r in ow.open_requests(db, w)
        ]
    if place.kind == "group" and (ow.is_in(db, w, me) or place.is_admin):
        out["behind"] = _behind(db, place, me)
    if place.other is not None:
        # Their Aluta too old to show it → the screen offers "Invite to update".
        out["other"] = place.other
        out["other_username"] = _name(db, place.other)
        out["other_can_use"] = _has_wallet(db, place.other)
        if not out["other_can_use"]:
            out["invited"] = _invited(db, me, place.other)
    if place.kind == "pair":
        out["bonded"] = place.bonded
        out["proposal_by"] = ow.pair_proposal_by(db, w, me, place.other)
        # Before it's on, nobody is "in" — but the screen still says who.
        out["members"] = [
            {"user_id": u, "username": _name(db, u),
             "status": "in" if w.enabled and ow.is_in_row(db, w, u) else "out"}
            for u in (me, place.other)
        ]
    if me in in_ids and w.enabled:
        last = (db.query(OurWalletEntry.id)
                .filter(OurWalletEntry.wallet_id == w.id)
                .order_by(OurWalletEntry.id.desc()).first())
        out["last_entry_id"] = last[0] if last else 0
    return out


# ── endpoints ────────────────────────────────────────────────────────────────

@router.get("/{kind}/{ref}")
def get_state(kind: str, ref: int, db: Session = Depends(get_db),
              me: User = Depends(get_current_user)):
    place = _place(db, kind, ref, me.id)
    db.commit()
    return _state(db, place, me.id)


class RemindIn(BaseModel):
    user_ids: list[int] = []


# (wallet, member) → when they were last reminded: at most once in 12 hours.
_reminded: dict = {}


@router.post("/{kind}/{ref}/remind")
def remind(kind: str, ref: int, body: RemindIn, db: Session = Depends(get_db),
           me: User = Depends(get_current_user)):
    """A gentle nudge about this month's contribution to members who
    haven't added one yet (the app works that out from the entries it can
    read; the server never sees amounts). Only members who are in, at most
    once in 12 hours each."""
    place = _place(db, kind, ref, me.id)
    w = place.wallet
    if not w.enabled or not ow.is_in(db, w, me.id):
        raise HTTPException(status_code=403, detail="Only members can remind")
    members = ow.members_in(db, w)
    now = time.time()
    sent = []
    for uid in set(body.user_ids or []):
        if uid == me.id or uid not in members:
            continue
        key = (w.id, uid)
        if now - _reminded.get(key, 0) < 12 * 3600:
            continue
        _reminded[key] = now
        sent.append(uid)
    if sent:
        _tell(db, place, me, "remind",
              f"{me.username or 'A member'} reminds you about this month's "
              f"contribution to {TITLE}", to=set(sent))
    return {"reminded": len(sent)}


@router.post("/group/{cid}/enable")
def enable(cid: int, body: EnableIn, db: Session = Depends(get_db),
           me: User = Depends(get_current_user)):
    place = _group(db, cid, me.id)
    if not place.is_admin:
        raise HTTPException(status_code=403, detail="Only group admins can turn it on or off")
    try:
        ow.set_enabled(db, place.wallet, body.on, me.id, place.group_members)
    except ow.WalletError as e:
        _fail(e)
    db.commit()
    line = (f"{me.username or 'An admin'} turned on {TITLE}" if body.on
            else f"{me.username or 'An admin'} turned off {TITLE}")
    _tell(db, place, me, "enabled" if body.on else "disabled", line,
          to=set(place.group_members))
    # Members on an older Aluta would never know it exists: invite them all
    # to update, automatically (the screen then shows who and that it's done).
    invited = _invite_group(db, place, me) if body.on else 0
    return {**_state(db, place, me.id), "invited_now": invited}


@router.post("/group/{cid}/leave")
def leave(cid: int, db: Session = Depends(get_db),
          me: User = Depends(get_current_user)):
    place = _group(db, cid, me.id)
    try:
        ow.leave(db, place.wallet, me.id)
    except ow.WalletError as e:
        _fail(e)
    db.commit()
    _tell(db, place, me, "left", f"{me.username or 'A member'} left {TITLE}")
    _announce(db, place, me)  # a request they were the last answer for may have passed
    return _state(db, place, me.id)


@router.post("/group/{cid}/members/{uid}/remove")
def remove_member(cid: int, uid: int, db: Session = Depends(get_db),
                  me: User = Depends(get_current_user)):
    place = _group(db, cid, me.id)
    if not place.is_admin:
        raise HTTPException(status_code=403, detail="Only group admins can remove someone")
    try:
        ow.remove(db, place.wallet, me.id, uid)
    except ow.WalletError as e:
        _fail(e)
    db.commit()
    _tell(db, place, me, "removed", f"{_name(db, uid)} was taken out of {TITLE}",
          to=ow.members_in(db, place.wallet) | {uid})
    _announce(db, place, me)
    return _state(db, place, me.id)


@router.post("/group/{cid}/request")
def request_join(cid: int, db: Session = Depends(get_db),
                 me: User = Depends(get_current_user)):
    place = _group(db, cid, me.id)
    try:
        req = ow.request_join(db, place.wallet, me.id)
    except ow.WalletError as e:
        _fail(e)
    db.commit()
    if req.state == "open":
        who = me.username or "A member"
        voters = set(ow.tally(db, req)["voters"])
        _tell(db, place, me, "request",
              f"{who} asks to join {TITLE} — your yes is needed",
              to=voters, extra={"request_id": req.id})
        # Admins who aren't in see it too, but have no vote.
        admins = {u for u in place.group_members if cc.is_admin(db, cid, u)}
        _tell(db, place, me, "request", f"{who} asks to join {TITLE}",
              to=admins - voters, extra={"request_id": req.id})
    return _state(db, place, me.id)


def _request_place(db: Session, rid: int, me: int):
    req = db.get(OurWalletJoinRequest, rid)
    if req is None:
        raise HTTPException(status_code=404, detail="Request not found")
    w = db.get(OurWallet, req.wallet_id)
    if w is None or w.kind != "group":
        raise HTTPException(status_code=404, detail="Request not found")
    return req, _group(db, int(w.ref), me)


@router.post("/requests/{rid}/withdraw")
def withdraw(rid: int, db: Session = Depends(get_db),
             me: User = Depends(get_current_user)):
    req, place = _request_place(db, rid, me.id)
    try:
        ow.withdraw(db, req, me.id)
    except ow.WalletError as e:
        _fail(e)
    ow.mark_told(db, req)  # nothing to announce
    db.commit()
    return _state(db, place, me.id)


@router.post("/requests/{rid}/vote")
def vote(rid: int, body: VoteIn, db: Session = Depends(get_db),
         me: User = Depends(get_current_user)):
    req, place = _request_place(db, rid, me.id)
    try:
        ow.vote(db, req, me.id, body.yes)
    except ow.WalletError as e:
        _fail(e)
    db.commit()
    _announce(db, place, me)
    return _state(db, place, me.id)


@router.get("/{kind}/{ref}/entries")
def list_entries(kind: str, ref: int, after: int = 0, limit: int = 500,
                 db: Session = Depends(get_db),
                 me: User = Depends(get_current_user)):
    place = _place(db, kind, ref, me.id)
    db.commit()
    if not ow.is_in(db, place.wallet, me.id):
        raise HTTPException(status_code=403, detail="You are not in this wallet")
    return {"entries": [ow.entry_dict(e) for e in ow.entries(db, place.wallet, after, limit)]}


@router.post("/{kind}/{ref}/entries")
def add_entry(kind: str, ref: int, body: EntryIn, db: Session = Depends(get_db),
              me: User = Depends(get_current_user)):
    place = _place(db, kind, ref, me.id)
    _writable(db, place, me)
    try:
        e = ow.add_entry(db, place.wallet, me.id, body.payload,
                         tagged_user_id=body.tagged_user_id,
                         needs_ok=body.needs_ok, corrects=body.corrects)
    except ow.WalletError as err:
        _fail(err)
    db.commit()
    who = me.username or "Someone"
    everyone = ow.members_in(db, place.wallet)
    if e.confirm == "waiting":
        everyone.discard(e.tagged_user_id)  # they get the ✓ one below instead
    _tell(db, place, me, "entry",
          f"{who} corrected an entry" if e.corrects else f"{who} added an entry",
          to=everyone, extra={"entry_id": e.id})
    if e.confirm == "waiting":
        _tell(db, place, me, "confirm", f"{who} added an entry that needs your ✓",
              to={e.tagged_user_id}, extra={"entry_id": e.id})
    return ow.entry_dict(e)


def _place_of_wallet(db: Session, w: OurWallet, me: int) -> Optional[_Place]:
    """The wallet seen from [me], found from the wallet itself."""
    if w.kind == "group":
        return _group(db, int(w.ref), me)
    from models import SpaceMember
    from routers import spaces as sp
    mine = (db.query(RelationshipSpace)
            .join(SpaceMember, SpaceMember.space_id == RelationshipSpace.id)
            .filter(RelationshipSpace.owner_id == me).all())
    for s in mine:
        pk, _ = sp._bond_pair_key(s, me)
        if pk == w.ref:
            return _space(db, s.id, me)
    # Two friends' chat wallet: the other one is in the pair key.
    try:
        lo, hi = (int(x) for x in w.ref.split(":"))
    except ValueError:
        return None
    other = hi if lo == me else lo if hi == me else None
    if other is None:
        return None
    try:
        return _pair(db, other, me)
    except HTTPException:
        return None


@router.post("/entries/{eid}/confirm")
def confirm(eid: int, body: ConfirmIn, db: Session = Depends(get_db),
            me: User = Depends(get_current_user)):
    e = db.get(OurWalletEntry, eid)
    w = db.get(OurWallet, e.wallet_id) if e else None
    if e is None or w is None or not ow.is_in(db, w, me.id):
        raise HTTPException(status_code=404, detail="Entry not found")
    place = _place_of_wallet(db, w, me.id)
    if place is not None:
        _writable(db, place, me)
    try:
        ow.confirm_entry(db, e, me.id, body.ok)
    except ow.WalletError as err:
        _fail(err)
    db.commit()
    if place is not None and e.author_id:
        _tell(db, place, me, "confirmed",
              f"{me.username or 'A member'} {'confirmed' if body.ok else 'did not agree with'} an entry",
              to={e.author_id} if e.author_id else set(), extra={"entry_id": e.id})
    return ow.entry_dict(e)


# ── two friends in their chat ────────────────────────────────────────────

def _pair_unbonded(db: Session, fid: int, me: int) -> _Place:
    place = _pair(db, fid, me)
    if place.bonded:
        raise HTTPException(status_code=400,
                            detail="You share your Our Space wallet — it's always on")
    return place


def _update_target(db: Session, uid: int):
    """(version to invite them to, its what's-new line) for [uid]'s device;
    a web Aluta updates itself on reload, so it gets the invitation as is."""
    from routers.releases import newer_than
    inst = db.get(AppInstall, uid)
    if inst is not None and inst.version:
        rel = newer_than(inst.slot or "", inst.version)
        if rel:
            return str(rel["version"]), rel.get("note") or ""
    return WALLET_VERSION, ""


def _invited(db: Session, me: int, other: int) -> bool:
    from models import UpdateNudge
    ver, _ = _update_target(db, other)
    return db.query(UpdateNudge).filter(
        UpdateNudge.from_user_id == me, UpdateNudge.to_user_id == other,
        UpdateNudge.version == ver).first() is not None


def _send_update_invite(db: Session, me: User, to: int, line: str, note: str,
                        kind: str = "pair", ref: str = "") -> bool:
    """Invite [to] (whose Aluta can't show Our Wallet Diary) to update, with
    [line] (why) and [note] (what it is) — shown by their Aluta, however old,
    as its update card. One per version per pair: False if already sent.
    The caller commits."""
    from models import UpdateNudge
    ver, _ = _update_target(db, to)
    if _invited(db, me.id, to):
        return False
    db.add(UpdateNudge(from_user_id=me.id, to_user_id=to, version=ver))
    who = me.username or "Your friend"
    # [kind]/[ref]: which wallet, as the recipient's app opens it. An older
    # Aluta ignores them (it shows the update card); one that already has
    # Our Wallet Diary — a second, newer device — opens the wallet instead.
    data = {"from_id": me.id, "from_username": who, "version": ver,
            "note": note, "line": line, "reason": "our_wallet",
            "wallet_kind": kind, "wallet_ref": ref or str(me.id)}
    try:
        safe_notify_user(to, {"type": "update_nudge", "data": data})
    except Exception:
        pass
    if send_push_to_user is not None:
        try:
            send_push_to_user(to, {
                "type": "update_nudge", "title": f"{TITLE} 💰",
                "body": line, "note": note, "version": ver,
                "reason": "our_wallet", "wallet_kind": kind,
                "wallet_ref": ref or str(me.id),
                "from_id": str(me.id), "from_name": who,
            })
        except Exception:
            pass
    return True


def _invited_by_group(db: Session, place: _Place, to: int) -> bool:
    """Has anyone in this group invited [to] to update (this version)?
    One invitation per person is enough — not one from every member."""
    from models import UpdateNudge
    ver, _ = _update_target(db, to)
    return db.query(UpdateNudge).filter(
        UpdateNudge.to_user_id == to,
        UpdateNudge.from_user_id.in_(place.group_members),
        UpdateNudge.version == ver).first() is not None


def _behind(db: Session, place: _Place, me: int) -> list:
    """Group members whose Aluta can't show Our Wallet Diary yet (they'd
    never know it exists), and whether they've been invited to update.
    A group can hold 1024 people: two queries in all, not two per member."""
    from models import UpdateNudge
    others = [u for u in place.group_members if u != me]
    if not others:
        return []
    installs = {r.user_id: r for r in db.query(AppInstall)
                .filter(AppInstall.user_id.in_(others)).all()}
    behind = [u for u in others
              if not compat.build_supports(
                  installs[u].build if u in installs else None, "our_wallet")]
    if not behind:
        return []
    sent = {(n.to_user_id, n.version) for n in db.query(UpdateNudge)
            .filter(UpdateNudge.to_user_id.in_(behind),
                    UpdateNudge.from_user_id.in_(place.group_members)).all()}
    names = {u.id: u.username for u in db.query(User).filter(User.id.in_(behind)).all()}
    out = []
    for u in behind:
        inst = installs.get(u)
        ver = WALLET_VERSION
        if inst is not None and inst.version:
            from routers.releases import newer_than
            rel = newer_than(inst.slot or "", inst.version)
            if rel:
                ver = str(rel["version"])
        out.append({"user_id": u, "username": names.get(u) or "Someone",
                    "invited": (u, ver) in sent})
    return out


def _group_name_for_old_apps(place: _Place) -> str:
    # An older Aluta shows the line as it is: never a sealed name in it.
    t = place.title or ""
    return "your group" if not t or t.startswith("🔒") else t


def _invite_group(db: Session, place: _Place, me: User) -> int:
    """Invite every group member on an older Aluta (not yet invited by me
    to this version). Returns how many were invited now."""
    who = me.username or "A member"
    g = _group_name_for_old_apps(place)
    line = f"{who} turned on {TITLE} in {g} — update Ozily to see it"
    note = (f"{TITLE}: the group's shared money in one place — contributions, "
            "expenses, who paid, loans — locked so only its members can read it")
    n = 0
    for b in _behind(db, place, me.id):
        if not b["invited"] and _send_update_invite(
                db, me, b["user_id"], line, note,
                kind="group", ref=str(place.wallet.ref)):
            n += 1
    db.commit()
    return n


@router.post("/group/{cid}/invite-updates")
def group_invite_updates(cid: int, db: Session = Depends(get_db),
                         me: User = Depends(get_current_user)):
    """Invite the group's members on an older Aluta to update (any member
    who is in, or an admin). One per version per pair."""
    place = _group(db, cid, me.id)
    if not (ow.is_in(db, place.wallet, me.id) or place.is_admin):
        raise HTTPException(status_code=403, detail="Only members who are in can invite")
    n = _invite_group(db, place, me)
    return {**_state(db, place, me.id), "invited_now": n}


@router.post("/pair/{fid}/invite-update")
def pair_invite_update(fid: int, db: Session = Depends(get_db),
                       me: User = Depends(get_current_user)):
    """My friend's (or partner's) Aluta can't show Our Wallet Diary yet:
    invite them to update — for exactly this reason. Their Aluta, however
    old, shows it as its "come join me on the new Aluta" card: the line says
    why, the note says what Our Wallet Diary is. One per version per pair
    (the same record as Our Space's "bring them along"), and it counts as my
    proposal, so once they update it's waiting for their answer."""
    place = _pair(db, fid, me.id)
    if _has_wallet(db, fid):
        raise HTTPException(status_code=409,
                            detail="Their Ozily already has Our Wallet Diary")
    if _invited(db, me.id, fid):
        raise HTTPException(status_code=409,
                            detail="You've already invited them — it's waiting for them")
    who = me.username or "Your friend"
    line = (f"{who} invited you to {TITLE} — update Ozily to start it together"
            if not place.bonded else
            f"{who} wants to share {TITLE} with you — update Ozily to see it")
    note = (f"{TITLE}: keep shared money straight with {who} — contributions, "
            "expenses, who paid, loans — locked so only you two can read it")
    _send_update_invite(db, me, fid, line, note)
    if not place.bonded and not place.wallet.enabled:
        try:
            ow.pair_propose(db, place.wallet, me.id, fid)
        except ow.WalletError:
            pass  # (a recent "not now" still stands; the invite goes anyway)
    db.commit()
    return _state(db, place, me.id)


@router.post("/pair/{fid}/propose")
def pair_propose(fid: int, db: Session = Depends(get_db),
                 me: User = Depends(get_current_user)):
    place = _pair_unbonded(db, fid, me.id)
    # Their Aluta must be able to show it, or they could never agree.
    if not _has_wallet(db, fid):
        raise HTTPException(
            status_code=409,
            detail=f"{_name(db, fid)}'s Ozily needs updating first — use "
                   "\"Invite to update\"")
    try:
        on = ow.pair_propose(db, place.wallet, me.id, fid)
    except ow.WalletError as e:
        _fail(e)
    db.commit()
    who = me.username or "Your friend"
    if on:
        _tell(db, place, me, "enabled",
              f"{who} agreed — your {TITLE} together is on", to={fid})
    else:
        _tell(db, place, me, "proposal",
              f"{who} wants to start {TITLE} with you — it starts when you agree",
              to={fid})
    return _state(db, place, me.id)


@router.post("/pair/{fid}/answer")
def pair_answer(fid: int, body: AnswerIn, db: Session = Depends(get_db),
                me: User = Depends(get_current_user)):
    place = _pair_unbonded(db, fid, me.id)
    try:
        on = ow.pair_answer(db, place.wallet, me.id, fid, body.yes)
    except ow.WalletError as e:
        _fail(e)
    db.commit()
    who = me.username or "Your friend"
    _tell(db, place, me, "enabled" if on else "declined",
          f"{who} agreed — your {TITLE} together is on" if on
          else f"{who} said not now to {TITLE}", to={fid})
    return _state(db, place, me.id)


@router.post("/pair/{fid}/withdraw")
def pair_withdraw(fid: int, db: Session = Depends(get_db),
                  me: User = Depends(get_current_user)):
    place = _pair_unbonded(db, fid, me.id)
    try:
        ow.pair_withdraw(db, place.wallet, me.id, fid)
    except ow.WalletError as e:
        _fail(e)
    db.commit()
    # Quietly: their screen just stops showing the proposal.
    try:
        safe_notify_user(fid, {"type": "our_wallet", "data": {
            "event": "withdrawn", "kind": "pair", "ref": str(me.id),
            "wallet_id": place.wallet.id, "from_id": me.id,
            "from_username": me.username or "", "line": ""}})
    except Exception:
        pass
    return _state(db, place, me.id)


@router.post("/pair/{fid}/stop")
def pair_stop(fid: int, db: Session = Depends(get_db),
              me: User = Depends(get_current_user)):
    place = _pair_unbonded(db, fid, me.id)
    try:
        ow.pair_stop(db, place.wallet, me.id, fid)
    except ow.WalletError as e:
        _fail(e)
    db.commit()
    _tell(db, place, me, "disabled",
          f"{me.username or 'Your friend'} turned off your {TITLE} together "
          "— everything recorded is kept", to={fid})
    return _state(db, place, me.id)

