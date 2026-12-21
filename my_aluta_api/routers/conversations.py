"""Group + DM conversation endpoints.

DMs continue to use the legacy /messages/{friend_id} routes unchanged; these
routes are additive and power groups (and a unified conversation list). Receipts
are WhatsApp-style via per-member pointers (see crud_conversations).
"""
import re
from datetime import datetime
from typing import List, Optional

from fastapi import (APIRouter, BackgroundTasks, Depends, HTTPException, Query,
                     Request)
from sqlalchemy.orm import Session

import crud
import crud_conversations as cc
import net_grades
import schemas
from database import get_db
from models import User, Conversation, ConversationMember, Message
from .users import get_current_user
from .messages import sent_from
from websocket_manager import safe_notify_user, safe_broadcast_users
from push import send_push_to_user
import hearts
import e2ee_msgs

router = APIRouter(prefix="/conversations", tags=["Conversations"])


# ── Serialization helpers ─────────────────────────────────────────────────────

def _serialize(msg: Message) -> dict:
    data = schemas.MessageWithSender.model_validate(msg).model_dump()
    for k, v in list(data.items()):
        if isinstance(v, datetime):
            data[k] = v.isoformat()
    # `sender` is a nested UserOut; make sure any datetime inside is stringified.
    if isinstance(data.get("sender"), dict):
        for sk, sv in list(data["sender"].items()):
            if isinstance(sv, datetime):
                data["sender"][sk] = sv.isoformat()
    return data


class _People:
    """The members of several conversations and who they are, read together
    (looking up each member alone made a group list hundreds of reads)."""

    def __init__(self, db: Session, conv_ids: list, me: int):
        self.members: dict = {}
        ids = set()
        rows = (
            db.query(ConversationMember)
            .filter(ConversationMember.conversation_id.in_(conv_ids))
            .order_by(ConversationMember.id)
            .all()
        ) if conv_ids else []
        for m in rows:
            self.members.setdefault(m.conversation_id, []).append(m)
            ids.add(m.user_id)
        self.users = {
            u.id: u for u in db.query(User).filter(User.id.in_(ids)).all()
        } if ids else {}
        self.friends = crud._get_friend_ids(db, me)
        self.hidden = crud.hidden_phones(db, me)


def _conversation_out(db: Session, conv: Conversation, me: int,
                      people: Optional[_People] = None) -> schemas.ConversationOut:
    people = people or _People(db, [conv.id], me)
    members = people.members.get(conv.id, [])
    member_outs: List[schemas.ConversationMemberOut] = []
    other_user: Optional[schemas.PublicUser] = None
    # Online dots only for my mutual friends (no block) — never strangers
    # who happen to share a group.
    _friends = people.friends
    my_role: Optional[str] = None
    for m in members:
        u = people.users.get(m.user_id)
        if u is None:
            continue
        shown_online = bool(crud.looks_online(u)
                            and (u.id == me or u.id in _friends))
        member_outs.append(
            schemas.ConversationMemberOut(
                user_id=u.id,
                username=u.username,
                avatar_url=u.avatar_url,
                phone=None if u.id in people.hidden else u.phone,
                is_online=shown_online,
                net_grade=(net_grades.grade_of(u.id)
                           if shown_online and u.id != me else None),
                role=m.role,
                delivered_up_to=m.last_delivered_message_id,
                read_up_to=m.last_read_message_id,
            )
        )
        if m.user_id == me:
            my_role = m.role
        elif not conv.is_group:
            other_user = schemas.PublicUser.model_validate(u)
            if u.id in people.hidden:
                other_user.phone = None
    last = cc.last_message(db, conv.id, viewer=me)
    return schemas.ConversationOut(
        id=conv.id,
        is_group=conv.is_group,
        title=conv.title,
        avatar_url=conv.avatar_url,
        created_by=conv.created_by,
        updated_at=conv.updated_at,
        created_at=getattr(conv, "created_at", None),
        members=member_outs,
        other_user=other_user,
        last_message=(crud.list_preview(last) if last else None),
        last_message_id=(last.id if last else None),
        last_sealed=(crud._sealed_preview(last, me)
                     if last is not None and not conv.is_group
                     # 🔒 A sealed group message: its sealed content (the
                     # app opens it with the group's key for the preview).
                     else _group_sealed_preview(last)),
        last_timestamp=(last.timestamp if last else None),
        last_sender_id=(last.sender_id if last else None),
        unread_count=cc.unread_count(db, conv.id, me),
        my_role=my_role,
        admins_only=bool(getattr(conv, "admins_only", False)),
        share_history=bool(getattr(conv, "share_history", False)),
    )


