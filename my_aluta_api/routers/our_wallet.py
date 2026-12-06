"""Our Wallet Diary endpoints. The rules live in our_wallet.py.

{kind}/{ref}: `group/<conversation id>` or `space/<my Space id>` (an Our
Space bond; both partners' Spaces share one wallet).

GET  /our-wallet/{kind}/{ref}                 state: on?, am I in, members, requests
POST /our-wallet/group/{cid}/enable           {on}         admins only
POST /our-wallet/group/{cid}/leave
POST /our-wallet/group/{cid}/members/{uid}/remove          admins only
POST /our-wallet/group/{cid}/request          ask to (re)join
POST /our-wallet/requests/{rid}/withdraw
POST /our-wallet/requests/{rid}/vote          {yes}        members who are in
GET  /our-wallet/{kind}/{ref}/entries?after=  entries (sealed as sent)
POST /our-wallet/{kind}/{ref}/entries         {payload, tagged_user_id?, needs_ok?, corrects?}
POST /our-wallet/entries/{eid}/confirm        {ok}         the tagged member

Every change tells the members who are in, by socket (`our_wallet` event)
and push. A push never carries amounts or notes — only who did what and
where to open: the app opens that group's (or Our Space's) wallet screen.
"""
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel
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


def _fail(e: ow.WalletError):
    raise HTTPException(status_code=e.status, detail=str(e))


# ── which wallet, and who is around it ───────────────────────────────────────

class _Place:
    """A wallet seen from the current user: the wallet, and for each person
    who is told about it, the ref their app opens it with."""

    def __init__(self, wallet: OurWallet, kind: str, open_ref: dict,
                 title: str = "", is_admin: bool = False,
                 group_members: Optional[list] = None,
                 space: Optional[RelationshipSpace] = None):
        self.space = space
        self.wallet = wallet
        self.kind = kind
        self.open_ref = open_ref       # uid -> ref string for that user's app
        self.title = title
        self.is_admin = is_admin
        self.group_members = group_members or []


def _group(db: Session, cid: int, me: int, create: bool = True) -> _Place:
    conv = cc.get_conversation(db, cid)
    if not conv or not conv.is_group or not cc.is_member(db, cid, me):
        raise HTTPException(status_code=404, detail="Group not found")
    w = ow.ensure(db, "group", str(cid)) if create else ow.find(db, "group", str(cid))
    members = cc.member_ids(db, cid)
    # As the other group pushes send it: a sealed name ("🔒s1.…") whole —
    # the phone opens it — a plain one cut to 80.
    title = conv.title or ""
    if not title.startswith("🔒s1."):
        title = title[:80]
    return _Place(w, "group", {u: str(cid) for u in members}, title,
                  cc.is_admin(db, cid, me), members)


def _space(db: Session, sid: int, me: int) -> _Place:
    from routers import spaces as sp  # local import: avoids an import cycle
    space = sp._owned_space_or_404(db, sid, me)
    pk, partner = sp._bond_pair_key(space, me)
    if pk is None:
        raise HTTPException(status_code=400,
                            detail="This space has no partner to share a wallet with")
    w = ow.open_bond(db, pk, me, partner)
    sib = sp._sibling_space(db, space, me)
    refs = {me: str(sid)}
    if sib is not None:
        refs[partner] = str(sib.id)
    return _Place(w, "space", refs, space=space)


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


def _place(db: Session, kind: str, ref: int, me: int) -> _Place:
    if kind == "group":
        return _group(db, ref, me)
    if kind == "space":
        return _space(db, ref, me)
    raise HTTPException(status_code=404, detail="Unknown wallet")


def _name(db: Session, uid: int) -> str:
    u = db.get(User, uid)
    return (u.username if u else None) or "Someone"


def _tell(db: Session, place: _Place, who: User, event: str, line: str,
          to: Optional[set] = None, extra: Optional[dict] = None) -> None:
    """Socket + push to the members who are in (or [to]), never [who]."""
    targets = set(to) if to is not None else ow.members_in(db, place.wallet)
    targets.discard(who.id)
    for uid in targets:
        ref = place.open_ref.get(uid)
        if ref is None:
            continue
        data = {
            "event": event,
            "kind": place.kind,
            "ref": ref,
            "wallet_id": place.wallet.id,
            "from_id": who.id,
            "from_username": who.username or "",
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
                "from_id": str(who.id),
                "from_name": who.username or "",
            }
            if place.kind == "group":
                push["conversation_id"] = ref
                push["group_title"] = place.title or "Your group"
            else:
                push["space_id"] = ref
            for k in ("entry_id", "request_id"):
                if extra and k in extra:
                    push[k] = str(extra[k])
            try:
                send_push_to_user(uid, push)
            except Exception:
                pass


def _state(db: Session, place: _Place, me: int) -> dict:
    w = place.wallet
    mine = ow.open_request(db, w, me) if w.kind == "group" else None
    rows = ow.member_rows(db, w)
    in_ids = {r.user_id for r in rows if r.status == "in"}
    out = {
        "kind": place.kind,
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
    if me in in_ids:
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
    return _state(db, place, me.id)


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
    if req.state in ("accepted", "declined"):
        who = _name(db, req.user_id)
        everyone = ow.members_in(db, place.wallet) | {req.user_id}
        line = (f"{who} joined {TITLE} — everyone said yes" if req.state == "accepted"
                else f"{who}'s request to join {TITLE} was declined")
        _tell(db, place, me, req.state, line, to=everyone,
              extra={"request_id": req.id})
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
