"""'Our Space' — a bond rendered as a place (the relationship profile).

A Space is a *deliberate pin*, not a chat thread and not auto-assigned. It opens
a relationship profile: the story of a connection through Aluta (stats, "your
song", pinned moments). Kept scarce on purpose — the free tier allows a single
Space; the Together plan unlocks several.

Efficiency note (standing mandate): nothing here runs in the background. Stats
are computed on demand when a Space is opened, and the "shared-listen" aggregates
("your song", "days in a song", streak) are returned best-effort — null/0 until a
real shared-listening surface (Listen-Together / Rooms) produces the events to
populate them. We deliberately do NOT stand up an always-on listen-logging
pipeline before a live surface needs it.
"""
from datetime import datetime, timezone, timedelta
from fastapi import (APIRouter, Depends, HTTPException, Request, status,
                     UploadFile, File, Form)
from sqlalchemy.orm import Session
from sqlalchemy import or_, and_
from typing import Optional
from pydantic import BaseModel

from database import get_db
from models import (
    User, RelationshipSpace, SpaceMember, PinnedMoment, MomentReaction,
    MomentComment,
    PlaylistTrack, BondRequest, DiaryEntry, DiaryReaction, DiaryComment,
    MediaAsset, DailyPrompt, DailyPromptAnswer, Dedication, LoveCapsule,
    SharedListenDay, CoupleStreak, CoupleUnlock,
)
import re
import uuid as _uuid
from datetime import date as _date
import crud
import schemas
import bonding
import space_quota
from auth import get_current_user
from websocket_manager import safe_notify_user
try:
    from push import send_push_to_user
except Exception:  # pragma: no cover - push optional
    send_push_to_user = None

# A lapse never deletes: Spaces beyond the plan's amount stay, but new
# keepsakes can't be added to them until the plan is renewed. Reacting,
# commenting and reading all keep working.
_LAPSE_BLOCK = re.compile(
    r"/spaces/(\d+)/(moments|playlist|dedications|capsules|diary|background)/?$")


def _lapse_guard(request: Request, db: Session = Depends(get_db)):
    # sync on purpose: its database work runs in the thread pool, never on
    # the event loop
    if request.method != "POST":
        return
    m = _LAPSE_BLOCK.search(request.url.path)
    if not m:
        return
    auth = request.headers.get("authorization") or ""
    if not auth.lower().startswith("bearer "):
        return
    try:
        from auth import _resolve_user_from_token
        user = _resolve_user_from_token(auth[7:].strip(), db)
    except HTTPException:
        return  # the route itself answers 401
    import billing
    ids = [sid for (sid,) in (
        db.query(RelationshipSpace.id)
        .filter(RelationshipSpace.owner_id == user.id)
        .order_by(RelationshipSpace.is_primary.desc(),
                  RelationshipSpace.created_at, RelationshipSpace.id)
        .all())]
    cap = billing.limit(db, user, "spaces")
    if cap != billing.UNLIMITED and int(m.group(1)) in ids[cap:]:
        raise HTTPException(
            status_code=status.HTTP_402_PAYMENT_REQUIRED,
            detail="This Our Space is read-only until your plan is renewed "
                   "— everything in it is safe.")


# 🔒 Our Space words may arrive sealed on the devices (e2ee_scope.py):
# "🔒s1.<scope>.<epoch>.<…>". Never cut a sealed value (it would no longer
# open) — refuse one that is far too long instead — and never put one in a
# notification line.
SEALED = "\U0001F512s1."


def _sealed(v) -> bool:
    return isinstance(v, str) and v.startswith(SEALED)


def _reaction_emoji(raw) -> str:
    """A reaction: an emoji (≤16), or — 🔒 sealed for the pair — the same
    emoji sealed the same way every time (its nonce comes from the key and
    the emoji), so a toggle and the counts still match while the server
    never learns which emoji it is."""
    e = (raw or "").strip()
    if _sealed(e):
        if len(e) > 16 * 6 + 200:
            raise HTTPException(status_code=400,
                                detail="A reaction needs an emoji")
        return e
    if not e or len(e) > 16:
        raise HTTPException(status_code=400, detail="A reaction needs an emoji")
    return e


def _fit(v, n: int):
    """Plain text: cut to n characters. Sealed: kept whole (≤ ~6× n)."""
    if v is None:
        return None
    if _sealed(v):
        if len(v) > n * 6 + 200:
            raise HTTPException(status_code=413, detail="Too long")
        return v
    return v[:n]


def _said(v) -> str:
    """Text fit for a notification line ("" when sealed)."""
    return "" if _sealed(v) else (v or "")


def _echo_to_my_devices(request: Request, db: Session = Depends(get_db)):
    """After any change I make in a space (a moment, the diary, the playlist,
    a comment, a reaction, the wallpaper…), my OTHER devices with Our Space
    open reload it at once — the partner already hears through each route's
    own note. A quiet signal only: no toast, no push, nothing of the space
    in it. The install that made the change is named, so it skips it."""
    yield
    # Reached only when the change went through (an error skips this).
    if request.method in ("GET", "HEAD", "OPTIONS"):
        return
    # Taps that store nothing (a heartbeat, a nudge) aren't changes to show.
    if request.url.path.rstrip("/").endswith(("/heartbeat", "/nudge",
                                              "/update-nudge")):
        return
    try:
        auth = request.headers.get("authorization") or ""
        if not auth.lower().startswith("bearer "):
            return
        from jose import jwt
        from config import SECRET_KEY, ALGORITHM
        email = jwt.decode(auth[7:].strip(), SECRET_KEY,
                           algorithms=[ALGORITHM]).get("sub")
        if not isinstance(email, str):
            return
        row = db.query(User.id).filter(User.email == email).first()
        if row is None:
            return
        sid = request.path_params.get("space_id")
        ev = {"type": "space_sync",
              "space_id": int(sid) if sid and str(sid).isdigit() else None}
        raw = (request.headers.get("x-aluta-install") or "").strip()
        if re.match(r"^[A-Za-z0-9_-]{16,64}$", raw):
            ev["from_install"] = raw
        safe_notify_user(int(row[0]), ev)
    except Exception:
        pass


router = APIRouter(prefix="/spaces", tags=["Our Space"],
                   dependencies=[Depends(_lapse_guard),
                                 Depends(_echo_to_my_devices)])


class _LoveCapsuleBody(BaseModel):
    # A love capsule: a song + message locked until unlock_at.
    track_title: Optional[str] = None
    track_artist: Optional[str] = None
    track_ref: Optional[str] = None
    message: Optional[str] = None
    media_url: Optional[str] = None
    unlock_at: str  # ISO-8601, must be in the future
    mode: Optional[str] = "message"  # 'message' | 'sync_listen'


class _ReactBody(BaseModel):
    emoji: Optional[str] = None


class _TrackBody(BaseModel):
    title: str
    artist: Optional[str] = None
    ref: Optional[str] = None
    memo: Optional[str] = None
    source: Optional[str] = None
    audio_url: Optional[str] = None
    audio_url_key: Optional[str] = None  # 🔒 its address-with-key, sealed


class _MemoBody(BaseModel):
    memo: Optional[str] = None


class _DiaryBody(BaseModel):
    # A shared diary entry. `kind`: 'memory' (past) | 'plan' (future).
    kind: Optional[str] = "memory"
    title: Optional[str] = None
    body: str
    # 'YYYY-MM-DD' for a plan; ignored for a memory.
    plan_date: Optional[str] = None
    pinned: Optional[bool] = False
    # The author's chosen typeface for this memory (client font key).
    font: Optional[str] = None
    # When the entry is grown from a kept Pinned Moment: its id (navigate back)
    # and a durable thumbnail ref (the moment's media) to show atop the page.
    source_moment_id: Optional[int] = None
    source_thumb: Optional[str] = None


class _DiaryEditBody(BaseModel):
    # All optional — only provided fields change. `plan_date` may be cleared by
    # sending an empty string.
    kind: Optional[str] = None
    title: Optional[str] = None
    body: Optional[str] = None
    plan_date: Optional[str] = None
    pinned: Optional[bool] = None
    font: Optional[str] = None


class _DiaryReactBody(BaseModel):
    emoji: str


class _DiaryCommentBody(BaseModel):
    body: str

# Free tier: one pinned Space. Raised for the Together plan (checked per-user).
# Scarcity is the point (spec §2.1). Free keeps a single hero Space; the Together
# plan unlocks a small, deliberate set. Caps are read per-plan in create_space.
FREE_SPACE_CAP = 1
TOGETHER_SPACE_CAP = 8
# "file": a PDF (e.g. a bank / mobile-money receipt) shared into Our Space;
# its caption carries the file's name when no words came with it, so an
# older app shows it as a note.
_VALID_MOMENT_KINDS = {"dedication", "voice", "photo", "song", "note", "video", "gif", "listen", "heart", "file"}


# ── serialization ────────────────────────────────────────────────────────────
def _member_dicts(db: Session, space: RelationshipSpace) -> list:
    out = []
    for m in space.members:
        u = m.user or db.query(User).filter(User.id == m.user_id).first()
        if not u:
            continue
        out.append({
            "id": u.id,
            "username": u.username,
            "avatar_url": u.avatar_url,
            "is_online": crud.looks_online(u),
            # So each phone shows ITS saved name for the partner.
            "phone": u.phone,
        })
    return out


def _space_brief(db: Session, space: RelationshipSpace,
                 current_user_id: Optional[int] = None,
                 include_stats: bool = False) -> dict:
    """The light shape used in the list / hero card.

    When [include_stats] is set (the spaces LIST), it also carries the bond's
    stats + the playlist/diary counts, so opening the Space page paints fully on
    the first frame — the badges and streak don't have to wait on a second
    round-trip (which was visibly laggy on the slower web fetch). `_space_full`
    leaves it off and computes its own stats."""
    data = {
        "id": space.id,
        "owner_id": space.owner_id,
        "name": space.name,
        "theme": space.theme,
        "background_url": space.background_url,
        "background_url_key": getattr(space, "background_key", None),
        "background_style": getattr(space, "background_style", None),
        "is_primary": bool(space.is_primary),
        "plan_tier": space.plan_tier,
        "close_since": space.created_at.isoformat() if space.created_at else None,
        "members": _member_dicts(db, space),
        "moment_count": len(space.moments),
    }
    if current_user_id is not None:
        data["status"] = _space_status(db, space, current_user_id)
        # Bond-scoped moment count (both partners' mirror Spaces), so the badge
        # matches the full page's moments list instead of shifting after load.
        try:
            bond_ids = _bond_space_ids(db, space, current_user_id)
            data["moment_count"] = (
                db.query(PinnedMoment)
                .filter(PinnedMoment.space_id.in_(bond_ids)).count()
            )
        except Exception:
            pass
        # Cheap per-bond counts for the tile badges (0 for a non-pair Space).
        pk, partner = _bond_pair_key(space, current_user_id)
        if pk is not None:
            data["playlist_count"] = (
                db.query(PlaylistTrack)
                .filter(PlaylistTrack.pair_key == pk).count()
            )
            data["diary_count"] = (
                db.query(DiaryEntry)
                .filter(DiaryEntry.pair_key == pk).count()
            )
        else:
            data["playlist_count"] = 0
            data["diary_count"] = 0
        if include_stats and partner is not None:
            close_since_date = (
                space.created_at.date() if space.created_at else None)
            st = bonding.bond_stats(
                db, current_user_id, partner, close_since_date)
            data["stats"] = {"close_since": data["close_since"], **st}
            # Dedications from my partner I haven't opened yet — the chat
            # header says "💝 left you a song" while one waits.
            try:
                data["dedication_unopened"] = sum(
                    1 for x in _dedications_for(db, space, current_user_id)
                    if not x["mine"] and not x["opened"])
            except Exception:
                data["dedication_unopened"] = 0
    return data


def _partner_id(space: RelationshipSpace, current_user_id: int) -> Optional[int]:
    """The other person in a 1:1 bond, or None if it isn't a clean pair."""
    others = [m.user_id for m in space.members if m.user_id != current_user_id]
    return others[0] if len(others) == 1 else None


def _sibling_space(db: Session, space: RelationshipSpace,
                   current_user_id: int) -> Optional[RelationshipSpace]:
    """The partner's mirror of this 1:1 bond — a Space the OTHER person pinned
    that also contains me. Because a Space is owner-scoped, each partner pins
    their own; unifying the two lets both see ONE shared moments timeline."""
    partner = _partner_id(space, current_user_id)
    if partner is None:
        return None
    candidates = (
        db.query(RelationshipSpace)
        .join(SpaceMember, SpaceMember.space_id == RelationshipSpace.id)
        .filter(RelationshipSpace.owner_id == partner,
                SpaceMember.user_id == current_user_id)
        .all()
    )
    for c in candidates:
        if {m.user_id for m in c.members} == {partner, current_user_id}:
            return c
    return None


def _bond_space_ids(db: Session, space: RelationshipSpace,
                    current_user_id: int) -> list:
    """Both mirror Spaces of this bond (mine + the partner's), so moments and
    reactions are shared across the pair."""
    ids = {space.id}
    sib = _sibling_space(db, space, current_user_id)
    if sib is not None:
        ids.add(sib.id)
    return list(ids)


# ── bond handshake (request → approve → both Spaces created) ──────────────────
def _pair_pending_or_accepted(db: Session, a: int, b: int):
    """Any pending/accepted BondRequest between a and b (either direction)."""
    return (
        db.query(BondRequest)
        .filter(
            BondRequest.status.in_(("pending", "accepted")),
            or_(
                and_(BondRequest.from_user_id == a, BondRequest.to_user_id == b),
                and_(BondRequest.from_user_id == b, BondRequest.to_user_id == a),
            ),
        )
        .first()
    )


def _space_status(db: Session, space: RelationshipSpace,
                  current_user_id: int) -> str:
    """A bond is 'active' when both partners hold a Space for it (mutual) or an
    accepted request exists; 'pending_partner' when only I've pinned and the
    friend hasn't joined yet. Group Spaces are always 'active'. Status is DERIVED
    (no column on RelationshipSpace), so legacy one-sided pins convert for free."""
    partner = _partner_id(space, current_user_id)
    if partner is None:
        return "active"
    if _sibling_space(db, space, current_user_id) is not None:
        return "active"
    # Accepting creates BOTH partners' Spaces, so an accepted bond with no
    # mirror means they've since un-pinned it: not a live bond any more —
    # nothing I do here should keep buzzing them (and my app shows it).
    acc = (
        db.query(BondRequest)
        .filter(
            BondRequest.status == "accepted",
            or_(
                and_(BondRequest.from_user_id == current_user_id,
                     BondRequest.to_user_id == partner),
                and_(BondRequest.from_user_id == partner,
                     BondRequest.to_user_id == current_user_id),
            ),
        )
        .first()
    )
    return "partner_left" if acc is not None else "pending_partner"


def _active_partner(db: Session, space: RelationshipSpace,
                    current_user_id: int) -> Optional[int]:
    """The partner to NOTIFY — only once the bond is accepted. A Space I've
    pinned for someone who hasn't said yes stays mine alone: nothing I add
    to it buzzes them ("pinned a moment for you", heartbeats, nudges…)
    until they accept. Data paths keep using _partner_id."""
    partner = _partner_id(space, current_user_id)
    if partner is None:
        return None
    # A block (either way) silences the bond too.
    if crud.blocked_either(db, current_user_id, partner):
        return None
    return partner if _space_status(db, space, current_user_id) == "active" \
        else None