def _group_sealed_preview(msg):
    """A group chat's last message, sealed, as the app needs it to preview it
    itself (None when it isn't sealed)."""
    import json as _json
    from e2ee_msgs import scope_sealed
    if msg is None or getattr(msg, "is_deleted", False) or not scope_sealed(msg):
        return None
    if (msg.message_type or "") == "heart":
        return None  # a secret heart never previews its note
    if len(msg.content) > 8000:
        return None
    return _json.dumps({"id": msg.id, "content": msg.content,
                        "message_type": msg.message_type or "text"},
                       separators=(",", ":"))


def _addable(db: Session, me: int, ids) -> list:
    """Who I may put in a group: only people in my own circle, and never
    across a block (either way). Anyone else's id is quietly skipped — a
    stranger can't be pulled into a group by guessing their id."""
    import crud
    # (More than a group could ever hold: refused before any lookups.)
    if len(ids or []) > cc.GROUP_MAX_MEMBERS:
        raise HTTPException(status_code=400, detail=cc.GROUP_FULL)
    friends = crud._get_friend_ids(db, me)
    out = []
    for raw in ids or []:
        try:
            uid = int(raw)
        except (TypeError, ValueError):
            continue
        if uid == me or uid not in friends or uid in out:
            continue
        if crud.blocked_either(db, me, uid):
            continue
        out.append(uid)
    return out


def _require_member(db: Session, cid: int, me: int) -> Conversation:
    conv = cc.get_conversation(db, cid)
    if not conv or not cc.is_member(db, cid, me):
        raise HTTPException(status_code=404, detail="Conversation not found")
    return conv


# ── List / create ─────────────────────────────────────────────────────────────

@router.get("", response_model=List[schemas.ConversationOut])
def list_conversations(
    db: Session = Depends(get_db), current_user: User = Depends(get_current_user)
):
    convs = cc.conversations_for_user(db, current_user.id)
    people = _People(db, [c.id for c in convs], current_user.id)
    return [_conversation_out(db, c, current_user.id, people) for c in convs]


_ATTACHMENT_ID = re.compile(r"attachments/([0-9A-Za-z_-]+)")


def _check_group_meta(db: Session, me: int, title, avatar_url, avatar_asset,
                      conv) -> None:
    """A group's name in sane size (a sealed one is longer than its words),
    and a NEW group photo only from an attachment its setter uploaded — the
    photo's attachment becomes viewable by every member, so it must never
    name someone else's file."""
    t = (title or "").strip()
    if t.startswith("🔒s1.") and len(t) > 200 * 6 + 200:
        raise HTTPException(status_code=413, detail="Too long")
    if len(avatar_url or "") > 4000 or len(avatar_asset or "") > 400:
        raise HTTPException(status_code=413, detail="Too long")
    from models import MediaAsset
    now = " ".join(x or "" for x in (
        getattr(conv, "avatar_url", None), getattr(conv, "avatar_asset", None)))
    for v in (avatar_asset, avatar_url):
        v = (v or "").strip()
        if not v or v.startswith("🔒s1."):
            continue  # (sealed: its attachment is named in avatar_asset)
        for aid in _ATTACHMENT_ID.findall(v):
            if aid in now:
                continue  # unchanged (sealed again for new members)
            a = db.query(MediaAsset).filter(MediaAsset.id == aid).first()
            if a is not None and a.uploader_id not in (None, me):
                raise HTTPException(status_code=403,
                                    detail="Not your picture")


@router.post("/group", response_model=schemas.ConversationOut)
def create_group(
    payload: schemas.GroupCreate,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    _check_group_meta(db, current_user.id, payload.title, payload.avatar_url,
                      None, None)
    if not (payload.title or "").strip():
        raise HTTPException(status_code=400, detail="Group needs a name")
    conv = cc.create_group(
        db, current_user.id, payload.title,
        _addable(db, current_user.id, payload.member_ids), payload.avatar_url
    )
    # Tell the other members they've been added to a new group.
    safe_broadcast_users(
        cc.member_ids(db, conv.id),
        {"type": "conversation_created", "conversation_id": conv.id},
        exclude=current_user.id,
    )
    return _conversation_out(db, conv, current_user.id)


@router.get("/{cid}", response_model=schemas.ConversationOut)
def get_one(
    cid: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    conv = _require_member(db, cid, current_user.id)
    return _conversation_out(db, conv, current_user.id)


@router.get("/{cid}/call")
def get_call_state(
    cid: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Whether a GROUP call is live in this conversation right now. The client
    polls this when a group opens so a member who missed or declined the ring
    still sees a 'call in progress · Join' banner and can reconnect."""
    conv = _require_member(db, cid, current_user.id)
    # Import here to avoid a circular import at module load.
    from websocket_routes import _group_rooms
    participants = _group_rooms.get(cid) or set()
    title = getattr(conv, "title", None) or "Group call"
    return {
        "active": len(participants) > 0,
        "count": len(participants),
        "title": title,
    }


# ── Messages ───────────────────────────────────────────────────────────────────

@router.post("/{cid}/cached")
def ack_conversation_cached(
    cid: int,
    up_to: int = Query(...),
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """A device POSTs here after it persists this conversation's history
    locally; the server records the cached pointer and purges messages every
    member now holds (store-and-forward)."""
    _require_member(db, cid, current_user.id)
    cc.mark_cached_up_to(db, cid, current_user.id, up_to)
    cc.purge_cached_conversation(db, cid)
    return {"ok": True}


@router.get("/{cid}/messages", response_model=List[schemas.MessageWithSender])
def get_messages(
    cid: int,
    request: Request,
    skip: int = 0,
    limit: int = 20,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    _require_member(db, cid, current_user.id)
    # Store-and-forward: drop content of messages every member has cached
    # (inert until the /cached acks arrive). Best-effort.
    cc.purge_cached_conversation(db, cid)
    mine = cc.get_member(db, cid, current_user.id)
    conv = cc.get_conversation(db, cid)
    # A group that shares its history with new members: their phones get
    # the older keys from a member's phone, so those messages stay.
    hide_from = (None if getattr(conv, "share_history", False)
                 else getattr(mine, "joined_at", None))
    msgs = cc.get_messages(
        db, cid, skip, limit, joined_at=hide_from,
        granted=(cc.granted_scopes(db, cid, current_user.id)
                 if hide_from is not None else ()))
    # Per-reader visibility: a message hidden from its receiver (sent across
    # a block) or deleted-for-me never shows to me here either.
    me = current_user.id
    msgs = [
        m for m in msgs
        if not ((m.sender_id != me and m.visible_to_receiver is False)
                or (m.sender_id == me and m.visible_to_sender is False))
    ]
    # Fetching = delivered on this device; advance our delivered pointer and let
    # the other members' sent-message ticks catch up.
    top = cc.latest_message_id(db, cid)
    if top and cc.mark_delivered_up_to(db, cid, current_user.id, top):
        safe_broadcast_users(
            cc.member_ids(db, cid),
            {
                "type": "conversation_receipts",
                "conversation_id": cid,
                "user_id": current_user.id,
                "delivered_up_to": top,
            },
            exclude=current_user.id,
        )
    # A heart meant for another member arrives locked (no note, no file).
    out = [hearts.redact(_serialize(m), current_user.id) for m in msgs]
    # 🔒 An Aluta that can't open sealed group messages: a note, not code.
    if not e2ee_msgs.reads_sealed_groups(db, current_user.id, request):
        out = [e2ee_msgs.for_old_app(d) for d in out]
    return out


@router.post("/{cid}/messages", response_model=schemas.MessageWithSender)
def send_message(
    cid: int,
    payload: schemas.GroupMessageCreate,
    background: BackgroundTasks,
    request: Request,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    conv = _require_member(db, cid, current_user.id)
    if (conv.is_group and getattr(conv, "admins_only", False)
            and not cc.is_admin(db, cid, current_user.id)):
        raise HTTPException(status_code=403,
                            detail="Only admins can send messages in this group")
    if (payload.message_type or "") == "poll" and not conv.is_group:
        raise HTTPException(status_code=400, detail="Polls are for groups")
    # 🔒 Sealed with a big group's key that has moved on (members changed):
    # never stored — the phone takes the new key and sends again.
    if conv.is_group:
        import e2ee_scope
        sealed_poll = None
        try:
            import json as _json
            pj = getattr(payload, "poll", None)
            pj = _json.loads(pj) if isinstance(pj, str) else pj
            sealed_poll = pj.get("sealed") if isinstance(pj, dict) else None
        except Exception:  # noqa: BLE001
            pass
        hf = getattr(payload, "heart_for", None)
        if e2ee_scope.stale_group_key(
                db, cid, payload.content, sealed_poll,
                pair=((current_user.id, int(hf)) if hf else None)):
            raise HTTPException(status_code=409, detail="key_moved_on")
    # 🔒 A 1:1 conversation follows the same block rule as /messages/: I
    # blocked them → unblock first; they blocked me → kept for me, never
    # delivered (no socket, no push, hidden from them).
    they_blocked = False
    if not conv.is_group:
        others = [u for u in cc.member_ids(db, cid) if int(u) != current_user.id]
        if others:
            i_blocked, they_blocked = crud.block_state(
                db, current_user.id, int(others[0]))
            if i_blocked:
                raise HTTPException(status_code=403,
                                    detail="Unblock them to send a message")
    try:
        msg = cc.add_message(db, cid, current_user.id, payload)
    except ValueError as e:
        raise HTTPException(status_code=422, detail=str(e))
    if they_blocked:
        try:
            msg.visible_to_receiver = False
            db.commit()
            db.refresh(msg)
        except Exception:
            db.rollback()
        validated = schemas.MessageWithSender.model_validate(msg)
        safe_notify_user(current_user.id,
                         sent_from(request, _serialize(msg)))
        return validated
    validated = schemas.MessageWithSender.model_validate(msg)
    serialized = _serialize(msg)
    members = cc.member_ids(db, cid)
    if getattr(msg, "heart_for", None):
        # A heart for one member: each copy is cut to what that member may see
        # (an older Aluta: the "update" note, never the lock's code).
        sealed = (msg.content or "").startswith(e2ee_msgs.SCOPE_PREFIX)
        hold = e2ee_msgs.old_readers(db, members) if sealed else set()
        for uid in members:
            if int(uid) != int(current_user.id):
                safe_notify_user(int(uid), {
                    "type": "new_message",
                    "data": hearts.redact(serialized, uid),
                    **({"_seal_old": [int(uid)] if int(uid) in hold else []}
                       if sealed else {}),
                })
    else:
        # 🔒 Members whose Aluta can't open sealed group messages: their old
        # app's sockets get the note instead of the lock's code.
        # (Each socket decides by its own build — compat.py.)
        sealed = (msg.content or "").startswith(e2ee_msgs.SCOPE_PREFIX)
        old = (sorted(e2ee_msgs.old_readers(
                   db, [u for u in members if int(u) != current_user.id]))
               if sealed else [])
        safe_broadcast_users(
            members, {"type": "new_message", "data": serialized,
                      **({"_seal_old": old} if sealed else {})},
            exclude=current_user.id,
        )
    safe_notify_user(current_user.id, sent_from(request, serialized))
    # Best-effort push to the other members.
    preview = crud.list_preview(msg)
    is_group = bool(conv.is_group)
    # Resolve the @-mention set: everyone (minus sender) for "@all", otherwise
    # the tagged ids intersected with real members.
    member_set = {int(u) for u in members}
    mention_all = bool(getattr(payload, "mention_all", False))
    if mention_all:
        mentioned = {u for u in member_set if u != current_user.id}
    else:
        mentioned = set()
        for u in (getattr(payload, "mentions", None) or []):
            try:
                u = int(u)
            except (TypeError, ValueError):
                continue
            if u in member_set and u != current_user.id:
                mentioned.add(u)
    if mentioned:
        # Tell tagged members live so the client can badge/highlight the thread.
        safe_broadcast_users(
            list(mentioned),
            {
                "type": "mention",
                "conversation_id": cid,
                "message_id": msg.id,
                "sender_id": current_user.id,
                "sender_name": (current_user.username or ""),
                "sender_phone": (getattr(current_user, "phone", None) or ""),
                "group_title": (conv.title or "") if is_group else "",
                "all": mention_all,
            },
            exclude=current_user.id,
        )
    from websocket_manager import is_viewing
    import message_meta
    album_quiet = message_meta.album_followup(db, msg)
    for uid in members:
        if uid == current_user.id:
            continue
        is_mention = int(uid) in mentioned
        # Skip members already viewing this thread (the client suppresses a
        # push for the open thread anyway — they can see the tag in place).
        if is_viewing(int(uid), f"grp:{cid}"):
            continue
        gt = (conv.title or "") if is_group else ""
        # (A push is at most 4 KB: a plain name is cut for it; a sealed one
        # too long to ride along is left out — the phone names the group.)
        if gt.startswith("🔒s1."):
            gt = gt if len(gt) <= 200 * 6 + 200 else ""
        else:
            gt = gt[:200]
        # The body stays the message preview; the client builds the
        # "X mentioned you: …" line from type/mentioned (fcm_service.dart).
        body = preview
        background.add_task(
            send_push_to_user,
            int(uid),
            {
                "type": "mention" if is_mention else "new_message",
                # A 1:1 thread reads as a DM on the phone (one bundle per
                # person), never as a nameless "group".
                "conversation_id": str(cid) if is_group else "",
                "sender_id": str(current_user.id),
                "sender_name": (current_user.username or "New message"),
                "group_title": gt,
                "message_id": str(msg.id),
                "body": body,
                # 🔒 A sealed group message: the phone opens it with the
                # group's key for the banner (only when it fits a push).
                **({"sealed_body": msg.content}
                   if (msg.content or "").startswith("🔒s1.")
                   # (with the group's name: the budget a sealed 1:1 has)
                   and len(msg.content) + len(gt.encode())
                   <= e2ee_msgs.PUSH_BUDGET
                   and (msg.message_type or "") != "heart" else {}),
                "mentioned": "1" if is_mention else "0",
                "mention_all": "1" if (is_mention and mention_all) else "0",
                # An album rings once: its later photos arrive without sound.
                **({"quiet": "1"}
                   if album_quiet and not is_mention else {}),
            },
        )
    return validated


@router.patch("/{cid}/read")
def mark_read(
    cid: int,
    payload: Optional[schemas.ReadUpTo] = None,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    _require_member(db, cid, current_user.id)
    up_to = (
        payload.message_id
        if (payload and payload.message_id)
        else cc.latest_message_id(db, cid)
    )
    if up_to and cc.mark_read_up_to(db, cid, current_user.id, up_to):
        members = cc.member_ids(db, cid)
        conv = cc.get_conversation(db, cid)
        if conv is not None and not conv.is_group:
            # A 1:1 across a block: my reading is nothing they get told.
            members = [u for u in members
                       if not crud.blocked_either(db, current_user.id, int(u))]
        safe_broadcast_users(
            members,
            {
                "type": "conversation_receipts",
                "conversation_id": cid,
                "user_id": current_user.id,
                "read_up_to": up_to,
            },
            exclude=current_user.id,
        )
    return {"read_up_to": up_to}


@router.get("/{cid}/messages/{mid}/seen", response_model=List[schemas.SeenByEntry])
def message_seen_by(
    cid: int,
    mid: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    _require_member(db, cid, current_user.id)
    return cc.seen_by(db, cid, mid, exclude_user=current_user.id)


# exclude_none: `opened` only travels for a secret heart. Apps up to 1.0.17
# took the key's mere presence to mean "heart" and showed every message as
# opened by nobody — leaving it out fixes their book card too.
@router.get("/{cid}/messages/{mid}/info", response_model=schemas.MessageInfoOut,
            response_model_exclude_none=True)
def message_info(
    cid: int,
    mid: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """WhatsApp-style message info: who has read / received / not-yet-received a
    message. Excludes the message's own sender from every bucket."""
    _require_member(db, cid, current_user.id)
    msg = (
        db.query(Message)
        .filter(Message.id == mid, Message.conversation_id == cid)
        .first()
    )
    if not msg:
        raise HTTPException(status_code=404, detail="Message not found")
    return cc.message_info(db, cid, mid, msg.sender_id)


# ── Membership admin ───────────────────────────────────────────────────────────

@router.post("/{cid}/members")
def add_members(
    cid: int,
    payload: schemas.AddMembers,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    conv = _require_member(db, cid, current_user.id)
    if not conv.is_group:
        raise HTTPException(status_code=400, detail="Not a group")
    if not cc.is_admin(db, cid, current_user.id):
        raise HTTPException(status_code=403, detail="Only admins can add members")
    added = cc.add_members(
        db, cid, _addable(db, current_user.id, payload.user_ids))
    if added:
        safe_broadcast_users(
            cc.member_ids(db, cid),
            {"type": "conversation_updated", "conversation_id": cid},
        )
        for uid in added:
            safe_notify_user(
                int(uid), {"type": "conversation_created", "conversation_id": cid}
            )
    return {"added": added}


@router.delete("/{cid}/members/{uid}")
def remove_member(
    cid: int,
    uid: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    conv = _require_member(db, cid, current_user.id)
    if not conv.is_group:
        raise HTTPException(status_code=400, detail="Not a group")
    # Leaving (removing yourself) is always allowed; removing others needs admin.
    if uid != current_user.id and not cc.is_admin(db, cid, current_user.id):
        raise HTTPException(status_code=403, detail="Only admins can remove members")
    targets = cc.member_ids(db, cid)
    cc.remove_member(db, cid, uid)
    safe_broadcast_users(
        targets, {"type": "conversation_updated", "conversation_id": cid}
    )
    return {"removed": uid}


@router.post("/{cid}/leave")
def leave(
    cid: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    _require_member(db, cid, current_user.id)
    targets = cc.member_ids(db, cid)
    cc.remove_member(db, cid, current_user.id)
    safe_broadcast_users(
        targets, {"type": "conversation_updated", "conversation_id": cid}
    )
    return {"left": cid}


@router.patch("/{cid}", response_model=schemas.ConversationOut)
def update_group(
    cid: int,
    payload: schemas.RenameGroup,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    conv = _require_member(db, cid, current_user.id)
    if not conv.is_group:
        raise HTTPException(status_code=400, detail="Not a group")
    if not cc.is_admin(db, cid, current_user.id):
        raise HTTPException(status_code=403, detail="Only admins can edit the group")
    _check_group_meta(db, current_user.id, payload.title, payload.avatar_url,
                      payload.avatar_asset, conv)
    import e2ee_scope
    if e2ee_scope.stale_group_key(db, cid, payload.title, payload.avatar_url):
        raise HTTPException(status_code=409, detail="key_moved_on")
    cc.update_group(db, cid, title=payload.title, avatar_url=payload.avatar_url,
                    admins_only=payload.admins_only,
                    share_history=payload.share_history,
                    avatar_asset=payload.avatar_asset)
    conv = cc.get_conversation(db, cid)
    safe_broadcast_users(
        cc.member_ids(db, cid),
        {"type": "conversation_updated", "conversation_id": cid,
         "admins_only": bool(conv.admins_only),
         "share_history": bool(getattr(conv, "share_history", False))},
    )
    return _conversation_out(db, conv, current_user.id)


@router.patch("/{cid}/members/{uid}/role", response_model=schemas.ConversationOut)
def set_member_role(
    cid: int,
    uid: int,
    payload: schemas.RoleUpdate,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Make a member an admin, or step an admin down (yourself included) —
    admins only, and a group always keeps at least one admin."""
    conv = _require_member(db, cid, current_user.id)
    if not conv.is_group:
        raise HTTPException(status_code=400, detail="Not a group")
    if not cc.is_admin(db, cid, current_user.id):
        raise HTTPException(status_code=403, detail="Only admins can change roles")
    role = (payload.role or "").strip().lower()
    if role not in ("admin", "member"):
        raise HTTPException(status_code=422, detail="role must be admin or member")
    m = cc.get_member(db, cid, uid)
    if not m:
        raise HTTPException(status_code=404, detail="Not a member")
    if role == "member" and m.role == "admin":
        admins = (
            db.query(ConversationMember)
            .filter(ConversationMember.conversation_id == cid,
                    ConversationMember.role == "admin")
            .count()
        )
        if admins <= 1:
            raise HTTPException(status_code=400,
                                detail="A group needs at least one admin")
    m.role = role
    db.commit()
    safe_broadcast_users(
        cc.member_ids(db, cid),
        {"type": "conversation_updated", "conversation_id": cid},
    )
    return _conversation_out(db, conv, current_user.id)


@router.post("/{cid}/messages/{mid}/countdown")
def start_poll_countdown(
    cid: int,
    mid: int,
    payload: schemas.PollCountdown,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """The member who started a jam starts (or restarts) its countdown — e.g.
    when it's been sitting and the rest of the group is offline."""
    from polls import start_countdown
    _require_member(db, cid, current_user.id)
    msg = (
        db.query(Message)
        .filter(Message.id == mid, Message.conversation_id == cid)
        .with_for_update()
        .first()
    )
    if not msg or msg.is_deleted or (msg.message_type or "") != "poll":
        raise HTTPException(status_code=404, detail="Poll not found")
    if int(msg.sender_id or 0) != int(current_user.id):
        raise HTTPException(status_code=403,
                            detail="Only who started the jam can set its timer")
    try:
        poll = start_countdown(msg, payload.minutes)
    except ValueError as e:
        raise HTTPException(status_code=422, detail=str(e))
    db.commit()
    safe_broadcast_users(
        cc.member_ids(db, cid),
        {"type": "poll_updated", "conversation_id": cid,
         "message_id": mid, "poll": poll},
    )
    # Members whose Aluta is in the background hear it too: "🗳️ Vote closes
    # in 2 min" — so the jam feels alive off-screen. (An app in front ignores
    # the push; a member who muted the group stays quiet.)
    try:
        conv = db.query(Conversation).filter(Conversation.id == cid).first()
        gtitle = ((conv.title if conv else None) or "Your group")
        if not gtitle.startswith("🔒s1."):  # (a sealed name stays whole)
            gtitle = gtitle[:80]
        # (The poll here is its JSON text; a sealed one has no readable
        # question — the app says just "Vote closes in …".)
        from polls import load as _load_poll
        q = str(_load_poll(msg).get("q") or "")[:120]
        mins = int(payload.minutes or 2)
        for uid in cc.member_ids(db, cid):
            if int(uid) == int(current_user.id):
                continue
            try:
                send_push_to_user(int(uid), {
                    "type": "jam_countdown",
                    "conversation_id": str(cid),
                    "group_title": gtitle,
                    "message_id": str(mid),
                    "minutes": str(mins),
                    "question": q,
                    "from_id": str(current_user.id),
                    "from_name": current_user.username or "Someone",
                })
            except Exception:
                pass
    except Exception:
        pass
    return {"message_id": mid, "poll": poll}


@router.post("/{cid}/messages/{mid}/vote")
def vote_poll(
    cid: int,
    mid: int,
    payload: schemas.PollVote,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Cast / change / retract ([]) my vote. Any member may vote, even in an
    admins-only group."""
    from polls import apply_vote
    _require_member(db, cid, current_user.id)
    msg = (
        db.query(Message)
        .filter(Message.id == mid, Message.conversation_id == cid)
        .with_for_update()  # two voters at once must not overwrite each other
        .first()
    )
    if not msg or msg.is_deleted or (msg.message_type or "") != "poll":
        raise HTTPException(status_code=404, detail="Poll not found")
    try:
        poll = apply_vote(msg, current_user.id, payload.options)
    except ValueError as e:
        raise HTTPException(status_code=422, detail=str(e))
    db.commit()
    safe_broadcast_users(
        cc.member_ids(db, cid),
        {"type": "poll_updated", "conversation_id": cid,
         "message_id": mid, "poll": poll},
    )
    return {"message_id": mid, "poll": poll}