def _space_owned_with(db: Session, owner_id: int, partner_id: int):
    """The Space `owner_id` pinned whose member set is exactly {owner, partner}."""
    candidates = (
        db.query(RelationshipSpace)
        .join(SpaceMember, SpaceMember.space_id == RelationshipSpace.id)
        .filter(RelationshipSpace.owner_id == owner_id,
                SpaceMember.user_id == partner_id)
        .all()
    )
    for c in candidates:
        if {m.user_id for m in c.members} == {owner_id, partner_id}:
            return c
    return None


def _space_limit_detail(db: Session, user: User, accepting: bool = False) -> str:
    import billing
    cap = billing.limit(db, user, "spaces")
    hint = billing.upgrade_hint(db, user)
    head = (f"Your plan keeps {cap} Our Spaces"
            + (" — unpin one to accept this bond" if accepting else "") + ".")
    return f"{head} {hint}".strip()


def _has_space_room(db: Session, user: User) -> bool:
    count = (
        db.query(RelationshipSpace)
        .filter(RelationshipSpace.owner_id == user.id)
        .count()
    )
    import billing
    cap = billing.limit(db, user, "spaces")
    return cap == billing.UNLIMITED or count < cap


def _create_bond_space(db: Session, owner_id: int, partner_id: int,
                       name: Optional[str] = None) -> RelationshipSpace:
    """Create one owner-scoped mirror Space for a bond (default theme; the owner
    edits their own colour later). First Space becomes that owner's hero."""
    owner = db.query(User).filter(User.id == owner_id).first()
    existing = (
        db.query(RelationshipSpace)
        .filter(RelationshipSpace.owner_id == owner_id)
        .count()
    )
    space = RelationshipSpace(
        owner_id=owner_id,
        name=(name or None),
        theme=None,
        is_primary=(existing == 0),
        plan_tier=current_user_plan(owner) if owner else "free",
    )
    db.add(space)
    db.flush()
    db.add(SpaceMember(space_id=space.id, user_id=owner_id))
    db.add(SpaceMember(space_id=space.id, user_id=partner_id))
    db.commit()
    db.refresh(space)
    return space


def _user_brief(db: Session, uid: int) -> Optional[dict]:
    u = db.query(User).filter(User.id == uid).first()
    if not u:
        return None
    # phone: so the partner's phone can show its saved name for them.
    return {"id": u.id, "username": u.username, "avatar_url": u.avatar_url,
            "phone": u.phone}


def _request_dict(db: Session, req: BondRequest) -> dict:
    return {
        "id": req.id,
        "from_user_id": req.from_user_id,
        "to_user_id": req.to_user_id,
        "status": req.status,
        "name": req.name,
        "from_user": _user_brief(db, req.from_user_id),
        "to_user": _user_brief(db, req.to_user_id),
        "created_at": req.created_at.isoformat() if req.created_at else None,
    }


def _push(uid: int, title: str, body: str, kind: str,
          actor_id: int | None = None, actor_name: str | None = None) -> None:
    if send_push_to_user is None:
        return
    data = {"type": kind, "title": title, "body": body}
    if actor_id is not None:
        # Who did it → the phone shows its phone-book name for them (it swaps
        # [actor_name] in the body for the name saved in its contacts).
        data["from_id"] = str(actor_id)
        if actor_name:
            data["from_name"] = actor_name
    try:
        send_push_to_user(uid, data)
    except Exception:
        pass


def _notify_bond_request(db: Session, req: BondRequest, from_user: User) -> None:
    who = from_user.username or "Someone"
    line = f"{who} wants to pin a bond with you 💞"
    try:
        safe_notify_user(req.to_user_id, {
            "type": "bond_request",
            "data": {
                "request_id": req.id,
                "from_id": from_user.id,
                "from_username": who,
                "line": line,
            },
        })
    except Exception:
        pass
    _push(req.to_user_id, "Our Space 💞", line, "bond_request",
          actor_id=from_user.id, actor_name=who)


def _notify_bond_accepted(db: Session, req: BondRequest, accepter: User) -> None:
    who = accepter.username or "Someone"
    line = f"{who} accepted — your Space is live 🎉"
    try:
        safe_notify_user(req.from_user_id, {
            "type": "bond_request_accepted",
            "data": {
                "request_id": req.id,
                "from_id": accepter.id,
                "from_username": who,
                "line": line,
            },
        })
    except Exception:
        pass
    _push(req.from_user_id, "Our Space 🎉", line, "bond_request_accepted",
          actor_id=accepter.id, actor_name=who)


def _notify_bond_resolved(req: BondRequest, kind: str, target_id: int) -> None:
    """A soft, socket-only nudge so a stale request clears on the other side
    (a decline or a withdrawal). No push — a 'no' shouldn't buzz a phone."""
    try:
        safe_notify_user(target_id, {
            "type": kind,
            "data": {"request_id": req.id},
        })
    except Exception:
        pass


def _maybe_backfill_bond_request(db: Session, space: RelationshipSpace,
                                 current_user: User) -> None:
    """Convert a legacy one-sided pin into the handshake model: if I hold a 1:1
    Space with no partner mirror and no request has ever passed between us, send
    the partner a pending request so they can join. Runs once per bond."""
    partner = _partner_id(space, current_user.id)
    if partner is None:
        return
    if _sibling_space(db, space, current_user.id) is not None:
        return
    # Same rule as a fresh request: only to a mutual friend, never across a
    # block (are_mutual covers both).
    if not crud.are_mutual(db, current_user.id, partner):
        return
    already = (
        db.query(BondRequest)
        .filter(
            or_(
                and_(BondRequest.from_user_id == current_user.id,
                     BondRequest.to_user_id == partner),
                and_(BondRequest.from_user_id == partner,
                     BondRequest.to_user_id == current_user.id),
            ),
        )
        .first()
    )
    if already is not None:
        return
    req = BondRequest(
        from_user_id=current_user.id,
        to_user_id=partner,
        name=space.name,
        status="pending",
    )
    db.add(req)
    db.commit()
    db.refresh(req)
    _notify_bond_request(db, req, current_user)


def _by_parent(db: Session, model, column, ids: list) -> dict:
    """Every [model] row under [ids], read together, oldest first:
    {parent id: [rows]}."""
    out: dict = {i: [] for i in ids}
    if ids:
        for r in (db.query(model).filter(column.in_(ids))
                  .order_by(model.id.asc()).all()):
            out[getattr(r, column.key)].append(r)
    return out


def _moment_dicts(db: Session, rows: list, current_user_id: int) -> list:
    ids = [m.id for m in rows]
    reacts = _by_parent(db, MomentReaction, MomentReaction.moment_id, ids)
    comments = _by_parent(db, MomentComment, MomentComment.moment_id, ids)
    return [_moment_dict(db, m, current_user_id, reacts[m.id], comments[m.id])
            for m in rows]


def _moment_dict(db: Session, m: PinnedMoment, current_user_id: int,
                 reacts: Optional[list] = None,
                 comments: Optional[list] = None) -> dict:
    author = m.author or (
        db.query(User).filter(User.id == m.author_id).first() if m.author_id else None
    )
    if reacts is None:
        reacts = db.query(MomentReaction).filter(
            MomentReaction.moment_id == m.id).order_by(
            MomentReaction.id.asc()).all()
    counts: dict = {}
    mine: list = []
    for r in reacts:
        if not r.emoji:
            continue
        counts[r.emoji] = counts.get(r.emoji, 0) + 1
        if r.user_id == current_user_id and r.emoji not in mine:
            mine.append(r.emoji)
    if comments is None:
        comments = (
            db.query(MomentComment)
            .filter(MomentComment.moment_id == m.id)
            .order_by(MomentComment.id.asc())
            .all()
        )
    return {
        "id": m.id,
        "kind": m.kind,
        "ref": m.ref,
        "ref_key": getattr(m, "ref_key", None),
        "caption": m.caption,
        "author_id": m.author_id,
        "author": {
            "id": author.id,
            "username": author.username,
            "avatar_url": author.avatar_url,
        } if author else None,
        "created_at": m.created_at.isoformat() if m.created_at else None,
        # Slack-style multi-emoji reactions (like Our Diary): [{emoji, count}]
        # plus the caller's own emojis, for highlight/toggle.
        "reactions": [{"emoji": k, "count": v} for k, v in counts.items()],
        "my_reactions": mine,
        "comment_count": len(comments),
        "comments": [_comment_dict(db, c, current_user_id) for c in comments],
        "mine": m.author_id == current_user_id,
    }


def _notify_partner_moment(db: Session, space: RelationshipSpace,
                           current_user: User, moment: PinnedMoment) -> None:
    """Tell the partner a new moment landed — the little loop that makes people
    keep sending. Best-effort over the home socket + a push."""
    partner = _active_partner(db, space, current_user.id)
    if not partner:
        return
    who = current_user.username or "Someone"
    line = (f"{who} dedicated a song to you 💛"
            if moment.kind in ("dedication", "song")
            else f"{who} pinned a moment for you")
    try:
        safe_notify_user(partner, {
            "type": "space_moment",
            "data": {
                "space_id": space.id,
                "moment_id": moment.id,
                "from_id": current_user.id,
                "from_username": who,
                "kind": moment.kind,
                "caption": moment.caption,
                "ref": moment.ref,
                "ref_key": getattr(moment, "ref_key", None),
                "line": line,
            },
        })
    except Exception:
        pass
    if send_push_to_user is not None:
        try:
            # What it IS, so the phone can say it well (and show the photo):
            # never a heart's words.
            song = ""
            photo = ""
            if moment.kind in ("dedication", "song"):
                try:
                    import json as _json
                    d = _json.loads(moment.ref or "{}")
                    song = str(d.get("title") or "") if isinstance(d, dict) else ""
                except Exception:
                    song = ""
            elif moment.kind == "photo" and not getattr(moment, "ref_key", None):
                # (a sealed photo can't be fetched for a picture banner)
                photo = str(moment.ref or "")
            send_push_to_user(partner, {
                "type": "space_moment",
                "title": "Our Space 💛",
                "body": line,
                "from_id": str(current_user.id),  # → phone-book name on the phone
                "from_name": who,
                "space_id": str(space.id),
                "moment_id": str(moment.id),
                "kind": moment.kind,
                "caption": _said(moment.caption)[:140],
                "song": song[:120],
                "photo": photo[:300],
            })
        except Exception:
            pass


def _bond_pair_key(space: RelationshipSpace, current_user_id: int):
    """(pair_key, partner_id) for a clean 1:1 bond, else (None, None). The
    pair_key ('loId:hiId') is what the shared crate + streak series are keyed by,
    so both partners land on one list regardless of who owns which Space."""
    partner = _partner_id(space, current_user_id)
    if partner is None:
        return None, None
    return bonding.pair_key(current_user_id, partner), partner


def _track_dict(db: Session, t: PlaylistTrack, current_user_id: int) -> dict:
    # (db.get: someone already read in this request isn't read again)
    adder = db.get(User, t.added_by) if t.added_by else None
    return {
        "id": t.id,
        "title": t.title,
        "artist": t.artist,
        "ref": t.ref,
        "audio_url": t.audio_url,
        "audio_url_key": getattr(t, "audio_url_key", None),
        "added_by": t.added_by,
        "added_by_username": adder.username if adder else None,
        "mine": t.added_by == current_user_id,
        "source": (t.source or "manual"),
        "memo": t.memo,
        "created_at": t.created_at.isoformat() if t.created_at else None,
    }


def _playlist_for(db: Session, space: RelationshipSpace,
                  current_user_id: int) -> list:
    pk, _partner = _bond_pair_key(space, current_user_id)
    if pk is None:
        return []
    rows = (
        db.query(PlaylistTrack)
        .filter(PlaylistTrack.pair_key == pk)
        .order_by(PlaylistTrack.id.desc())
        .all()
    )
    return [_track_dict(db, t, current_user_id) for t in rows]


def _notify_partner_playlist(db: Session, space: RelationshipSpace,
                             current_user: User, track: PlaylistTrack) -> None:
    """Tell the partner a song just landed in the shared crate — the little pull
    that says 'come add to this with me'. Best-effort socket + push."""
    partner = _active_partner(db, space, current_user.id)
    if not partner:
        return
    who = current_user.username or "Someone"
    line = f"{who} added '{track.title}' to your playlist 🎶"
    try:
        safe_notify_user(partner, {
            "type": "space_playlist_add",
            "data": {
                "space_id": space.id,
                "track_id": track.id,
                "from_id": current_user.id,
                "from_username": who,
                "title": track.title,
                "artist": track.artist,
                "audio_url": track.audio_url,
                "memo": track.memo,
                "source": track.source,
                "line": line,
            },
        })
    except Exception:
        pass
    if send_push_to_user is not None:
        try:
            send_push_to_user(partner, {
                "type": "space_playlist_add",
                "title": "Our Playlist 🎶",
                "body": line,
                "from_id": str(current_user.id),  # → phone-book name on the phone
                "from_name": current_user.username or "",
            })
        except Exception:
            pass


def _notify_partner_playlist_remove(db: Session, space: RelationshipSpace,
                                    current_user: User, track_id: int,
                                    title: str) -> None:
    """Tell the partner a track left the shared crate so their open playlist
    refreshes — the list stays in sync for both. Socket only (no push; a
    removal is quiet). Best-effort."""
    partner = _active_partner(db, space, current_user.id)
    if not partner:
        return
    try:
        safe_notify_user(partner, {
            "type": "space_playlist_remove",
            "data": {
                "space_id": space.id,
                "track_id": track_id,
                "from_id": current_user.id,
                "title": title,
            },
        })
    except Exception:
        pass


_VALID_DIARY_KINDS = {"memory", "plan"}


def _parse_plan_date(raw):
    """Parse 'YYYY-MM-DD' → date (best-effort). Empty/None/garbage → None, so a
    plan without a set day, or a cleared one, is simply undated."""
    if not raw:
        return None
    try:
        return _date.fromisoformat(str(raw)[:10])
    except Exception:
        return None


def _comment_dict(db: Session, c: DiaryComment, current_user_id: int) -> dict:
    author = c.author or (
        db.query(User).filter(User.id == c.author_id).first()
        if c.author_id else None
    )
    return {
        "id": c.id,
        "body": c.body,
        "author_id": c.author_id,
        "author": {
            "id": author.id,
            "username": author.username,
            "avatar_url": author.avatar_url,
        } if author else None,
        "mine": c.author_id == current_user_id,
        "created_at": c.created_at.isoformat() if c.created_at else None,
    }


def _diary_dict(db: Session, e: DiaryEntry, current_user_id: int,
                reacts: Optional[list] = None,
                comments: Optional[list] = None) -> dict:
    author = e.author or (
        db.query(User).filter(User.id == e.author_id).first()
        if e.author_id else None
    )
    if reacts is None:
        reacts = (
            db.query(DiaryReaction)
            .filter(DiaryReaction.entry_id == e.id)
            .order_by(DiaryReaction.id.asc())
            .all()
        )
    # Per-emoji counts + which emojis THIS user has added (for highlight/toggle).
    counts: dict = {}
    mine: list = []
    for r in reacts:
        counts[r.emoji] = counts.get(r.emoji, 0) + 1
        if r.user_id == current_user_id and r.emoji not in mine:
            mine.append(r.emoji)
    if comments is None:
        comments = (
            db.query(DiaryComment)
            .filter(DiaryComment.entry_id == e.id)
            .order_by(DiaryComment.id.asc())
            .all()
        )
    return {
        "id": e.id,
        "kind": e.kind,
        "title": e.title,
        "body": e.body,
        "plan_date": e.plan_date.isoformat() if e.plan_date else None,
        "pinned": bool(e.pinned),
        "font": e.font,
        "source_moment_id": e.source_moment_id,
        "source_thumb": e.source_thumb,
        "author_id": e.author_id,
        "author": {
            "id": author.id,
            "username": author.username,
            "avatar_url": author.avatar_url,
        } if author else None,
        "mine": e.author_id == current_user_id,
        "created_at": e.created_at.isoformat() if e.created_at else None,
        "updated_at": e.updated_at.isoformat() if e.updated_at else None,
        # Reactions: a list of {emoji, count}, plus the caller's own emojis.
        "reactions": [{"emoji": k, "count": v} for k, v in counts.items()],
        "my_reactions": mine,
        "comment_count": len(comments),
        "comments": [_comment_dict(db, c, current_user_id) for c in comments],
    }


def _diary_for(db: Session, space: RelationshipSpace,
               current_user_id: int) -> list:
    """The shared diary for this bond (both partners' entries). Plans first,
    ordered by their date (soonest upcoming first), then memories newest-first —
    so what's ahead sits at the top and the history reads back in time."""
    pk, _partner = _bond_pair_key(space, current_user_id)
    if pk is None:
        return []
    rows = (
        db.query(DiaryEntry)
        .filter(DiaryEntry.pair_key == pk)
        .all()
    )
    plans = [r for r in rows if r.kind == "plan"]
    memories = [r for r in rows if r.kind != "plan"]
    # Plans: dated ones by date ascending (soonest first), undated ones last.
    plans.sort(key=lambda r: (r.plan_date is None,
                              r.plan_date or _date.max, -r.id))
    memories.sort(key=lambda r: -r.id)
    ids = [r.id for r in rows]
    reacts = _by_parent(db, DiaryReaction, DiaryReaction.entry_id, ids)
    comments = _by_parent(db, DiaryComment, DiaryComment.entry_id, ids)
    return [_diary_dict(db, r, current_user_id, reacts[r.id], comments[r.id])
            for r in plans + memories]


def _notify_partner_diary(db: Session, space: RelationshipSpace,
                          current_user: User, entry: DiaryEntry,
                          action: str = "added") -> None:
    """Tell the partner the diary changed — a shared notebook only feels shared
    if the other person's open page updates the moment it changes. Best-effort
    socket + push.

    [action] is "added", "updated" (e.g. the author reworded a memory or changed
    its font) or "removed". Only "added" is worth a toast + push; "updated" and
    "removed" ship the socket event SILENTLY so the partner's page reloads
    live without a noisy banner for every small edit."""
    partner = _active_partner(db, space, current_user.id)
    if not partner:
        return
    who = current_user.username or "Someone"
    if entry.kind == "plan":
        line = f"{who} added a plan to your diary 🗓️"
    else:
        line = f"{who} wrote a memory in your diary 📖"
    try:
        safe_notify_user(partner, {
            "type": "space_diary",
            "data": {
                "space_id": space.id,
                "entry_id": entry.id,
                "from_id": current_user.id,
                "from_username": who,
                "kind": entry.kind,
                "title": entry.title,
                "plan_date": entry.plan_date.isoformat()
                if entry.plan_date else None,
                "pinned": bool(entry.pinned),
                "action": action,
                # Toast copy only for a brand-new entry; edits/removes are silent.
                "line": line if action == "added" else None,
            },
        })
    except Exception:
        pass
    # Never push-notify an edit or a delete — that would ping the partner's phone
    # every time the author tweaks a word or a font. Only a NEW entry pushes.
    if action == "added" and send_push_to_user is not None:
        try:
            send_push_to_user(partner, {
                "type": "space_diary",
                "title": "Our Diary 📖",
                "body": line,
                "from_id": str(current_user.id),  # → phone-book name on the phone
                "from_name": current_user.username or "",
            })
        except Exception:
            pass


def _space_full(db: Session, space: RelationshipSpace, current_user: User) -> dict:
    data = _space_brief(db, space, current_user.id)
    # Stats: real shared-listening maths for a 1:1 bond (streak, days, your song,
    # milestones); honestly empty for a non-pair Space.
    partner = _partner_id(space, current_user.id)
    close_since_date = space.created_at.date() if space.created_at else None
    if partner is not None:
        st = bonding.bond_stats(db, current_user.id, partner, close_since_date)
    else:
        st = {"days_in_song": 0, "listen_streak": 0, "your_song": None,
              "top_songs": [],
              "next_milestone": None, "milestone_reached": None}
    data["stats"] = {"close_since": data["close_since"], **st}
    # Moments are shared across BOTH partners' mirror Spaces, newest first.
    bond_ids = _bond_space_ids(db, space, current_user.id)
    moments = (
        db.query(PinnedMoment)
        .filter(PinnedMoment.space_id.in_(bond_ids))
        .order_by(PinnedMoment.id.desc())
        .all()
    )
    data["moments"] = _moment_dicts(db, moments, current_user.id)
    # "Our Playlist" — the shared crate for this bond (both partners' adds).
    data["playlist"] = _playlist_for(db, space, current_user.id)
    # Today's "Us" question, so the hub card paints on open (bond spaces only).
    try:
        data["question"] = _question_state(db, space, current_user)
    except Exception:
        data["question"] = None
    try:
        _deds = _dedications_for(db, space, current_user.id)
        data["dedications"] = _deds
        data["dedication_unopened"] = sum(
            1 for x in _deds if not x["mine"] and not x["opened"])
    except Exception:
        data["dedications"] = []
        data["dedication_unopened"] = 0
    # "Our Diary" — the shared notebook (memories + upcoming plans) for the bond.
    data["diary"] = _diary_for(db, space, current_user.id)
    data["capsules"] = _capsules_for(db, space, current_user.id)
    return data


# ── helpers ──────────────────────────────────────────────────────────────────
def _owned_space_or_404(db: Session, space_id: int, user_id: int) -> RelationshipSpace:
    space = db.query(RelationshipSpace).filter(
        RelationshipSpace.id == space_id,
        RelationshipSpace.owner_id == user_id,
    ).first()
    if not space:
        raise HTTPException(status_code=404, detail="Space not found")
    return space


# ── Heartbeat tap ────────────────────────────────────────────────────────────
# A wordless "thinking of you": the partner's phone gives a soft double pulse
# and their avatar glows. Live over the socket; a push when they're away.
# Gently rate-limited so it stays a gesture, not a buzzer.
_HEARTBEAT_LAST: dict = {}
_HEARTBEAT_GAP = timedelta(seconds=8)


# ── endpoints ────────────────────────────────────────────────────────────────
@router.get("/partners-on")
def partners_on(
    version: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """The update card's "💞 Wifey is already on 1.0.9": which of my
    ACCEPTED, mutual bond partners already run [version] (or newer), and
    since when. Bond-only like partner-app — nobody else ever learns which
    version someone runs. (Declared before /{space_id} so it isn't taken
    for an id.)"""
    from models import AppInstall
    from app_installs import vtuple
    want = vtuple(version)
    if not want:
        return {"partners": []}
    out, seen = [], set()
    spaces = db.query(RelationshipSpace).filter(
        RelationshipSpace.owner_id == current_user.id).all()
    for space in spaces:
        partner = _active_partner(db, space, current_user.id)
        if partner is None or partner in seen:
            continue
        seen.add(partner)
        if not crud.are_mutual(db, current_user.id, partner):
            continue
        inst = db.get(AppInstall, int(partner))
        if inst is None or vtuple(inst.version) < want:
            continue
        u = db.get(User, int(partner))
        if u is None:
            continue
        out.append({
            "user_id": u.id,
            "name": u.username,
            "phone": u.phone,
            "version": inst.version,
            "since": inst.updated_at.isoformat() if inst.updated_at else None,
        })
    out.sort(key=lambda m: m["since"] or "", reverse=True)
    return {"partners": out[:3]}


@router.get("")
def list_spaces(
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """My pinned Spaces — the hero (primary) first, then the rest by newest."""
    spaces = (
        db.query(RelationshipSpace)
        .filter(RelationshipSpace.owner_id == current_user.id)
        .all()
    )
    # Convert any legacy one-sided pins into the handshake model (best-effort,
    # once per bond) so the partner gets a chance to join and go two-way.
    for s in spaces:
        try:
            _maybe_backfill_bond_request(db, s, current_user)
        except Exception:
            db.rollback()
    spaces.sort(key=lambda s: (0 if s.is_primary else 1, -s.id))
    return {
        "spaces": [
            _space_brief(db, s, current_user.id, include_stats=True)
            for s in spaces
        ]
    }


@router.post("")
def create_space(
    payload: schemas.SpaceCreate,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Pin a bond. Every member must already be a mutual friend. Enforces the
    free-tier cap; the first Space becomes the primary hero automatically."""
    member_ids = [int(x) for x in (payload.member_ids or []) if int(x) != current_user.id]
    member_ids = list(dict.fromkeys(member_ids))  # de-dupe, keep order
    if not member_ids:
        raise HTTPException(status_code=400, detail="Pick at least one friend to pin")

    friend_ids = crud._get_friend_ids(db, current_user.id)
    not_friends = [m for m in member_ids if m not in friend_ids]
    if not_friends:
        raise HTTPException(
            status_code=400,
            detail="You can only pin people already in your circle",
        )

    # No duplicate Spaces: reject if one already pins this exact set of people.
    target_set = set(member_ids)
    owner_spaces = (
        db.query(RelationshipSpace)
        .filter(RelationshipSpace.owner_id == current_user.id)
        .all()
    )
    for existing_space in owner_spaces:
        existing_members = {
            m.user_id for m in existing_space.members
            if m.user_id != current_user.id
        }
        if existing_members == target_set:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="You already have a Space with "
                + ("these people." if len(target_set) > 1 else "this person."),
            )

    existing = len(owner_spaces)
    import billing
    cap = billing.limit(db, current_user, "spaces")
    if cap != billing.UNLIMITED and existing >= cap:
        hint = billing.upgrade_hint(db, current_user)
        raise HTTPException(
            status_code=status.HTTP_402_PAYMENT_REQUIRED,
            detail=(f"Your plan keeps {cap} Our Spaces. "
                    + (hint or "You've reached the most Spaces.")),
        )

    space = RelationshipSpace(
        owner_id=current_user.id,
        name=(payload.name or None),
        theme=(payload.theme or None),
        is_primary=(existing == 0),   # first pin is the hero
        plan_tier=current_user_plan(current_user),
    )
    db.add(space)
    db.flush()  # get space.id

    # Owner is always a member, alongside the pinned friend(s).
    db.add(SpaceMember(space_id=space.id, user_id=current_user.id))
    for mid in member_ids:
        db.add(SpaceMember(space_id=space.id, user_id=mid))
    db.commit()
    db.refresh(space)
    return _space_full(db, space, current_user)


# ── bond requests (must be declared BEFORE "/{space_id}" so the literal paths
#    win over the int path-param) ───────────────────────────────────────────────
@router.post("/request")
def request_bond(
    payload: schemas.BondRequestCreate,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Ask a friend to pin a bond. Nothing is created yet — the Space is born for
    BOTH of you only when they accept. They get a live banner + push."""
    partner = int(payload.member_id)
    if partner == current_user.id:
        raise HTTPException(status_code=400,
                            detail="You can't pin a bond with yourself")
    friend_ids = crud._get_friend_ids(db, current_user.id)
    if partner not in friend_ids:
        raise HTTPException(
            status_code=400,
            detail="You can only pin people already in your circle")
    # Already sharing an active bond?
    mine = _space_owned_with(db, current_user.id, partner)
    if mine is not None and _space_status(db, mine, current_user.id) == "active":
        raise HTTPException(status_code=409, detail="You already share a Space")
    # A pending request already in flight?
    pending = _pair_pending_or_accepted(db, current_user.id, partner)
    if pending is not None and pending.status == "pending":
        if pending.to_user_id == current_user.id:
            raise HTTPException(
                status_code=409,
                detail="They already invited you — accept their request instead")
        raise HTTPException(
            status_code=409, detail="You already have a pending request")
    if not _has_space_room(db, current_user):
        raise HTTPException(
            status_code=status.HTTP_402_PAYMENT_REQUIRED,
            detail=_space_limit_detail(db, current_user))
    req = BondRequest(
        from_user_id=current_user.id,
        to_user_id=partner,
        name=(payload.name or None),
        status="pending",
    )
    db.add(req)
    db.commit()
    db.refresh(req)
    _notify_bond_request(db, req, current_user)
    return _request_dict(db, req)


@router.get("/requests")
def list_requests(
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Pending bond requests: `incoming` awaiting my yes/no, `outgoing` awaiting
    theirs."""
    incoming = (
        db.query(BondRequest)
        .filter(BondRequest.to_user_id == current_user.id,
                BondRequest.status == "pending")
        .order_by(BondRequest.id.desc())
        .all()
    )
    outgoing = (
        db.query(BondRequest)
        .filter(BondRequest.from_user_id == current_user.id,
                BondRequest.status == "pending")
        .order_by(BondRequest.id.desc())
        .all()
    )
    return {
        "incoming": [_request_dict(db, r) for r in incoming],
        "outgoing": [_request_dict(db, r) for r in outgoing],
    }


@router.post("/requests/{request_id}/accept")
def accept_bond(
    request_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Accept a bond: officially create the Space for BOTH partners (each owns
    their own mirror with their own colour) and tell the requester it's live."""
    req = db.query(BondRequest).filter(BondRequest.id == request_id).first()
    if not req or req.to_user_id != current_user.id:
        raise HTTPException(status_code=404, detail="Request not found")
    if req.status != "pending":
        raise HTTPException(status_code=409,
                            detail="This request was already handled")
    requester = req.from_user_id
    # Same rule as asking: only between mutual friends, never across a block
    # (either may have happened since the request was sent).
    if not crud.are_mutual(db, current_user.id, requester):
        raise HTTPException(status_code=409,
                            detail="This request is no longer available")
    # My (accepter's) mirror.
    my_space = _space_owned_with(db, current_user.id, requester)
    if my_space is None:
        if not _has_space_room(db, current_user):
            raise HTTPException(
                status_code=status.HTTP_402_PAYMENT_REQUIRED,
                detail=_space_limit_detail(db, current_user, accepting=True))
        my_space = _create_bond_space(db, current_user.id, requester)
    # The requester's mirror (best-effort — if they're now at their cap we still
    # keep mine; their side forms when they have room / re-open).
    their_space = _space_owned_with(db, requester, current_user.id)
    if their_space is None:
        requester_user = db.query(User).filter(User.id == requester).first()
        if requester_user is not None and _has_space_room(db, requester_user):
            _create_bond_space(db, requester, current_user.id, name=req.name)
    req.status = "accepted"
    req.responded_at = datetime.now(timezone.utc)
    db.commit()
    _notify_bond_accepted(db, req, current_user)
    db.refresh(my_space)
    return _space_full(db, my_space, current_user)


@router.post("/requests/{request_id}/decline")
def decline_bond(
    request_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    req = db.query(BondRequest).filter(BondRequest.id == request_id).first()
    if not req or req.to_user_id != current_user.id:
        raise HTTPException(status_code=404, detail="Request not found")
    if req.status != "pending":
        raise HTTPException(status_code=409,
                            detail="This request was already handled")
    req.status = "declined"
    req.responded_at = datetime.now(timezone.utc)
    db.commit()
    _notify_bond_resolved(req, "bond_request_declined", req.from_user_id)
    return {"ok": True}


@router.post("/requests/{request_id}/cancel")
def cancel_bond(
    request_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    req = db.query(BondRequest).filter(BondRequest.id == request_id).first()
    if not req or req.from_user_id != current_user.id:
        raise HTTPException(status_code=404, detail="Request not found")
    if req.status != "pending":
        raise HTTPException(status_code=409,
                            detail="This request was already handled")
    req.status = "cancelled"
    req.responded_at = datetime.now(timezone.utc)
    db.commit()
    _notify_bond_resolved(req, "bond_request_cancelled", req.to_user_id)
    return {"ok": True}


@router.get("/{space_id}")
def get_space(
    space_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    space = _owned_space_or_404(db, space_id, current_user.id)
    return _space_full(db, space, current_user)


@router.patch("/{space_id}")
def update_space(
    space_id: int,
    payload: schemas.SpaceUpdate,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    space = _owned_space_or_404(db, space_id, current_user.id)
    if payload.name is not None:
        space.name = payload.name or None
    if payload.theme is not None:
        space.theme = payload.theme or None
    if payload.background_url is not None:
        # Only a preset ("/wallpapers/<id>") or a clear ("") is allowed here.
        # Uploaded photos go through POST /{id}/background; refusing arbitrary
        # values stops a client aiming a Space at someone else's attachment.
        bg = payload.background_url.strip()
        if bg == "":
            space.background_url = None
        elif bg.startswith("/wallpapers/"):
            space.background_url = bg
        else:
            raise HTTPException(
                status_code=400,
                detail="background_url must be a preset (/wallpapers/<id>) or empty",
            )
    if getattr(payload, "background_style", None) is not None:
        st = payload.background_style.strip().lower()
        if st in ("", "motif"):
            space.background_style = None
        elif st in ("watermark", "default"):
            space.background_style = st
        else:
            raise HTTPException(
                status_code=400,
                detail="background_style must be default, motif or watermark")
    if payload.is_primary is True:
        # Exactly one hero: demote the others first.
        db.query(RelationshipSpace).filter(
            RelationshipSpace.owner_id == current_user.id,
            RelationshipSpace.id != space.id,
        ).update({RelationshipSpace.is_primary: False}, synchronize_session=False)
        space.is_primary = True
    elif payload.is_primary is False:
        space.is_primary = False
    db.commit()
    db.refresh(space)
    return _space_full(db, space, current_user)


@router.delete("/{space_id}")
def delete_space(
    space_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Unpin a Space (moments + members cascade away)."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    was_primary = space.is_primary
    db.delete(space)
    db.commit()
    # If we removed the hero, promote the newest remaining Space so the friend
    # list is never left with a headless "Your Spaces" row.
    if was_primary:
        nxt = (
            db.query(RelationshipSpace)
            .filter(RelationshipSpace.owner_id == current_user.id)
            .order_by(RelationshipSpace.id.desc())
            .first()
        )
        if nxt:
            nxt.is_primary = True
            db.commit()
    return {"ok": True}


@router.get("/{space_id}/storage")
def space_storage(
    space_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """How much of this bond's Our Space storage is used (bytes) and the cap."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    return space_quota.usage(
        db, _bond_space_ids(db, space, current_user.id),
        _bond_pair_key(space, current_user.id)[0])


@router.post("/{space_id}/moments")
def add_moment(
    space_id: int,
    payload: schemas.MomentCreate,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    space = _owned_space_or_404(db, space_id, current_user.id)
    kind = (payload.kind or "").strip().lower()
    if kind not in _VALID_MOMENT_KINDS:
        raise HTTPException(status_code=400, detail="Unknown moment kind")
    space_quota.check_room(
        db, _bond_space_ids(db, space, current_user.id),
        _bond_pair_key(space, current_user.id)[0], current_user.id,
        payload.ref)
    moment = PinnedMoment(
        space_id=space.id,
        author_id=current_user.id,
        kind=kind,
        ref=(payload.ref or None),
        ref_key=_sealed_or_none(getattr(payload, "ref_key", None)),
        caption=(payload.caption or None),
    )
    db.add(moment)
    db.commit()
    db.refresh(moment)
    # Reach across to the partner: a dedication that no one hears about is only
    # half a gift.
    _notify_partner_moment(db, space, current_user, moment)
    return _moment_dict(db, moment, current_user.id)


@router.post("/{space_id}/moments/{moment_id}/react")
def react_moment(
    space_id: int,
    moment_id: int,
    payload: _ReactBody,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """React to a moment (a heart). Authorised by membership of the bond the
    moment belongs to — so the PARTNER can react to what you pinned, not just the
    owner. Sending the same emoji again clears it (toggle)."""
    moment = _moment_for_member_or_404(db, moment_id, current_user.id)

    emoji = _reaction_emoji(payload.emoji)
    # Multi-emoji toggle (like the diary): the same emoji again removes it; a
    # person may hold several distinct emojis.
    existing = db.query(MomentReaction).filter(
        MomentReaction.moment_id == moment_id,
        MomentReaction.user_id == current_user.id,
        MomentReaction.emoji == emoji,
    ).first()
    added = existing is None
    if existing:
        db.delete(existing)
    else:
        db.add(MomentReaction(
            moment_id=moment_id, user_id=current_user.id, emoji=emoji))
    db.commit()

    # Tell the moment's author their partner reacted (unless reacting to my own)
    # — over the socket too only across a live, unblocked pair.
    if moment.author_id and moment.author_id != current_user.id and \
            not crud.blocked_either(db, current_user.id, moment.author_id):
        try:
            safe_notify_user(moment.author_id, {
                "type": "space_moment_react",
                "data": {
                    "space_id": space_id,
                    "moment_id": moment_id,
                    "from_id": current_user.id,
                    "from_username": current_user.username,
                    "emoji": emoji,
                },
            })
        except Exception:
            pass
        # …and a gentle push when they're away: "Ana ❤️ your moment" —
        # only for a new reaction, and only on an accepted, live bond.
        if added:
            try:
                sp = db.query(RelationshipSpace).filter(
                    RelationshipSpace.id == moment.space_id).first()
                if sp is not None and \
                        _active_partner(db, sp, current_user.id) is not None:
                    who = current_user.username or "Your partner"
                    _push(int(moment.author_id), "Our Space 💞",
                          (f"{who} reacted {emoji} to your moment"
                           if _said(emoji) else
                           f"{who} reacted to your moment"),
                          "space_moment_react",
                          actor_id=current_user.id, actor_name=who)
            except Exception:
                pass
    db.refresh(moment)
    return _moment_dict(db, moment, current_user.id)


# ── Pinned-moment comments (mirror Our Diary's threads) ───────────────────────
def _moment_for_member_or_404(db: Session, moment_id: int,
                              user_id: int) -> PinnedMoment:
    moment = db.query(PinnedMoment).filter(
        PinnedMoment.id == moment_id).first()
    if not moment:
        raise HTTPException(status_code=404, detail="Moment not found")
    member = db.query(SpaceMember).filter(
        SpaceMember.space_id == moment.space_id,
        SpaceMember.user_id == user_id,
    ).first()
    if not member:
        raise HTTPException(status_code=403, detail="Not part of this space")
    # The partner listed in MY Space only gets in while the bond is live:
    # not before they've accepted, not after either un-pinned, not across a
    # block. (The owner always; a group Space by membership.)
    space = db.query(RelationshipSpace).filter(
        RelationshipSpace.id == moment.space_id).first()
    if space is None:
        raise HTTPException(status_code=404, detail="Moment not found")
    if space.owner_id != user_id and \
            _partner_id(space, space.owner_id) is not None and \
            _active_partner(db, space, space.owner_id) != user_id:
        raise HTTPException(status_code=403, detail="Not part of this space")
    return moment


def _notify_moment_comment(db: Session, moment: PinnedMoment,
                           current_user: User) -> None:
    who = current_user.username or "Someone"
    line = f"{who} commented on a moment"
    # Accepted bonds only: a moment in a Space the other person hasn't said
    # yes to never buzzes them.
    sp = db.query(RelationshipSpace).filter(
        RelationshipSpace.id == moment.space_id).first()
    if sp is not None and sp.owner_id == current_user.id and \
            _active_partner(db, sp, current_user.id) is None:
        return
    members = db.query(SpaceMember).filter(
        SpaceMember.space_id == moment.space_id).all()
    for mm in members:
        if mm.user_id == current_user.id:
            continue
        try:
            safe_notify_user(mm.user_id, {
                "type": "space_moment_comment",
                "data": {
                    "space_id": moment.space_id,
                    "moment_id": moment.id,
                    "from_id": current_user.id,
                    "from_username": who,
                    "line": line,
                },
            })
        except Exception:
            pass
        if send_push_to_user is not None:
            try:
                send_push_to_user(mm.user_id, {
                    "type": "space_moment_comment",
                    "title": "Our Space 💬",
                    "body": line,
                    "from_id": str(current_user.id),  # → phone-book name on the phone
                    "from_name": current_user.username or "",
                })
            except Exception:
                pass


@router.get("/{space_id}/moments/{moment_id}/comments")
def get_moment_comments(
    space_id: int,
    moment_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    moment = _moment_for_member_or_404(db, moment_id, current_user.id)
    rows = (
        db.query(MomentComment)
        .filter(MomentComment.moment_id == moment.id)
        .order_by(MomentComment.id.asc())
        .all()
    )
    return [_comment_dict(db, c, current_user.id) for c in rows]


@router.post("/{space_id}/moments/{moment_id}/comments")
def add_moment_comment(
    space_id: int,
    moment_id: int,
    payload: _DiaryCommentBody,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    moment = _moment_for_member_or_404(db, moment_id, current_user.id)
    body = (payload.body or "").strip()
    if not body:
        raise HTTPException(status_code=400, detail="A comment needs some text")
    comment = MomentComment(
        moment_id=moment.id, author_id=current_user.id, body=_fit(body, 2000))
    db.add(comment)
    db.commit()
    db.refresh(comment)
    _notify_moment_comment(db, moment, current_user)
    return _comment_dict(db, comment, current_user.id)


@router.delete("/{space_id}/moments/{moment_id}/comments/{comment_id}")
def delete_moment_comment(
    space_id: int,
    moment_id: int,
    comment_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    moment = _moment_for_member_or_404(db, moment_id, current_user.id)
    comment = db.query(MomentComment).filter(
        MomentComment.id == comment_id,
        MomentComment.moment_id == moment.id,
    ).first()
    if not comment:
        raise HTTPException(status_code=404, detail="Comment not found")
    if comment.author_id != current_user.id:
        raise HTTPException(
            status_code=403, detail="You can only delete your own comment")
    db.delete(comment)
    db.commit()
    return {"ok": True}


@router.patch("/{space_id}/moments/{moment_id}/comments/{comment_id}")
def edit_moment_comment(
    space_id: int,
    moment_id: int,
    comment_id: int,
    payload: _DiaryCommentBody,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    moment = _moment_for_member_or_404(db, moment_id, current_user.id)
    comment = db.query(MomentComment).filter(
        MomentComment.id == comment_id,
        MomentComment.moment_id == moment.id,
    ).first()
    if not comment:
        raise HTTPException(status_code=404, detail="Comment not found")
    if comment.author_id != current_user.id:
        raise HTTPException(
            status_code=403, detail="You can only edit your own comment")
    body = (payload.body or "").strip()
    if not body:
        raise HTTPException(status_code=400, detail="A comment needs some text")
    comment.body = _fit(body, 2000)
    db.commit()
    db.refresh(comment)
    return _comment_dict(db, comment, current_user.id)


@router.post("/{space_id}/nudge")
def nudge_partner(
    space_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """"Thinking of you" — a one-tap tap on the shoulder across the bond. No
    payload and nothing stored: just a warm live ping (home socket + push) to
    the partner. The lightest loop in Our Space — "I'm here, I'm thinking of
    you" — meant to pull them back in for a listen."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    partner = _partner_id(space, current_user.id)
    if not partner:
        raise HTTPException(
            status_code=400, detail="This space has no partner to nudge")
    if _active_partner(db, space, current_user.id) is None:
        raise HTTPException(
            status_code=409,
            detail="Nudges start once they accept your bond")
    who = current_user.username or "Someone"
    line = f"{who} is thinking of you 💭"
    try:
        safe_notify_user(partner, {
            "type": "space_nudge",
            "data": {
                "space_id": space.id,
                "from_id": current_user.id,
                "from_username": who,
                "line": line,
            },
        })
    except Exception:
        pass
    if send_push_to_user is not None:
        try:
            send_push_to_user(partner, {
                "type": "space_nudge",
                "title": "Our Space 💭",
                "body": line,
                "from_id": str(current_user.id),  # → phone-book name on the phone
                "from_name": current_user.username or "",
            })
        except Exception:
            pass
    return {"ok": True}


# ── "Bring them along": invite your partner to the newest Aluta ─────────────
def _partner_behind(db: Session, space: RelationshipSpace, me: int):
    """(partner_id, their AppInstall, newer release) when my ACCEPTED,
    mutual bond partner runs an older Aluta than the one published for
    their device; else None. Bond-only by construction: nobody else ever
    learns which version someone runs."""
    from models import AppInstall
    from routers.releases import newer_than
    partner = _active_partner(db, space, me)
    if partner is None or not crud.are_mutual(db, me, partner):
        return None
    inst = db.get(AppInstall, int(partner))
    if inst is None or not inst.version:
        return None
    rel = newer_than(inst.slot or "", inst.version)
    if not rel:
        return None
    # "Come join me on Ozily X" only when I'm on X (or newer) myself — an
    # invite from a phone that's behind too would say something untrue.
    from app_installs import vtuple
    mine = db.get(AppInstall, int(me))
    if (mine is not None and mine.version and (mine.slot or "") != "web"
            and vtuple(mine.version) < vtuple(rel["version"])):
        return None
    return (partner, inst, rel)


@router.get("/{space_id}/partner-app")
def partner_app(
    space_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Is my partner on an older Aluta? → the "bring them along" chip."""
    from models import UpdateNudge
    space = _owned_space_or_404(db, space_id, current_user.id)
    got = _partner_behind(db, space, current_user.id)
    if got is None:
        return {"behind": False}
    partner, inst, rel = got
    nudged = db.query(UpdateNudge).filter(
        UpdateNudge.from_user_id == current_user.id,
        UpdateNudge.to_user_id == partner,
        UpdateNudge.version == str(rel["version"]),
    ).first() is not None
    return {"behind": True, "partner_version": inst.version,
            "latest": rel["version"], "note": rel["note"], "nudged": nudged}


@router.post("/{space_id}/update-nudge")
def update_nudge(
    space_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """One personal "come join me on Aluta 1.0.7" per version per pair —
    a warmer second path to the newest build beside the server's own
    prompt. (Required updates stay the server's job.)"""
    from models import UpdateNudge
    space = _owned_space_or_404(db, space_id, current_user.id)
    got = _partner_behind(db, space, current_user.id)
    if got is None:
        raise HTTPException(
            status_code=409, detail="They're already on the newest Ozily 💞")
    partner, _inst, rel = got
    ver = str(rel["version"])
    if db.query(UpdateNudge).filter(
            UpdateNudge.from_user_id == current_user.id,
            UpdateNudge.to_user_id == partner,
            UpdateNudge.version == ver).first() is not None:
        raise HTTPException(
            status_code=409,
            detail=f"You've already invited them to Ozily {ver}")
    db.add(UpdateNudge(from_user_id=current_user.id, to_user_id=partner,
                       version=ver))
    db.commit()
    who = current_user.username or "Someone"
    note = rel.get("note") or ""
    line = f"{who} is on Ozily {ver} and wants you there too 💞"
    try:
        safe_notify_user(partner, {
            "type": "update_nudge",
            "data": {"space_id": space.id, "from_id": current_user.id,
                     "from_username": who, "version": ver, "note": note,
                     "line": line},
        })
    except Exception:
        pass
    if send_push_to_user is not None:
        try:
            send_push_to_user(partner, {
                "type": "update_nudge",
                "title": f"Ozily {ver} 💞",
                "body": line,
                "note": note,
                "version": ver,
                "from_id": str(current_user.id),
                "from_name": who,
            })
        except Exception:
            pass
    return {"ok": True, "version": ver}


_VALID_TRACK_SOURCES = {"manual", "share", "listen_together",
                        "question", "dedication"}


def _upsert_soundtrack_track(db: Session, pk: str, user_id: int, title: str,
                             artist=None, ref=None, source="manual",
                             memo=None, audio_url=None, audio_url_key=None):
    """Add a track to the bond's soundtrack, de-duping on title+artist. Thin
    wrapper over bonding.record_soundtrack_track so every feed (manual, share,
    listen-together, question, dedication) goes through one place."""
    src = source if source in _VALID_TRACK_SOURCES else "manual"
    return bonding.record_soundtrack_track(
        db, pk, user_id, title, artist, ref, src, memo, audio_url,
        audio_url_key=(_sealed_or_none(audio_url_key) if audio_url else None))

@router.get("/{space_id}/playlist")
def get_playlist(
    space_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """The shared crate for this bond (both partners' adds), newest first."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    return {"tracks": _playlist_for(db, space, current_user.id)}


@router.post("/{space_id}/playlist")
def add_track(
    space_id: int,
    payload: _TrackBody,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Add a song to "Our Playlist". Shared across the bond via pair_key, so the
    partner sees it too. Notifies them so the crate feels co-built."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        raise HTTPException(
            status_code=400,
            detail="This space has no partner to share a playlist with")
    track, created = _upsert_soundtrack_track(
        db, pk, current_user.id, payload.title, payload.artist, payload.ref,
        source=(payload.source or "manual"), memo=payload.memo,
        audio_url=payload.audio_url, audio_url_key=payload.audio_url_key,
    )
    if track is None:
        raise HTTPException(status_code=400, detail="A track needs a title")
    # Only ping the partner for a genuinely new add, not a silent de-dupe.
    if created:
        _notify_partner_playlist(db, space, current_user, track)
    return _track_dict(db, track, current_user.id)


@router.delete("/{space_id}/playlist/{track_id}")
def remove_track(
    space_id: int,
    track_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Remove a track from the shared crate. Either partner can prune it — it's a
    communal list, not a personal one. Scoped by pair_key so you can only touch
    your own bond's crate."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        raise HTTPException(status_code=404, detail="Track not found")
    track = db.query(PlaylistTrack).filter(
        PlaylistTrack.id == track_id,
        PlaylistTrack.pair_key == pk,
    ).first()
    # Idempotent: a track that's already gone is a successful delete, not a 404
    # (avoids a spurious "could not remove" on a double-tap or stale list).
    if not track:
        return {"ok": True, "already": True}
    _title = track.title
    try:
        db.delete(track)
        db.commit()
    except Exception:
        db.rollback()
        raise HTTPException(status_code=500, detail="Could not remove track")
    _notify_partner_playlist_remove(db, space, current_user, track_id, _title)
    return {"ok": True}


@router.patch("/{space_id}/playlist/{track_id}")
def annotate_track(
    space_id: int,
    track_id: int,
    payload: _MemoBody,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Attach / edit the one-line memory on a soundtrack track. Either partner
    may annotate — it's a shared memory, not a personal note."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, _partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        raise HTTPException(status_code=404, detail="Track not found")
    track = db.query(PlaylistTrack).filter(
        PlaylistTrack.id == track_id,
        PlaylistTrack.pair_key == pk,
    ).first()
    if not track:
        raise HTTPException(status_code=404, detail="Track not found")
    memo = (payload.memo or "").strip()
    track.memo = _fit(memo, 500) if memo else None
    db.commit()
    db.refresh(track)
    return _track_dict(db, track, current_user.id)


class _TrackAudioBody(BaseModel):
    audio_url: str
    audio_url_key: Optional[str] = None  # 🔒 the fresh copy's key, sealed


@router.patch("/{space_id}/playlist/{track_id}/audio")
def heal_track_audio(
    space_id: int,
    track_id: int,
    payload: _TrackAudioBody,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Self-heal a soundtrack song: a device that still holds the song
    re-shares its bytes and points the track at the fresh copy, so the other
    partner can play it again. Either partner may."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, _partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        raise HTTPException(status_code=404, detail="Track not found")
    track = db.query(PlaylistTrack).filter(
        PlaylistTrack.id == track_id,
        PlaylistTrack.pair_key == pk,
    ).first()
    if not track:
        raise HTTPException(status_code=404, detail="Track not found")
    url = (payload.audio_url or "").strip()
    if not url.startswith("/attachments/") and not url.startswith("http"):
        raise HTTPException(status_code=400, detail="Bad audio url")
    track.audio_url = url[:500]
    # A fresh copy brings its own key (or none: a plain copy).
    track.audio_url_key = _sealed_or_none(payload.audio_url_key)
    db.commit()
    db.refresh(track)
    return _track_dict(db, track, current_user.id)


# ── Daily "Us" question ──────────────────────────────────────────────────────
# One curated prompt per calendar day, the same for every couple. 'text' prompts
# invite a few words; 'music' prompts ask for a song (both picks drop into the
# soundtrack); 'mood' prompts ask each partner to pick how they feel, blind — on
# the reveal a mismatch offers a one-tap remedy (client side). Answers reveal to
# both partners only once BOTH have answered — the simultaneous-reveal ritual.
_DAILY_PROMPTS = [
    ("text", "What made you smile today?"),
    ("music", "Pick a song for how you feel about us today."),
    ("text", "What do you miss about them right now?"),
    ("text", "What is one small thing they did that you loved?"),
    ("music", "A song that sounds like your week together."),
    ("text", "What are you most grateful for about them today?"),
    ("text", "Where do you wish you two were right now?"),
    ("music", "Pick a song you want to dance to with them."),
    ("text", "What are you looking forward to together?"),
    ("text", "What is a tiny moment with them you keep replaying?"),
    ("music", "A song that would cheer them up today."),
    ("text", "What did they teach you this week?"),
    ("text", "If today had a title, what would it be?"),
    ("music", "Pick the song for your next slow evening in."),
    ("text", "What is one thing you want to tell them tonight?"),
    ("text", "What made you feel close to them lately?"),
    ("music", "A song that reminds you of how you met."),
    ("text", "What is your favourite thing about them this month?"),
    ("text", "What would make tomorrow better for both of you?"),
    ("music", "Pick a song to wake up to together."),
    ("text", "What small adventure would you take them on?"),
    ("text", "When did you last laugh together, and at what?"),
    ("music", "A song for a long drive, just the two of you."),
    ("text", "What do you love that only the two of you share?"),
    ("mood", "How are we feeling about us today?"),
    ("mood", "What's your heart's weather right now?"),
    ("mood", "In one feeling — how is your day?"),
]


def _prompt_for_day(db: Session, day: _date) -> DailyPrompt:
    """Resolve (or create) the single prompt for `day`, chosen deterministically
    so it's the same for everyone and stays stable in the archive."""
    p = db.query(DailyPrompt).filter(DailyPrompt.day == day).first()
    if p is not None:
        return p
    kind, body = _DAILY_PROMPTS[day.toordinal() % len(_DAILY_PROMPTS)]
    p = DailyPrompt(day=day, kind=kind, body=body)
    db.add(p)
    try:
        db.commit()
        db.refresh(p)
    except Exception:
        db.rollback()  # another request created it first
        p = db.query(DailyPrompt).filter(DailyPrompt.day == day).first()
    return p


def _answer_payload(a) -> Optional[dict]:
    if a is None:
        return None
    return {
        "user_id": a.user_id,
        "answer_text": a.answer_text,
        "track_title": a.track_title,
        "track_artist": a.track_artist,
        "mood": a.mood,
        "created_at": a.created_at.isoformat() if a.created_at else None,
    }


def _question_state(db: Session, space: RelationshipSpace,
                    current_user: User) -> dict:
    pk, partner = _bond_pair_key(space, current_user.id)
    today = _date.today()
    prompt = _prompt_for_day(db, today)
    mine = partner_ans = None
    if pk is not None:
        rows = db.query(DailyPromptAnswer).filter(
            DailyPromptAnswer.pair_key == pk,
            DailyPromptAnswer.day == today,
        ).all()
        for r in rows:
            if r.user_id == current_user.id:
                mine = r
            else:
                partner_ans = r
    revealed = (mine is not None and partner_ans is not None)
    partner_user = (
        db.query(User).filter(User.id == partner).first() if partner else None
    )
    return {
        "day": today.isoformat(),
        "prompt": {"kind": prompt.kind, "body": prompt.body},
        "answered": mine is not None,
        "my_answer": _answer_payload(mine),
        "partner_answered": partner_ans is not None,
        "revealed": revealed,
        "partner_answer": _answer_payload(partner_ans) if revealed else None,
        "partner_name": (partner_user.username if partner_user else None),
    }


def _notify_prompt(space: RelationshipSpace, from_user: User,
                   partner_id: Optional[int], event: str,
                   prompt: DailyPrompt, reveal: bool) -> None:
    """Socket + a single gentle push. On reveal, both partners hear; otherwise
    only the partner gets the 'your turn' nudge (never the person who answered)."""
    if not partner_id:
        return
    who = from_user.username or "Someone"
    if reveal:
        title = "Your answers are in 💞"
        body = "You both answered today's question — tap to see."
    else:
        title = "Today's question"
        body = f"{who} answered — your turn 💬"
    data = {
        "space_id": space.id,
        "day": _date.today().isoformat(),
        "prompt": prompt.body,
        "kind": prompt.kind,
        # Who answered → the app names them as saved in the phone book.
        "from_id": from_user.id,
        "from_username": who,
    }
    targets = [partner_id, from_user.id] if reveal else [partner_id]
    for uid in targets:
        try:
            safe_notify_user(uid, {"type": event, "data": data})
        except Exception:
            pass
    try:
        _push(partner_id, title, body, event, actor_id=from_user.id, actor_name=who)
    except Exception:
        pass
    if reveal:
        try:
            _push(from_user.id, title, body, event)
        except Exception:
            pass


class _AnswerBody(BaseModel):
    answer_text: Optional[str] = None
    track_title: Optional[str] = None
    track_artist: Optional[str] = None
    track_ref: Optional[str] = None
    mood: Optional[str] = None


@router.get("/{space_id}/question")
def get_question(
    space_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Today's 'Us' question for this bond, plus my answer and — once both have
    answered — the partner's, revealed together."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    return _question_state(db, space, current_user)


@router.post("/{space_id}/question")
def answer_question(
    space_id: int,
    payload: _AnswerBody,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Answer today's question (text or a song). One answer per partner per day;
    re-posting updates it until the reveal. When both have answered, both are
    notified and a music prompt's two picks flow into the soundtrack."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        raise HTTPException(
            status_code=400, detail="This space has no partner yet")
    today = _date.today()
    prompt = _prompt_for_day(db, today)
    text_ans = (payload.answer_text or "").strip() or None
    title = (payload.track_title or "").strip() or None
    artist = (payload.track_artist or "").strip() or None
    ref = (payload.track_ref or "").strip() or None
    mood = (payload.mood or "").strip() or None
    if prompt.kind == "music" and not title:
        raise HTTPException(status_code=400, detail="Pick a song to answer")
    if prompt.kind == "mood" and not mood:
        raise HTTPException(status_code=400, detail="Pick how you feel")
    if prompt.kind == "text" and not text_ans:
        raise HTTPException(status_code=400, detail="Write a short answer")

    mine = db.query(DailyPromptAnswer).filter(
        DailyPromptAnswer.pair_key == pk,
        DailyPromptAnswer.day == today,
        DailyPromptAnswer.user_id == current_user.id,
    ).first()
    if mine is None:
        mine = DailyPromptAnswer(
            pair_key=pk, day=today, user_id=current_user.id)
        db.add(mine)
    mine.answer_text = text_ans
    mine.track_title = title[:200] if title else None
    mine.track_artist = artist[:200] if artist else None
    mine.track_ref = ref
    mine.mood = mood[:60] if mood else None
    db.commit()
    db.refresh(mine)

    partner_ans = db.query(DailyPromptAnswer).filter(
        DailyPromptAnswer.pair_key == pk,
        DailyPromptAnswer.day == today,
        DailyPromptAnswer.user_id == partner,
    ).first() if partner else None
    both = partner_ans is not None

    if both and prompt.kind == "music":
        for ans in (mine, partner_ans):
            if ans.track_title:
                _upsert_soundtrack_track(
                    db, pk, ans.user_id, ans.track_title, ans.track_artist,
                    ans.track_ref, source="question", memo=prompt.body)

    _notify_prompt(space, current_user,
                   _active_partner(db, space, current_user.id),
                   "prompt_revealed" if both else "prompt_answered",
                   prompt, reveal=both)
    return _question_state(db, space, current_user)


@router.get("/{space_id}/question/archive")
def question_archive(
    space_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Past questions this bond BOTH answered, newest first."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        return {"items": []}
    rows = db.query(DailyPromptAnswer).filter(
        DailyPromptAnswer.pair_key == pk,
    ).order_by(DailyPromptAnswer.day.desc()).all()
    by_day: dict = {}
    for r in rows:
        by_day.setdefault(r.day, []).append(r)
    today = _date.today()
    items = []
    for day in sorted(by_day.keys(), reverse=True):
        answers = by_day[day]
        users = {a.user_id for a in answers}
        # Only fully-answered PAST days belong in the archive.
        if len(users) < 2 or day == today:
            continue
        prompt = _prompt_for_day(db, day)
        mine = next((a for a in answers if a.user_id == current_user.id), None)
        theirs = next((a for a in answers if a.user_id != current_user.id), None)
        items.append({
            "day": day.isoformat(),
            "prompt": {"kind": prompt.kind, "body": prompt.body},
            "my_answer": _answer_payload(mine),
            "partner_answer": _answer_payload(theirs),
        })
        if len(items) >= 30:
            break
    return {"items": items}



# ── "In tune" streak (§5.7) ──────────────────────────────────────────────────
# Consecutive days with a MEANINGFUL act between the two — answered the daily
# question, listened together, wrote in the diary, sent a dedication, or kept a
# moment. A single missed day is forgiven once (grace); two in a row cools it.
# The streak is "alive" (can still grow today) if they acted today or yesterday.
_STREAK_MILESTONES = [3, 7, 14, 30]
# (threshold_days, unlock_kind) — a cosmetic earned by reaching the streak.
_STREAK_UNLOCKS = [(7, "theme_in_tune"), (30, "disc_anniversary")]


def _streak_stage(days: int) -> str:
    if days >= 30:
        return "In tune"
    if days >= 14:
        return "Deeply connected"
    if days >= 7:
        return "Growing"
    if days >= 3:
        return "Connected"
    return "New"


def _next_streak_milestone(days: int):
    for m in _STREAK_MILESTONES:
        if days < m:
            return m
    return None


def _streak_active_days(db: Session, pair_key: str, bond_ids: list) -> set:
    """Calendar days (UTC) with at least one meaningful bond act."""
    days: set = set()
    try:
        for (d,) in (db.query(DailyPromptAnswer.day)
                     .filter(DailyPromptAnswer.pair_key == pair_key).distinct()):
            if d:
                days.add(d)
        for (d,) in (db.query(SharedListenDay.day)
                     .filter(SharedListenDay.pair_key == pair_key).distinct()):
            if d:
                days.add(d)
        for (dt,) in (db.query(Dedication.created_at)
                      .filter(Dedication.pair_key == pair_key)):
            if dt:
                days.add(dt.date())
        for (dt,) in (db.query(DiaryEntry.created_at)
                      .filter(DiaryEntry.pair_key == pair_key)):
            if dt:
                days.add(dt.date())
        if bond_ids:
            for (dt,) in (db.query(PinnedMoment.created_at)
                          .filter(PinnedMoment.space_id.in_(bond_ids))):
                if dt:
                    days.add(dt.date())
        days |= _chat_days(db, pair_key)
    except Exception:
        pass
    return days


def _chat_days(db: Session, pair_key: str, window_days: int = 400) -> set:
    """Days (UTC) when BOTH partners wrote to each other in their DM — a
    real conversation counts as being in tune. Bounded window for cost."""
    from models import Message
    try:
        lo, hi = (int(x) for x in pair_key.split(":"))
    except Exception:
        return set()
    since = datetime.now(timezone.utc) - timedelta(days=window_days)
    try:
        rows = (
            db.query(Message.sender_id, Message.timestamp)
            .filter(
                or_(and_(Message.sender_id == lo, Message.receiver_id == hi),
                    and_(Message.sender_id == hi, Message.receiver_id == lo)),
                Message.timestamp >= since,
            )
            .all()
        )
    except Exception:
        db.rollback()  # never leave the session in an aborted transaction
        return set()
    by: dict = {lo: set(), hi: set()}
    for sid, ts in rows:
        if ts is None or sid not in by:
            continue
        if ts.tzinfo is not None:
            ts = ts.astimezone(timezone.utc)
        by[sid].add(ts.date())
    return by[lo] & by[hi]


def _compute_streak(active: set):
    """(current_days, longest_days, last_active_date, alive)."""
    if not active:
        return (0, 0, None, False)
    today = _date.today()
    ordered = sorted(active)
    # Longest run of consecutive calendar days, ever.
    longest = 1
    run = 1
    for i in range(1, len(ordered)):
        if (ordered[i] - ordered[i - 1]).days == 1:
            run += 1
        else:
            run = 1
        if run > longest:
            longest = run
    last_active = ordered[-1]
    # Current: alive only if acted today or yesterday. Walk back from the run's
    # end, forgiving ONE single-day gap inside the run.
    current = 0
    alive = False
    if last_active >= today - timedelta(days=1):
        alive = True
        end = today if today in active else last_active
        grace = 1
        d = end
        while True:
            if d in active:
                current += 1
                d = d - timedelta(days=1)
            elif grace > 0:
                grace -= 1
                d = d - timedelta(days=1)
            else:
                break
    if current > longest:
        longest = current
    return (current, longest, last_active, alive)


def _grant_streak_unlocks(db: Session, pair_key: str, current_days: int) -> list:
    """Ensure a CoupleUnlock row exists for every milestone the current streak
    has reached. Returns the kinds newly granted this call (for the one-time
    'you unlocked …' nudge)."""
    newly: list = []
    for threshold, kind in _STREAK_UNLOCKS:
        if current_days < threshold:
            continue
        exists = (db.query(CoupleUnlock.id)
                  .filter(CoupleUnlock.pair_key == pair_key,
                          CoupleUnlock.kind == kind).first())
        if exists is not None:
            continue
        try:
            db.add(CoupleUnlock(pair_key=pair_key, kind=kind))
            db.flush()
            newly.append(kind)
        except Exception:
            db.rollback()
    return newly


_UNLOCK_LINES = {
    "theme_in_tune": "You unlocked a shared theme \U0001F49E",
    "disc_anniversary": "You unlocked the Anniversary Vinyl disc \U0001F4BF",
}


def _notify_streak_unlock(space: RelationshipSpace, user: User,
                          partner_id, kind: str) -> None:
    line = _UNLOCK_LINES.get(kind, "You earned a new reward together \U0001F3B5")
    data = {"space_id": space.id, "kind": kind, "line": line}
    for uid in {user.id, partner_id}:
        if not uid:
            continue
        try:
            safe_notify_user(uid, {"type": "space_streak_unlock", "data": data})
        except Exception:
            pass
        try:
            _push(uid, "In tune \U0001F3B5", line, "space_streak_unlock")
        except Exception:
            pass


def _streak_state(db: Session, space: RelationshipSpace,
                  current_user: User) -> dict:
    pk, partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        return {
            "bonded": False,
            "current_days": 0, "longest_days": 0, "alive": False,
            "stage": "New", "next_milestone": _STREAK_MILESTONES[0],
            "days_to_next": _STREAK_MILESTONES[0], "unlocks": [],
            "new_unlocks": [],
        }
    bond_ids = _bond_space_ids(db, space, current_user.id)
    active = _streak_active_days(db, pk, bond_ids)
    current, longest, last_active, alive = _compute_streak(active)

    # Cache the roll-up so the hero/badges can read it cheaply elsewhere.
    row = db.query(CoupleStreak).filter(CoupleStreak.pair_key == pk).first()
    if row is None:
        row = CoupleStreak(pair_key=pk)
        db.add(row)
    row.current_days = current
    row.longest_days = max(longest, row.longest_days or 0)
    row.last_active_date = last_active

    new_unlocks = _grant_streak_unlocks(db, pk, current)
    try:
        db.commit()
    except Exception:
        db.rollback()
    for kind in new_unlocks:
        _notify_streak_unlock(space, current_user,
                              _active_partner(db, space, current_user.id),
                              kind)

    unlocks = [u.kind for u in
               db.query(CoupleUnlock).filter(CoupleUnlock.pair_key == pk).all()]
    nxt = _next_streak_milestone(current)
    return {
        "bonded": True,
        "current_days": current,
        "longest_days": row.longest_days,
        "last_active_date": last_active.isoformat() if last_active else None,
        "alive": alive,
        "stage": _streak_stage(current),
        "next_milestone": nxt,
        "days_to_next": (nxt - current) if nxt is not None else None,
        "unlocks": unlocks,
        "new_unlocks": new_unlocks,
    }


@router.get("/{space_id}/streak")
def get_streak(
    space_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """The bond's "In tune" streak: current/longest days, stage, next milestone,
    and earned cosmetic unlocks. Computed from the meaningful-act tables and
    cached; grants any newly-reached milestone (idempotent) and nudges both."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    return _streak_state(db, space, current_user)


# ── This month in your words ─────────────────────────────────────────────────
# "You said 'miss you' 14 times this month 🥹" — counted on demand from the
# pair's own DM this calendar month (both ways). Nothing is stored; only the
# two of them can ask (their Space), and only counts come back, never text.
_WORDS = [
    ("miss you", re.compile(r"\bmiss+\s*(?:you|u|ya|yu)\b|\bnakumiss|\bnimekumiss", re.I)),
    ("love you", re.compile(r"\blove\s*(?:you|u|ya)\b|\bnakupenda|\bily\b", re.I)),
    ("good night", re.compile(r"\bgood\s*night\b|\bgn\b|\busiku\s*mwema|\blala\s*salama", re.I)),
    ("good morning", re.compile(r"\bgood\s*morning\b|\bgm\b|\bhabari\s*za\s*asubuhi", re.I)),
    ("baby", re.compile(r"\bbab(?:y|e|ie)\b|\bmpenzi\b|\bdarling\b", re.I)),
    ("❤️", re.compile(r"❤️|❤|😍|🥰|😘")),
]


@router.get("/{space_id}/words")
def month_words(
    space_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        return {"month": None, "items": []}
    from models import Message
    now = datetime.now(timezone.utc)
    start = now.replace(day=1, hour=0, minute=0, second=0, microsecond=0)
    a, b = int(current_user.id), int(partner)
    rows = (
        db.query(Message.sender_id, Message.content)
        .filter(
            or_(and_(Message.sender_id == a, Message.receiver_id == b),
                and_(Message.sender_id == b, Message.receiver_id == a)),
            Message.timestamp >= start,
            Message.is_deleted.isnot(True),
        )
        .limit(20000)
        .all()
    )
    counts = {k: {"me": 0, "them": 0} for k, _ in _WORDS}
    for sid, text in rows:
        if not text:
            continue
        who = "me" if int(sid) == a else "them"
        for key, rx in _WORDS:
            n = len(rx.findall(text))
            if n:
                counts[key][who] += n
    items = [
        {"phrase": k, "me": v["me"], "them": v["them"],
         "total": v["me"] + v["them"]}
        for k, v in counts.items() if v["me"] + v["them"] >= 2
    ]
    items.sort(key=lambda x: -x["total"])
    return {"month": start.strftime("%Y-%m"), "items": items[:4]}


# ── Monthly Mixtape recap (§5.8) ─────────────────────────────────────────────
# A playable retrospective of a calendar month, not a stats dashboard: the
# month's shared songs + its media highlights + warm numbers. Fully DERIVED —
# computed on demand from the existing tables, no recap table and no cron. The
# client shows "Our <Month> is ready" for the most recent finished month that
# has anything in it, and opens a mixtape screen that plays the month's songs
# over its photos/videos.
def _month_bounds(year: int, month: int):
    start = datetime(year, month, 1, tzinfo=timezone.utc)
    if month == 12:
        end = datetime(year + 1, 1, 1, tzinfo=timezone.utc)
    else:
        end = datetime(year, month + 1, 1, tzinfo=timezone.utc)
    return start, end


def _parse_month(month: str):
    try:
        ys, ms = month.split("-")
        y, m = int(ys), int(ms)
        if not (1 <= m <= 12):
            raise ValueError()
        return y, m
    except Exception:
        raise HTTPException(status_code=400, detail="month must be YYYY-MM")


def _recap_for(db: Session, space: RelationshipSpace, current_user: User,
               year: int, month: int, full: bool = True) -> dict:
    """Assemble one month's recap. [full] builds the playable song dicts +
    highlights; the list view passes full=False and keeps only the numbers +
    cover (cheaper — skips the per-track user lookups)."""
    start, end = _month_bounds(year, month)
    out = {
        "month": f"{year:04d}-{month:02d}",
        "label": start.strftime("%B %Y"),
        "theme": space.theme,
        "cover_ref": None,
        "numbers": {"songs": 0, "moments": 0, "photos": 0,
                    "diary": 0, "listen_days": 0, "dedications": 0},
        "songs": [],
        "highlights": [],
        "is_empty": True,
    }
    pk, _partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        return out
    bond_ids = _bond_space_ids(db, space, current_user.id)

    tracks = (
        db.query(PlaylistTrack)
        .filter(PlaylistTrack.pair_key == pk,
                PlaylistTrack.created_at >= start,
                PlaylistTrack.created_at < end)
        .order_by(PlaylistTrack.created_at.asc())
        .all()
    )
    moments = (
        db.query(PinnedMoment)
        .filter(PinnedMoment.space_id.in_(bond_ids),
                PinnedMoment.created_at >= start,
                PinnedMoment.created_at < end)
        .order_by(PinnedMoment.created_at.asc())
        .all()
    )
    media_kinds = {"photo", "video", "gif"}
    photos = 0
    cover = None
    cover_key = None
    highlights = []
    for m in moments:
        if m.kind in media_kinds:
            photos += 1
            if m.ref:
                if cover is None:
                    cover = m.ref
                    cover_key = getattr(m, "ref_key", None)
                if full:
                    highlights.append({
                        "kind": m.kind,
                        "ref": m.ref,
                        "ref_key": getattr(m, "ref_key", None),
                        "caption": m.caption,
                        "created_at": (m.created_at.isoformat()
                                       if m.created_at else None),
                    })
    diary_n = (
        db.query(DiaryEntry)
        .filter(DiaryEntry.pair_key == pk,
                DiaryEntry.created_at >= start,
                DiaryEntry.created_at < end)
        .count()
    )
    listen_days = (
        db.query(SharedListenDay)
        .filter(SharedListenDay.pair_key == pk,
                SharedListenDay.day >= start.date(),
                SharedListenDay.day < end.date())
        .count()
    )
    ded_n = (
        db.query(Dedication)
        .filter(Dedication.pair_key == pk,
                Dedication.created_at >= start,
                Dedication.created_at < end)
        .count()
    )
    out["numbers"] = {
        "songs": len(tracks),
        "moments": len(moments),
        "photos": photos,
        "diary": diary_n,
        "listen_days": listen_days,
        "dedications": ded_n,
    }
    out["cover_ref"] = cover
    out["cover_ref_key"] = cover_key
    out["is_empty"] = not (tracks or moments or diary_n or listen_days or ded_n)
    if full:
        out["songs"] = [_track_dict(db, t, current_user.id) for t in tracks]
        out["highlights"] = highlights[:12]
    return out


@router.get("/{space_id}/recap/{month}")
def get_recap(
    space_id: int,
    month: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """The full, playable recap for one calendar month (YYYY-MM)."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    y, m = _parse_month(month)
    return _recap_for(db, space, current_user, y, m, full=True)


@router.get("/{space_id}/recaps")
def list_recaps(
    space_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Months (last ~12) that have any shared content, newest first, plus
    `latest_ready` = the most recent FINISHED month with content (what the
    dashboard card offers to open)."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    now = datetime.now(timezone.utc)
    cur_key = f"{now.year:04d}-{now.month:02d}"
    recaps = []
    y, m = now.year, now.month
    for i in range(0, 13):
        yy, mm = y, m - i
        while mm <= 0:
            mm += 12
            yy -= 1
        rec = _recap_for(db, space, current_user, yy, mm, full=False)
        if not rec["is_empty"]:
            recaps.append({
                "month": rec["month"],
                "label": rec["label"],
                "cover_ref": rec["cover_ref"],
                "cover_ref_key": rec.get("cover_ref_key"),
                "numbers": rec["numbers"],
            })
    latest_ready = next((r for r in recaps if r["month"] != cur_key), None)
    return {"recaps": recaps, "latest_ready": latest_ready}


# ── Dedications — a song sent as a feeling ───────────────────────────────────
class _DedicationBody(BaseModel):
    track_title: str
    track_artist: Optional[str] = None
    track_ref: Optional[str] = None
    mood: Optional[str] = None
    note: Optional[str] = None
    voice_note_url: Optional[str] = None
    voice_note_url_key: Optional[str] = None  # 🔒 address-with-key, sealed


_VALID_CAPSULE_MODES = {"message", "sync_listen"}


def _capsule_dict(db: Session, c: LoveCapsule, current_user_id: int) -> dict:
    """A love capsule. While locked (now < unlock_at) the CONTENT is withheld —
    both partners see only the countdown, the mode and who sent it. Once the
    unlock time passes the song + message + media are revealed."""
    now = datetime.now(timezone.utc)
    ua = c.unlock_at
    # Treat a naive stored time as UTC so the comparison never throws.
    if ua is not None and ua.tzinfo is None:
        ua = ua.replace(tzinfo=timezone.utc)
    locked = ua is not None and now < ua
    creator = db.query(User).filter(User.id == c.created_by).first()
    out = {
        "id": c.id,
        "created_by": c.created_by,
        "creator": {
            "username": creator.username if creator else None,
            "avatar_url": creator.avatar_url if creator else None,
        } if creator else None,
        "mine": c.created_by == current_user_id,
        "mode": c.mode,
        "unlock_at": ua.isoformat() if ua else None,
        "created_at": c.created_at.isoformat() if c.created_at else None,
        "locked": bool(locked),
        "opened": c.opened_at is not None,
        "opened_at": c.opened_at.isoformat() if c.opened_at else None,
    }
    # The creator may always see what they sealed (a peek before the moment);
    # the partner stays fully locked until unlock_at.
    if locked and c.created_by == current_user_id:
        out["preview"] = True
    if not locked or c.created_by == current_user_id:
        out.update({
            "track_title": c.track_title,
            "track_artist": c.track_artist,
            "track_ref": c.track_ref,
            "message": c.message,
            "media_url": c.media_url,
        })
    return out


def _capsules_for(db: Session, space: RelationshipSpace,
                  current_user_id: int) -> list:
    pk, _partner = _bond_pair_key(space, current_user_id)
    if pk is None:
        return []
    rows = (
        db.query(LoveCapsule)
        .filter(LoveCapsule.pair_key == pk)
        .order_by(LoveCapsule.unlock_at.asc())
        .all()
    )
    return [_capsule_dict(db, c, current_user_id) for c in rows]


def _notify_capsule(space: RelationshipSpace, from_user: User,
                    partner_id: Optional[int], c: LoveCapsule) -> None:
    """Tell the partner a capsule is waiting. The content stays sealed until it
    unlocks — the ping just says a countdown has started."""
    if not partner_id:
        return
    who = from_user.username or "Someone"
    line = f"{who} sealed a love capsule for you 💌"
    try:
        safe_notify_user(partner_id, {
            "type": "space_capsule",
            "data": {
                "space_id": space.id,
                "capsule_id": c.id,
                "from_id": from_user.id,
                "from_username": who,
                "mode": c.mode,
                "unlock_at": c.unlock_at.isoformat() if c.unlock_at else None,
                "line": line,
            },
        })
    except Exception:
        pass
    if send_push_to_user is not None:
        try:
            send_push_to_user(partner_id, {
                "type": "space_capsule",
                "title": "A love capsule 💌",
                "body": line,
                "from_id": str(from_user.id),  # → phone-book name on the phone
                "from_name": from_user.username or "",
            })
        except Exception:
            pass


def _dedication_dict(db: Session, d: Dedication, current_user_id: int) -> dict:
    sender = db.get(User, d.from_user_id) if d.from_user_id else None
    return {
        "id": d.id,
        "from_id": d.from_user_id,
        "from_username": sender.username if sender else None,
        "mine": d.from_user_id == current_user_id,
        "track_title": d.track_title,
        "track_artist": d.track_artist,
        "track_ref": d.track_ref,
        "mood": d.mood,
        "note": d.note,
        "voice_note_url": d.voice_note_url,
        "voice_note_url_key": getattr(d, "voice_note_url_key", None),
        "opened": d.opened_at is not None,
        "opened_at": d.opened_at.isoformat() if d.opened_at else None,
        "created_at": d.created_at.isoformat() if d.created_at else None,
    }


def _dedications_for(db: Session, space: RelationshipSpace,
                     current_user_id: int) -> list:
    pk, _partner = _bond_pair_key(space, current_user_id)
    if pk is None:
        return []
    rows = (
        db.query(Dedication)
        .filter(Dedication.pair_key == pk)
        .order_by(Dedication.id.desc())
        .all()
    )
    return [_dedication_dict(db, d, current_user_id) for d in rows]


def _notify_dedication(space: RelationshipSpace, from_user: User,
                       partner_id: Optional[int], d: Dedication) -> None:
    if not partner_id:
        return
    who = from_user.username or "Someone"
    mood = (d.mood or "").strip()
    line = (f"{who} dedicated '{d.track_title}' to you"
            + (f" · {mood}" if mood else "") + " 💝")
    try:
        safe_notify_user(partner_id, {
            "type": "dedication_received",
            "data": {
                "space_id": space.id,
                "dedication_id": d.id,
                "from_id": from_user.id,
                "from_username": who,
                "track_title": d.track_title,
                "mood": d.mood,
                "line": line,
            },
        })
    except Exception:
        pass
    try:
        _push(partner_id, "A dedication 💝", line, "dedication_received",
              actor_id=from_user.id, actor_name=who)
    except Exception:
        pass


@router.get("/{space_id}/dedications")
def list_dedications(
    space_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Every dedication in this bond (sent + received), newest first."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    return {"dedications": _dedications_for(db, space, current_user.id)}


@router.post("/{space_id}/dedications")
def create_dedication(
    space_id: int,
    payload: _DedicationBody,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Dedicate a song to the partner — a mood + a line + (optionally) a voice
    note. Delivered as an event (one nudge) and auto-added to the soundtrack."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        raise HTTPException(
            status_code=400, detail="This space has no partner yet")
    title = (payload.track_title or "").strip()
    if not title:
        raise HTTPException(
            status_code=400, detail="A dedication needs a song")
    space_quota.check_room(
        db, _bond_space_ids(db, space, current_user.id), pk,
        current_user.id, payload.voice_note_url)
    artist = (payload.track_artist or "").strip() or None
    d = Dedication(
        pair_key=pk,
        from_user_id=current_user.id,
        track_title=title[:200],
        track_artist=(artist[:200] if artist else None),
        track_ref=((payload.track_ref or "").strip() or None),
        mood=(((payload.mood or "").strip())[:60] or None),
        note=(_fit((payload.note or "").strip(), 500) or None),
        voice_note_url=((payload.voice_note_url or "").strip() or None),
        voice_note_url_key=(_sealed_or_none(payload.voice_note_url_key)
                            if payload.voice_note_url else None),
    )
    db.add(d)
    db.commit()
    db.refresh(d)
    # The dedicated song lands in the soundtrack, memo'd with the note/mood.
    memo = d.note or (f"{d.mood} 💝" if d.mood else "A dedication 💝")
    _upsert_soundtrack_track(
        db, pk, current_user.id, d.track_title, d.track_artist, d.track_ref,
        source="dedication", memo=memo)
    _notify_dedication(space, current_user,
                       _active_partner(db, space, current_user.id), d)
    return _dedication_dict(db, d, current_user.id)


@router.post("/{space_id}/dedications/{dedication_id}/open")
def open_dedication(
    space_id: int,
    dedication_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Mark a received dedication as opened (first open only)."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, _partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        raise HTTPException(status_code=404, detail="Dedication not found")
    d = db.query(Dedication).filter(
        Dedication.id == dedication_id,
        Dedication.pair_key == pk,
    ).first()
    if not d:
        raise HTTPException(status_code=404, detail="Dedication not found")
    if d.from_user_id != current_user.id and d.opened_at is None:
        d.opened_at = datetime.now(timezone.utc)
        db.commit()
        db.refresh(d)
    return _dedication_dict(db, d, current_user.id)


@router.get("/{space_id}/capsules")
def list_capsules(
    space_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Every love capsule in this bond — locked (countdown) and opened."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    return {"capsules": _capsules_for(db, space, current_user.id)}


@router.post("/{space_id}/capsules")
def create_capsule(
    space_id: int,
    payload: _LoveCapsuleBody,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Seal a song + message to unlock at a chosen time. The partner gets one
    gentle ping that a countdown has started; the content stays sealed until
    unlock_at."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        raise HTTPException(
            status_code=400, detail="This space has no partner yet")
    try:
        ua = datetime.fromisoformat(
            (payload.unlock_at or "").replace("Z", "+00:00"))
    except Exception:
        raise HTTPException(status_code=400, detail="Invalid unlock time")
    if ua.tzinfo is None:
        ua = ua.replace(tzinfo=timezone.utc)
    if ua <= datetime.now(timezone.utc):
        raise HTTPException(
            status_code=400, detail="Unlock time must be in the future")
    mode = (payload.mode or "message").strip().lower()
    if mode not in _VALID_CAPSULE_MODES:
        mode = "message"
    title = (payload.track_title or "").strip() or None
    message = (payload.message or "").strip() or None
    if not title and not message:
        raise HTTPException(
            status_code=400, detail="A capsule needs a song or a message")
    space_quota.check_room(
        db, _bond_space_ids(db, space, current_user.id), pk,
        current_user.id, payload.media_url)
    c = LoveCapsule(
        pair_key=pk,
        created_by=current_user.id,
        track_title=(title[:200] if title else None),
        track_artist=(((payload.track_artist or "").strip())[:200] or None),
        track_ref=((payload.track_ref or "").strip() or None),
        message=(_fit(message, 2000) if message else None),
        media_url=((payload.media_url or "").strip() or None),
        unlock_at=ua,
        mode=mode,
    )
    db.add(c)
    db.commit()
    db.refresh(c)
    _notify_capsule(space, current_user,
                    _active_partner(db, space, current_user.id), c)
    return _capsule_dict(db, c, current_user.id)


@router.post("/{space_id}/capsules/{capsule_id}/open")
def open_capsule(
    space_id: int,
    capsule_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Open a capsule once it has unlocked. Refuses while still locked; stamps
    opened_at on the first open."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, _partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        raise HTTPException(status_code=404, detail="Capsule not found")
    c = db.query(LoveCapsule).filter(
        LoveCapsule.id == capsule_id,
        LoveCapsule.pair_key == pk,
    ).first()
    if not c:
        raise HTTPException(status_code=404, detail="Capsule not found")
    ua = c.unlock_at
    if ua is not None and ua.tzinfo is None:
        ua = ua.replace(tzinfo=timezone.utc)
    if ua is not None and datetime.now(timezone.utc) < ua:
        raise HTTPException(status_code=403, detail="This capsule is still sealed")
    if c.opened_at is None:
        c.opened_at = datetime.now(timezone.utc)
        db.commit()
        db.refresh(c)
    return _capsule_dict(db, c, current_user.id)


@router.delete("/{space_id}/capsules/{capsule_id}")
def delete_capsule(
    space_id: int,
    capsule_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Cancel a capsule. Only the creator can, and only while it is still
    sealed (once it has unlocked it belongs to the moment)."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, _partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        raise HTTPException(status_code=404, detail="Capsule not found")
    c = db.query(LoveCapsule).filter(
        LoveCapsule.id == capsule_id,
        LoveCapsule.pair_key == pk,
    ).first()
    if not c:
        raise HTTPException(status_code=404, detail="Capsule not found")
    if c.created_by != current_user.id:
        raise HTTPException(
            status_code=403, detail="Only the sender can cancel a capsule")
    ua = c.unlock_at
    if ua is not None and ua.tzinfo is None:
        ua = ua.replace(tzinfo=timezone.utc)
    if ua is not None and datetime.now(timezone.utc) >= ua:
        raise HTTPException(
            status_code=400, detail="This capsule has already unlocked")
    db.delete(c)
    db.commit()
    return {"ok": True}


@router.get("/{space_id}/diary")
def get_diary(
    space_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """The shared diary for this bond — both partners' entries (memories + plans),
    plans-first ordered soonest-upcoming."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    return {"entries": _diary_for(db, space, current_user.id)}


@router.post("/{space_id}/diary")
def add_diary_entry(
    space_id: int,
    payload: _DiaryBody,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Write a diary entry. Shared across the bond via pair_key so the partner
    sees it too, and notifies them so the notebook feels co-authored."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        raise HTTPException(
            status_code=400,
            detail="This space has no partner to share a diary with")
    body = (payload.body or "").strip()
    if not body:
        raise HTTPException(status_code=400, detail="A diary entry needs some text")
    kind = (payload.kind or "memory").strip().lower()
    if kind not in _VALID_DIARY_KINDS:
        kind = "memory"
    title = (payload.title or "").strip() or None
    plan_date = _parse_plan_date(payload.plan_date) if kind == "plan" else None
    pinned = bool(payload.pinned) and kind == "plan"
    # Optional link back to the kept moment this memory expands on. Only honour
    # a source moment that actually belongs to this bond (same pair_key), so a
    # client can't point a diary entry at someone else's moment.
    src_id = payload.source_moment_id
    src_thumb = (payload.source_thumb or "").strip() or None
    if src_id is not None:
        moment = (
            db.query(PinnedMoment)
            .filter(PinnedMoment.id == src_id)
            .first()
        )
        same_bond = False
        if moment is not None:
            msp = (
                db.query(RelationshipSpace)
                .filter(RelationshipSpace.id == moment.space_id)
                .first()
            )
            if msp is not None:
                mpk, _ = _bond_pair_key(msp, msp.owner_id)
                same_bond = mpk is not None and mpk == pk
        if not same_bond:
            src_id = None
            src_thumb = None
    else:
        src_thumb = None
    entry = DiaryEntry(
        pair_key=pk,
        author_id=current_user.id,
        kind=kind,
        title=_fit(title, 200) if title else None,
        body=_fit(body, 4000),
        plan_date=plan_date,
        pinned=pinned,
        font=((payload.font or "").strip().lower()[:24] or None),
        source_moment_id=src_id,
        source_thumb=src_thumb[:1024] if src_thumb else None,
    )
    db.add(entry)
    db.commit()
    db.refresh(entry)
    _notify_partner_diary(db, space, current_user, entry)
    return _diary_dict(db, entry, current_user.id)


@router.patch("/{space_id}/diary/{entry_id}")
def edit_diary_entry(
    space_id: int,
    entry_id: int,
    payload: _DiaryEditBody,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Edit a diary entry. A MEMORY carries its author's unique touch, so only
    its author may edit it — the partner can react and comment, but not rewrite
    someone else's memory. PLANS stay jointly editable (a plan involves both).
    Only provided fields change; `plan_date` may be cleared with an empty
    string, and `pinned`/`plan_date` only apply to plans."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        raise HTTPException(status_code=404, detail="Entry not found")
    entry = db.query(DiaryEntry).filter(
        DiaryEntry.id == entry_id,
        DiaryEntry.pair_key == pk,
    ).first()
    if not entry:
        raise HTTPException(status_code=404, detail="Entry not found")
    # Only the author may edit their own memory (plans are jointly editable).
    if entry.kind == "memory" and entry.author_id and \
            entry.author_id != current_user.id:
        raise HTTPException(
            status_code=403,
            detail="Only the author can edit their memory")
    if payload.kind is not None:
        k = payload.kind.strip().lower()
        if k in _VALID_DIARY_KINDS:
            entry.kind = k
    if payload.title is not None:
        t = payload.title.strip()
        entry.title = _fit(t, 200) if t else None
    if payload.body is not None:
        b = payload.body.strip()
        if b:
            entry.body = _fit(b, 4000)
    if payload.plan_date is not None:
        entry.plan_date = _parse_plan_date(payload.plan_date)
    if payload.pinned is not None:
        entry.pinned = bool(payload.pinned)
    if payload.font is not None:
        entry.font = (payload.font.strip().lower()[:24] or None)
    # A memory can't carry a plan date or a pin.
    if entry.kind != "plan":
        entry.plan_date = None
        entry.pinned = False
    entry.updated_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(entry)
    # Push the change to the partner's open page so an edit (reworded text, a new
    # font…) shows up instantly, without them having to pull-to-refresh. Silent.
    _notify_partner_diary(db, space, current_user, entry, action="updated")
    return _diary_dict(db, entry, current_user.id)


@router.delete("/{space_id}/diary/{entry_id}")
def delete_diary_entry(
    space_id: int,
    entry_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Remove a diary entry. Only the author may delete their own MEMORY (you
    can't erase your partner's memory); PLANS remain jointly removable. Scoped
    by pair_key so you can only touch your own bond's diary."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        raise HTTPException(status_code=404, detail="Entry not found")
    entry = db.query(DiaryEntry).filter(
        DiaryEntry.id == entry_id,
        DiaryEntry.pair_key == pk,
    ).first()
    if not entry:
        raise HTTPException(status_code=404, detail="Entry not found")
    if entry.kind == "memory" and entry.author_id and \
            entry.author_id != current_user.id:
        raise HTTPException(
            status_code=403,
            detail="Only the author can delete their memory")
    # Snapshot the fields the notifier needs into a DETACHED stand-in BEFORE the
    # row is deleted — the real instance is expired after delete/commit.
    _removed = DiaryEntry(
        id=entry.id,
        kind=entry.kind,
        title=entry.title,
        plan_date=entry.plan_date,
        pinned=entry.pinned,
    )
    db.delete(entry)
    db.commit()
    # Tell the partner's open page it's gone so it disappears live (silent).
    _notify_partner_diary(db, space, current_user, _removed, action="removed")
    return {"ok": True}


def _diary_entry_or_404(db: Session, pk: str, entry_id: int) -> DiaryEntry:
    entry = db.query(DiaryEntry).filter(
        DiaryEntry.id == entry_id,
        DiaryEntry.pair_key == pk,
    ).first()
    if not entry:
        raise HTTPException(status_code=404, detail="Entry not found")
    return entry


@router.post("/{space_id}/diary/{entry_id}/react")
def react_diary_entry(
    space_id: int,
    entry_id: int,
    payload: _DiaryReactBody,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Toggle an emoji reaction on a diary entry for the current user. Adding the
    same emoji again removes it; a user may hold several distinct emojis. Either
    partner can react, author or not. Returns the refreshed entry."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        raise HTTPException(status_code=404, detail="Entry not found")
    entry = _diary_entry_or_404(db, pk, entry_id)
    emoji = _reaction_emoji(payload.emoji)
    existing = db.query(DiaryReaction).filter(
        DiaryReaction.entry_id == entry.id,
        DiaryReaction.user_id == current_user.id,
        DiaryReaction.emoji == emoji,
    ).first()
    added = existing is None
    if existing:
        db.delete(existing)
    else:
        db.add(DiaryReaction(
            entry_id=entry.id, user_id=current_user.id, emoji=emoji))
    db.commit()
    # A gentle push to the AUTHOR when they're away (new reactions only).
    if added and entry.author_id and int(entry.author_id) != current_user.id \
            and _active_partner(db, space, current_user.id):
        try:
            who = current_user.username or "Your partner"
            title = _said(entry.title).strip()
            e = f" {_said(emoji)}" if _said(emoji) else ""
            _push(int(entry.author_id), "Our Diary 💞",
                  f"{who} reacted{e} to “{title}”" if title
                  else f"{who} reacted{e} to your memory",
                  "space_diary_react", actor_id=current_user.id,
                  actor_name=who)
        except Exception:
            pass
    # Live-nudge the partner so an open Our Space page / memory updates without
    # a manual refresh (no push — reactions are lightweight). Accepted bonds
    # only.
    if partner and _active_partner(db, space, current_user.id):
        try:
            safe_notify_user(partner, {
                "type": "space_diary_react",
                "data": {
                    "space_id": space.id,
                    "entry_id": entry.id,
                    "from_id": current_user.id,
                    "emoji": emoji,
                },
            })
        except Exception:
            pass
    return _diary_dict(db, entry, current_user.id)


@router.get("/{space_id}/diary/{entry_id}/comments")
def get_diary_comments(
    space_id: int,
    entry_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """The comment thread under one diary entry, oldest-first."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        raise HTTPException(status_code=404, detail="Entry not found")
    entry = _diary_entry_or_404(db, pk, entry_id)
    rows = (
        db.query(DiaryComment)
        .filter(DiaryComment.entry_id == entry.id)
        .order_by(DiaryComment.id.asc())
        .all()
    )
    return {"comments": [_comment_dict(db, c, current_user.id) for c in rows]}


@router.post("/{space_id}/diary/{entry_id}/comments")
def add_diary_comment(
    space_id: int,
    entry_id: int,
    payload: _DiaryCommentBody,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Add a comment to a diary entry's thread. Shared across the bond; notifies
    the partner so the conversation feels live."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        raise HTTPException(status_code=404, detail="Entry not found")
    entry = _diary_entry_or_404(db, pk, entry_id)
    body = (payload.body or "").strip()
    if not body:
        raise HTTPException(status_code=400, detail="A comment needs some text")
    comment = DiaryComment(
        entry_id=entry.id, author_id=current_user.id, body=_fit(body, 2000))
    db.add(comment)
    db.commit()
    db.refresh(comment)
    # Best-effort ping to the partner.
    if partner and _active_partner(db, space, current_user.id):
        who = current_user.username or "Someone"
        title = _said(entry.title).strip()
        line = (f"{who} commented on “{title}”"
                if title else f"{who} commented in your diary")
        try:
            safe_notify_user(partner, {
                "type": "space_diary_comment",
                "data": {
                    "space_id": space.id,
                    "entry_id": entry.id,
                    "from_id": current_user.id,
                    "from_username": who,
                    "line": line,
                },
            })
        except Exception:
            pass
        if send_push_to_user is not None:
            try:
                send_push_to_user(partner, {
                    "type": "space_diary_comment",
                    "title": "Our Diary 💬",
                    "body": line,
                    "from_id": str(current_user.id),  # → phone-book name on the phone
                    "from_name": current_user.username or "",
                })
            except Exception:
                pass
    return _comment_dict(db, comment, current_user.id)


@router.delete("/{space_id}/diary/{entry_id}/comments/{comment_id}")
def delete_diary_comment(
    space_id: int,
    entry_id: int,
    comment_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Delete a comment. Only its own author may remove it."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        raise HTTPException(status_code=404, detail="Comment not found")
    entry = _diary_entry_or_404(db, pk, entry_id)
    comment = db.query(DiaryComment).filter(
        DiaryComment.id == comment_id,
        DiaryComment.entry_id == entry.id,
    ).first()
    if not comment:
        raise HTTPException(status_code=404, detail="Comment not found")
    if comment.author_id != current_user.id:
        raise HTTPException(
            status_code=403, detail="You can only delete your own comment")
    db.delete(comment)
    db.commit()
    return {"ok": True}


@router.patch("/{space_id}/diary/{entry_id}/comments/{comment_id}")
def edit_diary_comment(
    space_id: int,
    entry_id: int,
    comment_id: int,
    payload: _DiaryCommentBody,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Edit a comment. Only its own author may change it."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    pk, partner = _bond_pair_key(space, current_user.id)
    if pk is None:
        raise HTTPException(status_code=404, detail="Comment not found")
    entry = _diary_entry_or_404(db, pk, entry_id)
    comment = db.query(DiaryComment).filter(
        DiaryComment.id == comment_id,
        DiaryComment.entry_id == entry.id,
    ).first()
    if not comment:
        raise HTTPException(status_code=404, detail="Comment not found")
    if comment.author_id != current_user.id:
        raise HTTPException(
            status_code=403, detail="You can only edit your own comment")
    body = (payload.body or "").strip()
    if not body:
        raise HTTPException(status_code=400, detail="A comment needs some text")
    comment.body = _fit(body, 2000)
    db.commit()
    db.refresh(comment)
    return _comment_dict(db, comment, current_user.id)


class _MomentRefBody(BaseModel):
    ref: str
    ref_key: Optional[str] = None


@router.patch("/{space_id}/moments/{moment_id}/ref")
def heal_moment_ref(
    space_id: int,
    moment_id: int,
    payload: _MomentRefBody,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Self-heal a kept moment: replace its `ref` with a self-contained copy
    (e.g. a kept heart's snapshot once the original chat message is gone).
    Either partner may heal — moments are shared across the bond — but only
    the ref changes; kind / author / caption stay as they were."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    ids = _bond_space_ids(db, space, current_user.id)
    moment = db.query(PinnedMoment).filter(
        PinnedMoment.id == moment_id,
        PinnedMoment.space_id.in_(ids),
    ).first()
    if moment is None:
        raise HTTPException(status_code=404, detail="Moment not found")
    ref = (payload.ref or "").strip()
    if not ref or len(ref) > 20000:
        raise HTTPException(status_code=400, detail="Bad ref")
    moment.ref = ref
    if payload.ref_key is not None:
        moment.ref_key = _sealed_or_none(payload.ref_key)
    db.commit()
    db.refresh(moment)
    return _moment_dict(db, moment, current_user.id)


@router.delete("/{space_id}/moments/{moment_id}")
def delete_moment(
    space_id: int,
    moment_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    space = _owned_space_or_404(db, space_id, current_user.id)
    q = db.query(PinnedMoment).filter(
        PinnedMoment.id == moment_id,
        PinnedMoment.space_id == space.id,
    )
    m = q.first()
    # 🔒 Its sealed address-with-key back to the app, so the opened copy
    # leaves the device too.
    out = {"ok": True, "ref": m.ref if m else None,
           "ref_key": getattr(m, "ref_key", None) if m else None}
    q.delete(synchronize_session=False)
    db.commit()
    return out


# ── Keep a chat moment into Our Space (resolve the bond by partner) ───────────
# The chat screen knows the partner's user id but not the Space id, so these two
# endpoints resolve the caller's owned bond Space with that partner. They let a
# message be "kept" as a PinnedMoment straight from a chat bubble without the
# client having to load the Space first.
@router.get("/with/{partner_id}")
def bond_with(
    partner_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Is the caller bonded (Our Space) with `partner_id`? Returns the caller's
    own Space id for that bond so the chat can deep-link and keep moments."""
    space = _space_owned_with(db, current_user.id, partner_id)
    return {
        "bonded": space is not None,
        "space_id": space.id if space else None,
        "space_name": space.name if space else None,
    }


@router.post("/with/{partner_id}/moments")
def add_moment_with(
    partner_id: int,
    payload: schemas.MomentCreate,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Keep a chat message as a PinnedMoment in the caller's bond Space with
    `partner_id`. 409 when the two aren't bonded yet (nothing to keep it in)."""
    space = _space_owned_with(db, current_user.id, partner_id)
    if space is None:
        raise HTTPException(
            status_code=409,
            detail="Bond in Our Space first to keep moments together.",
        )
    kind = (payload.kind or "").strip().lower()
    if kind not in _VALID_MOMENT_KINDS:
        raise HTTPException(status_code=400, detail="Unknown moment kind")
    space_quota.check_room(
        db, _bond_space_ids(db, space, current_user.id),
        _bond_pair_key(space, current_user.id)[0], current_user.id,
        payload.ref)
    moment = PinnedMoment(
        space_id=space.id,
        author_id=current_user.id,
        kind=kind,
        ref=(payload.ref or None),
        ref_key=_sealed_or_none(getattr(payload, "ref_key", None)),
        caption=(payload.caption or None),
    )
    db.add(moment)
    db.commit()
    db.refresh(moment)
    _notify_partner_moment(db, space, current_user, moment)
    out = _moment_dict(db, moment, current_user.id)
    out["space_id"] = space.id
    return out


def current_user_plan(user: User) -> str:
    """The user's plan tier ('free' | 'together'), read from the entitlement on
    the User row. A dev/trial toggle (routers/plan.py) sets it today; a real
    billing webhook will set the same field later, so this hook never changes."""
    import billing
    return billing.tier_of(user)


# ── Custom photo background (per-user) ────────────────────────────────────────
def _sealed_or_none(v):
    """A sealed address-with-key ("🔒s1.…"), or nothing."""
    v = (v or "").strip()
    if not v.startswith("🔒s1.") or len(v) > 4000:
        return None
    return v


@router.post("/{space_id}/background")
def set_space_background(
    space_id: int,
    file: UploadFile = File(...),
    key: Optional[str] = Form(None),
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Set (or replace) the caller's custom photo background for their Our Space
    view. Per-user: changes only the requester's own Space row. The image is
    stored as a MediaAsset and background_url points at it."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    data = file.file.read()
    if not data:
        raise HTTPException(status_code=400, detail="Empty image")
    if len(data) > 12 * 1024 * 1024:
        raise HTTPException(status_code=413, detail="Image too large (max 12 MB)")
    mime = file.content_type or "image/jpeg"
    # 🔒 A photo locked on the phone comes with its sealed address-with-key.
    sealed_key = _sealed_or_none(key)
    if sealed_key and mime == "application/x-aluta-sealed":
        pass
    elif not mime.startswith("image/"):
        raise HTTPException(status_code=400, detail="Not an image")
    else:
        sealed_key = None
    old = space.background_url
    asset_id = _uuid.uuid4().hex
    db.add(MediaAsset(
        id=asset_id, data=data, mime=mime,
        name=file.filename or asset_id, size=len(data),
        uploader_id=current_user.id,
    ))
    space.background_url = f"/attachments/{asset_id}"
    space.background_key = sealed_key
    db.commit()
    if old:
        frag = old.rsplit("/", 1)[-1]
        if frag:
            db.query(MediaAsset).filter(MediaAsset.id == frag).update(
                {MediaAsset.data: None, MediaAsset.obj: None}, synchronize_session=False)
            db.commit()
    db.refresh(space)
    return _space_full(db, space, current_user)


@router.delete("/{space_id}/background")
def clear_space_background(
    space_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Remove the caller's custom background → back to the default motif theme."""
    space = _owned_space_or_404(db, space_id, current_user.id)
    old = space.background_url
    space.background_url = None
    space.background_key = None
    db.commit()
    if old:
        frag = old.rsplit("/", 1)[-1]
        if frag:
            db.query(MediaAsset).filter(MediaAsset.id == frag).update(
                {MediaAsset.data: None, MediaAsset.obj: None}, synchronize_session=False)
            db.commit()
    db.refresh(space)
    return _space_full(db, space, current_user)


@router.post("/{space_id}/heartbeat")
def send_heartbeat(
    space_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    space = _owned_space_or_404(db, space_id, current_user.id)
    partner = _partner_id(space, current_user.id)
    if partner is None:
        raise HTTPException(status_code=400, detail="Not a 1:1 bond")
    if _active_partner(db, space, current_user.id) is None:
        raise HTTPException(
            status_code=409,
            detail="Heartbeats start once they accept your bond")
    now = datetime.now(timezone.utc)
    key = (current_user.id, partner)
    last = _HEARTBEAT_LAST.get(key)
    if last is not None and now - last < _HEARTBEAT_GAP:
        return {"sent": False, "retry_in": int((_HEARTBEAT_GAP - (now - last)).total_seconds()) + 1}
    _HEARTBEAT_LAST[key] = now
    name = current_user.username or "Someone"
    safe_notify_user(partner, {
        "type": "heartbeat_tap",
        "data": {"from_id": current_user.id, "from_name": name,
                 "at": now.isoformat()},
    })
    if send_push_to_user is not None:
        try:
            send_push_to_user(partner, {
                "type": "heartbeat_tap",
                "title": "\U0001F493 " + name,
                "body": f"{name} is thinking of you",
                "from_id": str(current_user.id),
                "from_name": name,
            })
        except Exception:
            pass
    return {"sent": True}
