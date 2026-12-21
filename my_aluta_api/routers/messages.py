from fastapi import APIRouter, Depends, HTTPException, Query, BackgroundTasks, Request
from sqlalchemy.orm import Session
from typing import List, Optional
from sqlalchemy import func
import re
import crud, schemas
from database import get_db
from models import User, Message
from .users import get_current_user
from datetime import datetime, timedelta, timezone
from websocket_manager import safe_notify_user
from push import send_push_to_user
import crud_conversations
import e2ee_msgs
import message_meta
import hearts

router = APIRouter(
    prefix="/messages",
    tags=["Messages"]
)

# How long after posting a text message it can still be edited. Past this, the
# edit endpoint returns 403 and the client hides the Edit action.
EDIT_WINDOW = timedelta(hours=1)

# ── Store-and-forward purge (server keeps almost nothing) ─────────────────────
# Once a DM message has been DELIVERED to the recipient (their device fetched
# and cached it) and is older than this grace, the server drops its text + media
# bytes, keeping only a lightweight tombstone (purged=True). Undelivered messages
# are held until the TTL floor, then dropped. Each device keeps its own copy.
# (Superseded) Store-and-forward purge is now ACK-based and lives in
# crud_conversations.purge_cached_conversation — a message is dropped only once
# EVERY member's device has cached it (see the /cached endpoints below).
@router.post("/{peer_id}/cached")
def ack_dm_cached(
    peer_id: int,
    up_to: int = Query(...),
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """A device POSTs here after it persists this DM's history locally; the
    server records the cached pointer and purges what both devices now hold."""
    # Only an existing thread — acking never creates one (that would make a
    # stranger "share a chat" with whoever's id was typed in).
    conv = crud_conversations.find_dm_conversation(db, current_user.id, peer_id)
    if conv:
        crud_conversations.mark_cached_up_to(db, conv.id, current_user.id, up_to)
        crud_conversations.purge_cached_conversation(db, conv.id)
    return {"ok": True}


# 🔒 General: User and friend helper routes
@router.get("/users/all", response_model=List[schemas.PublicUser], operation_id="messages_get_all_users")
def get_users(db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    return crud.public_users(
        db, current_user.id, crud.get_all_users(db, current_user.id))

@router.get("/friends/unread_counts", response_model=List[schemas.FriendWithUnread], operation_id="messages_get_friends_unread_counts")
def get_friends_with_unread_counts(db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    return crud.get_friends_with_unread_counts(db, current_user.id)


# In messages.py: replace all WebSocket sends with _serialize_event

from websocket_manager import safe_notify_user
from datetime import datetime

# Helper to serialize messages for WebSocket
def serialize_message(msg):
    data = msg.model_dump()  # Schema object to dict
    for key, value in data.items():
        if isinstance(value, datetime):
            data[key] = value.isoformat()
    return data


def sent_from(request, data) -> dict:
    """The message_sent event, naming the install that sent it so that
    install skips it (its own send lands with the reply) while the
    sender's OTHER devices show it at once. Only the sender's own sockets
    get this, and only the id their own install sent."""
    ev = {"type": "message_sent", "data": data}
    try:
        raw = (request.headers.get("x-aluta-install") or "").strip() \
            if request is not None else ""
        if re.match(r"^[A-Za-z0-9_-]{16,64}$", raw):
            ev["from_install"] = raw
    except Exception:
        pass
    return ev


def _access_ids(db, msg) -> list:
    """User ids allowed to see/act on a message: a DM's two parties, or a
    group's members. Lets group members react/edit/delete/pin (not just the
    sender/receiver)."""
    if getattr(msg, "conversation_id", None):
        conv = crud_conversations.get_conversation(db, msg.conversation_id)
        if conv and conv.is_group:
            return crud_conversations.member_ids(db, msg.conversation_id)
    ids = []
    if msg.sender_id:
        ids.append(msg.sender_id)
    # A DM hidden from its receiver (sent while blocked, or deleted for
    # them) is not theirs to see, react to or be told about.
    if msg.receiver_id and getattr(msg, "visible_to_receiver", True) is not False:
        ids.append(msg.receiver_id)
    return ids


def _fanout_others(db, msg, me: int, event: dict, include_self: bool = False):
    """Notify everyone who can see the message except the actor (works for both
    DMs — the other party — and groups — every other member). With
    include_self the actor's own sockets get it too, so their OTHER devices
    (phone + computer) follow at once instead of waiting for a fetch."""
    data = event.get("data")
    # 🔒 A sealed group message (edited, pinned…): an older Aluta's sockets
    # get the "update Aluta" note, never the lock's code.
    sealed = bool(getattr(msg, "conversation_id", None)) and \
        (getattr(msg, "content", None) or "").startswith(e2ee_msgs.SCOPE_PREFIX)
    ids = _access_ids(db, msg)
    old = e2ee_msgs.old_readers(db, ids) if sealed else set()
    for uid in ids:
        if uid != me or include_self:
            # A group heart meant for someone else goes out locked.
            ev = ({**event, "data": hearts.redact(data, uid)}
                  if isinstance(data, dict) else event)
            if sealed:  # (each socket decides by its build — compat.py)
                ev = {**ev, "_seal_old": [int(uid)] if int(uid) in old
                      else []}
            safe_notify_user(int(uid), ev)

def _seal_check(message, sender_id: int) -> None:
    """🔒 Sealed words (e2ee_msgs.py): content stays empty and each device
    gets its own encrypted copy. 1:1 text, 1:1 secret hearts (their note;
    a heart's photo / song file follows with media) and 1:1 photos, videos,
    voice notes and files whose bytes were locked on the phone (their key,
    name and caption are inside the sealed copy) — anything else is
    refused rather than sent half-sealed."""
    if not message.e2ee:
        message.envelopes = None
        return
    if message.e2ee != e2ee_msgs.VERSION or not message.receiver_id:
        raise HTTPException(status_code=400, detail="Unsupported encryption")
    kind = (message.message_type or "text")
    if message.content or kind not in (("text", "heart") + e2ee_msgs.MEDIA_KINDS
                                       + e2ee_msgs.CARD_KINDS):
        raise HTTPException(status_code=400,
                            detail="Only text and hearts can be sealed for now")
    if kind in e2ee_msgs.MEDIA_KINDS:
        if not message.media_url:
            raise HTTPException(status_code=400, detail="Sealed media needs its file")
        # The real name and type are inside the sealed copy.
        message.media_name = "sealed"
        message.media_mime = e2ee_msgs.SEALED_MEDIA_MIME
    if kind in ("text",) + e2ee_msgs.CARD_KINDS and (
            message.heart_mood or message.unlock_at or message.media_url):
        raise HTTPException(status_code=400,
                            detail="Only text and hearts can be sealed for now")
    message.envelopes = e2ee_msgs.clean(
        message.envelopes, [sender_id, int(message.receiver_id)],
        int(message.receiver_id))


# 1️⃣ SEND MESSAGE
@router.post("/", response_model=schemas.MessageWithSender)
def send_message(message: schemas.MessageCreate, background: BackgroundTasks, request: Request, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    # 🔒 Blocks hold here too (they used to stop nothing): if I blocked them I
    # must unblock first; if THEY blocked me the message is kept for me but
    # never reaches them — no socket, no push, hidden from their chat — the
    # quiet WhatsApp way (it simply stays "sent").
    i_blocked, they_blocked = (False, False)
    if message.receiver_id:
        i_blocked, they_blocked = crud.block_state(
            db, current_user.id, int(message.receiver_id))
    if i_blocked:
        raise HTTPException(status_code=403,
                            detail="Unblock them to send a message")
    # Never a stranger: a contact either way, or someone in a group with me.
    if message.receiver_id and not crud.may_reach(
            db, current_user.id, int(message.receiver_id)):
        raise HTTPException(status_code=403,
                            detail="You can only message people you know")
    _seal_check(message, current_user.id)
    db_message = crud.create_message(db, sender_id=current_user.id, message=message)
    if they_blocked:
        db_message.visible_to_receiver = False
        db.commit()
        db.refresh(db_message)
    validated_message = schemas.MessageWithSender.model_validate(db_message)
    serialized = serialize_message(validated_message)
    sent_event = sent_from(request, serialized)
    if they_blocked:
        safe_notify_user(current_user.id, sent_event)
        return validated_message

    # Notify receiver
    safe_notify_user(message.receiver_id, {"type": "new_message", "data": serialized})
    # Notify sender (all their devices; the sending one knows it by install)
    safe_notify_user(current_user.id, sent_event)

    # Push (best-effort, after the response) so the receiver is woken when their
    # app is backgrounded or closed and the WebSocket is dead. A short type +
    # sender + preview is enough for the client to build the local notification.
    # Skip the push if the recipient is actively viewing this exact DM in the
    # foreground — they're already reading it in-app (live WS delivery + tone),
    # so a banner would just be noise. Every other chat still gets pushed.
    from websocket_manager import is_viewing
    if not is_viewing(int(message.receiver_id), f"dm:{current_user.id}"):
        background.add_task(
            send_push_to_user,
            int(message.receiver_id),
            {
                "type": "new_message",
                "sender_id": str(current_user.id),
                "sender_name": current_user.username or "New message",
                "message_id": str(db_message.id),
                "body": crud.list_preview(db_message),
                # Lets the phone treat call / Listen Together logs specially
                # (e.g. a missed invite replaces the invite banner). NB:
                # 'message_type' is a RESERVED FCM key (push.py strips it), so
                # it travels as 'msg_kind'.
                "msg_kind": (db_message.message_type or "text"),
                # Sent while they sleep → the phone shows it without sound.
                # (So does a photo after the first of an album.)
                **({"quiet": "1"}
                   if '"quiet"' in (getattr(db_message, "meta", None) or "")
                   or message_meta.album_followup(db, db_message)
                   # a resend fills a message they already have a bubble for
                   or '"resent_of"' in (getattr(db_message, "meta", None) or "")
                   else {}),
                # Sealed text: the phone opens its own copy for the banner.
                **e2ee_msgs.push_fields(db_message, int(message.receiver_id)),
            },
        )

    # Harmony: a song shared with a BONDED partner flows into their soundtrack
    # (Our Playlist), de-duped, source=share — the "reminds me of you" feed.
    # (A sealed song's title is unreadable here: the sender's app adds it
    # itself — /messages/{id}/soundtrack — only for a bonded partner.)
    try:
        if ((db_message.message_type or "") == "song" and message.receiver_id
                and not db_message.e2ee):
            title = ((db_message.content or "").strip()
                     or (db_message.media_name or "").strip())
            _soundtrack_share(db, current_user.id, int(message.receiver_id),
                              title)
    except Exception:
        pass

    return validated_message


def _bonded(db: Session, a: int, b: int) -> bool:
    from models import BondRequest
    return db.query(BondRequest).filter(
        BondRequest.status == "accepted",
    ).filter(
        ((BondRequest.from_user_id == a) & (BondRequest.to_user_id == b))
        | ((BondRequest.from_user_id == b) & (BondRequest.to_user_id == a))
    ).first() is not None


def _soundtrack_share(db: Session, me: int, peer: int, title: str) -> bool:
    from bonding import pair_key, record_soundtrack_track
    title = (title or "").strip()[:200]
    if not title or not _bonded(db, me, peer):
        return False
    record_soundtrack_track(db, pair_key(me, peer), me, title, None,
                            source="share")
    return True


@router.post("/{message_id}/soundtrack")
def add_sealed_song_to_soundtrack(
    message_id: int,
    body: dict,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """🔒 A sealed song I sent to my bonded partner: my app tells the
    title (the server can't read it) so it joins Our Playlist, as an
    unsealed song does by itself. Only my own 1:1 song, only for a bond."""
    msg = db.query(Message).filter(Message.id == message_id).first()
    if (msg is None or msg.sender_id != current_user.id
            or (msg.message_type or "") != "song" or not msg.receiver_id):
        raise HTTPException(status_code=404, detail="Song not found")
    # Only a song that went sealed (a plain one joins by itself), told as it
    # goes — not any old song renamed later.
    ts = msg.timestamp
    if ts is not None and ts.tzinfo is None:
        ts = ts.replace(tzinfo=timezone.utc)
    if not msg.e2ee or ts is None or \
            datetime.now(timezone.utc) - ts > timedelta(hours=1):
        raise HTTPException(status_code=400, detail="Not a sealed song just sent")
    added = _soundtrack_share(db, current_user.id, int(msg.receiver_id),
                              str((body or {}).get("title") or ""))
    return {"ok": True, "added": added}


# 🌅 DELIVER AT THEIR MORNING — hold a DM until the friend's local 05:00 and
# release it when they first open Aluta (morning.py).
@router.post("/hold-morning")
def hold_for_morning(body: dict, db: Session = Depends(get_db),
                     current_user: User = Depends(get_current_user)):
    from models import HeldMessage
    import morning
    rid = int((body or {}).get("receiver_id") or 0)
    content = ((body or {}).get("content") or "").strip()
    e2ee = int((body or {}).get("e2ee") or 0) or None
    if rid <= 0 or rid == current_user.id or not (content or e2ee):
        raise HTTPException(status_code=400, detail="Nothing to hold")
    envelopes = None
    if e2ee:
        if e2ee != e2ee_msgs.VERSION:
            raise HTTPException(status_code=400,
                                detail="Unsupported encryption")
        content = ""
        envelopes = e2ee_msgs.clean((body or {}).get("envelopes"),
                                    [current_user.id, rid], rid)
    if len(content) > schemas.MAX_MESSAGE_TEXT:  # (as any message)
        raise HTTPException(status_code=400, detail="Too long")
    # Same block rule as sending now (release also checks at delivery time).
    if crud.block_state(db, current_user.id, rid)[0]:
        raise HTTPException(status_code=403,
                            detail="Unblock them to send a message")
    if not crud.may_reach(db, current_user.id, rid):
        raise HTTPException(status_code=403,
                            detail="You can only message people you know")
    off = morning.offset_for(db, rid)
    if morning.is_their_morning(off):
        # It's already morning there — no point waiting a whole day.
        row = HeldMessage(sender_id=current_user.id, receiver_id=rid,
                          content=content, e2ee=e2ee, envelopes=envelopes,
                          deliver_after=datetime.now(timezone.utc))
        db.add(row)
        db.commit()
        morning.release_for(rid)
        return {"sent_now": True}
    when = morning.next_morning_utc(off)
    row = HeldMessage(sender_id=current_user.id, receiver_id=rid,
                      content=content, e2ee=e2ee, envelopes=envelopes,
                      deliver_after=when)
    db.add(row)
    db.commit()
    db.refresh(row)
    return {"id": row.id, "content": row.content, "e2ee": bool(row.e2ee),
            "deliver_after": when.isoformat()}


@router.get("/held/{friend_id}")
def my_held_for(friend_id: int, db: Session = Depends(get_db),
                current_user: User = Depends(get_current_user)):
    """What I've written to {friend_id} that waits for their morning."""
    from models import HeldMessage
    rows = db.query(HeldMessage).filter(
        HeldMessage.sender_id == current_user.id,
        HeldMessage.receiver_id == friend_id).order_by(HeldMessage.id).all()
    out = []
    for r in rows:
        d = r.deliver_after
        if d is not None and d.tzinfo is None:
            d = d.replace(tzinfo=timezone.utc)
        out.append({"id": r.id, "content": r.content, "e2ee": bool(r.e2ee),
                    "deliver_after": d.isoformat() if d else None})
    return {"held": out}


@router.delete("/held/{held_id}")
def cancel_held(held_id: int, db: Session = Depends(get_db),
                current_user: User = Depends(get_current_user)):
    from models import HeldMessage
    row = db.query(HeldMessage).filter(
        HeldMessage.id == held_id,
        HeldMessage.sender_id == current_user.id).first()
    if row is None:
        raise HTTPException(status_code=404, detail="Already delivered")
    content, sealed = row.content, bool(row.e2ee)
    db.delete(row)
    db.commit()
    # A sealed hold's text lives only on the sender's phone.
    return {"cancelled": True, "content": content, "e2ee": sealed}


# 🔎 SEARCH MESSAGES (across the user's DMs + groups)
@router.get("/search")
def search_messages(
    request: Request,
    q: str = Query("", max_length=200),
    limit: int = 40,
    # Stage 2 filters (all optional):
    #  kind  — media (photos / videos / GIFs) · link · voice · song · file;
    #          with a kind the text may be empty (browse that kind).
    #  sender — "me" | "others"
    #  conversation_id / friend_id — only that chat
    #  since_days — only the last N days
    #  chat_kind — "group" (group chats only) | "dm" (direct chats only)
    #  since / until — a custom period: ISO-8601 instants (UTC if no zone),
    #          since inclusive, until exclusive; either may be left out
    kind: Optional[str] = None,
    sender: Optional[str] = None,
    conversation_id: Optional[int] = None,
    friend_id: Optional[int] = None,
    since_days: Optional[int] = None,
    chat_kind: Optional[str] = None,
    since: Optional[str] = None,
    until: Optional[str] = None,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Full-text-ish search over the current user's message content, across both
    DMs and the groups they belong to. Returns recent matches first, each
    enriched with enough context (DM friend, or group) for the client to open
    the right thread and jump to the message."""
    from sqlalchemy import or_
    from models import ConversationMember, Conversation

    from datetime import datetime, timedelta, timezone as _tz

    term = (q or "").strip()
    kind = (kind or "").strip().lower() or None
    if len(term) < 2 and kind is None:
        return []
    me = current_user.id
    conv_ids = [
        c for (c,) in db.query(ConversationMember.conversation_id)
        .filter(ConversationMember.user_id == me).all()
    ]
    cond = or_(Message.sender_id == me, Message.receiver_id == me)
    if conv_ids:
        cond = or_(cond, Message.conversation_id.in_(conv_ids))

    query = db.query(Message).filter(Message.is_deleted == False)  # noqa: E712
    if len(term) >= 2:
        # Text matches the words; a media message also by its file name.
        # (A sealed file's name is only "sealed" here — never match that;
        # the app searches its own opened copy.)
        # (A sealed group message's content is its sealed string: never
        # matched either.)
        query = query.filter(or_(
            ~func.coalesce(Message.content, "").startswith("🔒s1.")
            & Message.content.icontains(term, autoescape=True),
            (func.coalesce(Message.e2ee, 0) == 0)
            & (func.coalesce(Message.media_mime, "")
               != "application/x-aluta-sealed")
            & Message.media_name.icontains(term, autoescape=True),
        ))
    mime = func.coalesce(Message.media_mime, "")
    mtype = func.coalesce(Message.message_type, "text")
    if kind == "media":
        query = query.filter(or_(
            mtype.in_(["image", "gif", "sticker", "video"]),
            mime.like("image/%"), mime.like("video/%")))
    elif kind == "link":
        query = query.filter(or_(
            Message.content.icontains("http://"),
            Message.content.icontains("https://"),
            Message.content.icontains("www.")))
    elif kind == "voice":
        query = query.filter(mtype.in_(["audio", "voice"]))
    elif kind == "song":
        query = query.filter(mtype == "song")
    elif kind == "file":
        query = query.filter(mtype == "file").filter(
            ~mime.like("image/%")).filter(~mime.like("video/%"))
    if sender == "me":
        query = query.filter(Message.sender_id == me)
    elif sender == "others":
        query = query.filter(Message.sender_id != me)
    if conversation_id is not None:
        query = query.filter(Message.conversation_id == conversation_id)
    # A 1:1 chat may ALSO carry a conversation id (a two-member, non-group
    # Conversation) — so "group" means the conversation is_group, never just
    # "has a conversation id".
    group_ids = [
        c for (c,) in db.query(Conversation.id)
        .filter(Conversation.id.in_(conv_ids or [-1]))
        .filter(Conversation.is_group == True).all()  # noqa: E712
    ]
    not_group = or_(Message.conversation_id.is_(None),
                    ~Message.conversation_id.in_(group_ids or [-1]))
    if conversation_id is not None:
        pass  # (handled above)
    elif friend_id is not None:
        query = query.filter(not_group).filter(or_(
            (Message.sender_id == me) & (Message.receiver_id == friend_id),
            (Message.sender_id == friend_id) & (Message.receiver_id == me)))
    elif chat_kind == "group":
        query = query.filter(Message.conversation_id.in_(group_ids or [-1]))
    elif chat_kind == "dm":
        query = query.filter(not_group)
    if since_days:
        query = query.filter(Message.timestamp >= datetime.now(_tz.utc)
                             - timedelta(days=max(1, min(since_days, 3650))))

    def _instant(v: Optional[str]):
        if not v:
            return None
        try:
            d = datetime.fromisoformat(v.strip().replace("Z", "+00:00"))
        except ValueError:
            raise HTTPException(status_code=400, detail="Bad date")
        return d if d.tzinfo else d.replace(tzinfo=_tz.utc)

    t_from, t_to = _instant(since), _instant(until)
    if t_from is not None:
        query = query.filter(Message.timestamp >= t_from)
    if t_to is not None:
        query = query.filter(Message.timestamp < t_to)
    rows = (
        query
        # Only what I can see in the chat (not held back by a block, not
        # "deleted for me").
        .filter(crud_conversations._visible_to(me))
        # Secret hearts stay secret: never surface their notes in search.
        .filter((Message.message_type.is_(None)) | (Message.message_type != "heart"))
        .filter(cond)
        .order_by(Message.timestamp.desc())
        .limit(min(max(limit, 1), 100))
        .all()
    )

    conv_cache: dict = {}
    user_cache: dict = {}

    def _conv(cid):
        if cid is None:
            return None
        if cid not in conv_cache:
            conv_cache[cid] = (
                db.query(Conversation).filter(Conversation.id == cid).first()
            )
        return conv_cache[cid]

    def _user(uid):
        if uid is None:
            return ("", "")
        if uid not in user_cache:
            u = db.query(User).filter(User.id == uid).first()
            user_cache[uid] = (
                (u.username or "") if u else "",
                (u.avatar_url or "") if u else "",
            )
        return user_cache[uid]

    out = []
    for m in rows:
        c = _conv(m.conversation_id)
        is_group = bool(c and c.is_group)
        item = {
            "id": m.id,
            "content": m.content or "",
            "timestamp": m.timestamp.isoformat() if m.timestamp else None,
            "sender_id": m.sender_id,
            # The client ranks + groups: polls / jam lines go to "Activity",
            # and a group hit reads "Lorraine: …".
            "message_type": m.message_type or "text",
            "media_name": m.media_name or "",
            "media_mime": m.media_mime or "",
            "sender_name": _user(m.sender_id)[0],
            "is_group": is_group,
            "conversation_id": m.conversation_id,
        }
        if is_group:
            item["group_title"] = c.title or "Group"
            item["group_avatar"] = c.avatar_url or ""
        else:
            friend_id = m.receiver_id if m.sender_id == me else m.sender_id
            if friend_id is None:
                friend_id = m.sender_id if m.sender_id != me else m.receiver_id
            name, avatar = _user(friend_id)
            item["friend_id"] = friend_id
            item["friend_name"] = name
            item["friend_avatar"] = avatar
        out.append(item)
    # 🔒 An Aluta that can't open sealed group messages: a note, not code.
    if out and not e2ee_msgs.reads_sealed_groups(db, me, request):
        out = [e2ee_msgs.for_old_app(i) for i in out]
    return out

# 2️⃣ MESSAGE DELIVERED (auto when fetching messages)
@router.get("/{friend_id}/all_messages", response_model=List[schemas.MessageWithSender])
def get_all_messages_with_friend(friend_id: int, skip: int = 0, limit: int = 20, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    all_messages = crud.get_all_messages_with_friend(db, current_user.id, friend_id, skip, limit)
    updated_messages = []

    for msg in all_messages:
        if msg.receiver_id == current_user.id and not msg.delivered:
            msg.delivered = True
            updated_messages.append(msg)

    if updated_messages:
        db.commit()
        for msg in updated_messages:
            safe_notify_user(msg.sender_id, {
                "type": "message_delivered",
                "data": serialize_message(schemas.MessageWithSender.model_validate(msg))
            })

    return [schemas.MessageWithSender.model_validate(msg) for msg in all_messages]

# 3️⃣ MESSAGE READ
@router.patch("/{sender_id}/read")
def mark_messages_as_read(sender_id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    unread_messages = crud.get_unread_messages_with_friend(db, current_user.id, sender_id)
    updated_ids = []

    for msg in unread_messages:
        # NOTE: the mapped column is `is_read` — assigning `msg.read` set an
        # unmapped attribute that never persisted, so reads were lost and the
        # unread badge kept coming back. Set the real column.
        msg.is_read = True
        updated_ids.append(msg.id)

    if updated_ids:
        db.commit()
        safe_notify_user(sender_id, {
            "type": "messages_read",
            "data": {
                "message_ids": updated_ids,
                "reader_id": current_user.id
            }
        })

    return {"updated_count": len(updated_ids)}

# 4️⃣ MESSAGE DELETED
@router.delete("/{message_id}/delete")
def delete_single_message(message_id: int, delete_for_all: bool = Query(False), db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    message = db.query(Message).filter(Message.id == message_id).first()
    if not message:
        raise HTTPException(status_code=404, detail="Message not found")
    if current_user.id not in _access_ids(db, message):
        raise HTTPException(status_code=403, detail="Not authorized")

    if delete_for_all:
        if current_user.id != message.sender_id:
            raise HTTPException(status_code=403, detail="Only sender can delete for everyone")
        # Soft-delete: keep the row as a tombstone so both sides render
        # "This message was deleted" rather than the bubble silently vanishing.
        message.is_deleted = True
        message.content = ""
        message.message_type = "text"
        message.media_url = None
        message.media_name = None
        message.media_mime = None
        message.media_size = None
        message.media_duration = None
        message.meta = None
        message.reactions = None
        message.envelopes = None
        db.commit()
        _fanout_others(db, message, current_user.id, {
            "type": "message_deleted",
            "data": {
                "message_id": message_id,
                "deleted_for_all": True
            }
        }, include_self=True)
    else:
        if current_user.id == message.sender_id:
            message.visible_to_sender = False
        else:
            message.visible_to_receiver = False
        db.commit()

    return {"detail": "Message deleted"}

# 4️⃣.b REACT TO MESSAGE — toggle the current user's emoji (one per user).
@router.post("/{message_id}/react")
def react_to_message(
    message_id: int,
    background: BackgroundTasks,
    emoji: str = Query(...),
    mode: Optional[str] = Query(None),
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """mode=set puts this reaction (no toggle), mode=remove takes mine off
    whatever it is; without mode, the same emoji again toggles it off (an
    older Aluta). Set / remove can't be misread when this phone's view of
    my reaction is out of date (my other device changed it)."""
    import json
    message = db.query(Message).filter(Message.id == message_id).first()
    if not message:
        raise HTTPException(status_code=404, detail="Message not found")
    if current_user.id not in _access_ids(db, message):
        raise HTTPException(status_code=403, detail="Not authorized")
    if message.is_deleted:
        raise HTTPException(status_code=400, detail="Cannot react to a deleted message")
    # 🔒 A sealed reaction ("🔒s1.…", seal_reacts.dart): the emoji is locked
    # for the chat's people — the server keeps who reacted, never with what.
    # (A song reaction is "🎵 <title>", up to ~45 characters.)
    if not emoji or len(emoji) > (800 if emoji.startswith("🔒s1.") else 80):
        raise HTTPException(status_code=400, detail="Bad reaction")

    try:
        reactions = json.loads(message.reactions) if message.reactions else {}
    except Exception:
        reactions = {}
    key = str(current_user.id)
    # Same emoji again = remove (toggle); a different one replaces it.
    if mode == "remove":
        added = False
        if key not in reactions:  # none to take off
            return {"message_id": message_id, "reactions": message.reactions}
    elif mode == "set":
        added = reactions.get(key) != emoji
        if not added:  # already so: nothing changes, nobody is told
            return {"message_id": message_id, "reactions": message.reactions}
    else:
        added = reactions.get(key) != emoji
    # 🔒 A new sealed reaction in a group: sealed for its members as they
    # are now (taking one back resends the value as it was).
    if added and emoji.startswith("🔒s1.") and message.conversation_id:
        import e2ee_scope
        from models import Conversation
        conv = db.query(Conversation).filter(
            Conversation.id == message.conversation_id).first()
        if (conv is not None and conv.is_group
                and e2ee_scope.stale_group_key(db, conv.id, emoji)):
            raise HTTPException(status_code=409, detail="key_moved_on")
    if not added:
        reactions.pop(key, None)
    else:
        reactions[key] = emoji
    message.reactions = json.dumps(reactions) if reactions else None
    db.commit()

    _fanout_others(db, message, current_user.id, {
        "type": "message_reaction",
        "data": {"message_id": message_id, "reactions": message.reactions},
    }, include_self=True)

    # Tell the AUTHOR someone reacted (WhatsApp-style) — only when a reaction
    # is added (not removed), never for reacting to your own message, and not
    # while they're looking at that very chat (the bubble updates live).
    try:
        author = int(message.sender_id)
        if added and author != current_user.id and \
                not crud.blocked_either(db, current_user.id, author):
            from websocket_manager import is_viewing
            from models import Conversation
            conv = None
            if getattr(message, "conversation_id", None):
                conv = db.query(Conversation).filter(
                    Conversation.id == message.conversation_id).first()
            is_group = bool(conv and conv.is_group)
            where = (f"grp:{conv.id}" if is_group
                     else f"dm:{current_user.id}")
            if not is_viewing(author, where):
                background.add_task(send_push_to_user, author, {
                    "type": "reaction",
                    "sender_id": str(current_user.id),
                    "sender_name": current_user.username or "Someone",
                    "conversation_id": str(conv.id) if is_group else "",
                    "group_title": (conv.title or "") if is_group else "",
                    "message_id": str(message.id),
                    "emoji": emoji,
                    # Hearts stay secret; media shows its label.
                    "body": crud.list_preview(message)[:120],
                    # 🔒 Sealed: the author's phone fills in its own words.
                    **({"sealed": "1"}
                       if (getattr(message, "e2ee", None)
                           or (message.content or "").startswith("🔒s1."))
                       and (message.message_type or "text") != "heart"
                       else {}),
                })
    except Exception as e:  # noqa: BLE001
        print(f"[react] push skipped: {e}")
    return {"message_id": message_id, "reactions": message.reactions}


# 4️⃣.b PIN MESSAGE — either participant, for a chosen duration (hours).
@router.post("/{message_id}/pin", response_model=schemas.MessageWithSender)
def pin_message(
    message_id: int,
    hours: int = Query(24, ge=1, le=8760),  # 1 hour … 1 year
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    message = db.query(Message).filter(Message.id == message_id).first()
    if not message:
        raise HTTPException(status_code=404, detail="Message not found")
    if current_user.id not in _access_ids(db, message):
        raise HTTPException(status_code=403, detail="Not authorized")
    if message.is_deleted:
        raise HTTPException(status_code=400, detail="Cannot pin a deleted message")

    # One active pin per conversation: clear any other pins in this SAME thread
    # first (by conversation_id for groups, or the DM pair), so the banner always
    # reflects the newest pinned message.
    if getattr(message, "conversation_id", None):
        db.query(Message).filter(
            Message.conversation_id == message.conversation_id,
            Message.id != message_id,
            Message.pinned_until.isnot(None),
        ).update({Message.pinned_until: None}, synchronize_session=False)
    else:
        a, b = message.sender_id, message.receiver_id
        db.query(Message).filter(
            (((Message.sender_id == a) & (Message.receiver_id == b)) |
             ((Message.sender_id == b) & (Message.receiver_id == a))),
            Message.id != message_id,
            Message.pinned_until.isnot(None),
        ).update({Message.pinned_until: None}, synchronize_session=False)

    message.pinned_until = datetime.now(timezone.utc) + timedelta(hours=hours)
    db.commit()
    db.refresh(message)

    validated = schemas.MessageWithSender.model_validate(message)
    serialized = serialize_message(validated)
    _fanout_others(db, message, current_user.id,
                   {"type": "message_pinned", "data": serialized},
                   include_self=True)
    return validated


# 4️⃣.b UNPIN MESSAGE — either participant.
@router.post("/{message_id}/unpin", response_model=schemas.MessageWithSender)
def unpin_message(
    message_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    message = db.query(Message).filter(Message.id == message_id).first()
    if not message:
        raise HTTPException(status_code=404, detail="Message not found")
    if current_user.id not in _access_ids(db, message):
        raise HTTPException(status_code=403, detail="Not authorized")

    message.pinned_until = None
    db.commit()
    db.refresh(message)

    _fanout_others(db, message, current_user.id, {
        "type": "message_unpinned",
        "data": {"message_id": message_id},
    }, include_self=True)
    return schemas.MessageWithSender.model_validate(message)


# 4️⃣.c EDIT MESSAGE — sender only, text messages only.
@router.patch("/{message_id}/edit", response_model=schemas.MessageWithSender)
def edit_message(
    message_id: int,
    payload: schemas.MessageEdit,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    message = db.query(Message).filter(Message.id == message_id).first()
    if not message:
        raise HTTPException(status_code=404, detail="Message not found")
    if current_user.id != message.sender_id:
        raise HTTPException(status_code=403, detail="Only the sender can edit")
    if message.is_deleted:
        raise HTTPException(status_code=400, detail="Cannot edit a deleted message")
    if (message.message_type or "text") != "text":
        raise HTTPException(status_code=400, detail="Only text messages can be edited")
    # Editing is locked once a message is older than EDIT_WINDOW (WhatsApp-style).
    # Enforced server-side so the client's own gate can't be bypassed.
    ts = message.timestamp
    if ts is not None:
        if ts.tzinfo is None:
            ts = ts.replace(tzinfo=timezone.utc)
        if datetime.now(timezone.utc) - ts > EDIT_WINDOW:
            raise HTTPException(
                status_code=403,
                detail="This message is too old to edit",
            )

    if message.e2ee:
        # Sealed: the new text comes as new envelopes; devices re-open it
        # because the revision moved on.
        if not payload.envelopes or (payload.content or ""):
            raise HTTPException(status_code=400,
                                detail="A sealed message is edited sealed")
        message.envelopes = e2ee_msgs.clean(
            payload.envelopes, [message.sender_id, message.receiver_id],
            message.receiver_id)
        message.e2ee_rev = (message.e2ee_rev or 0) + 1
        message.content = ""
    else:
        new = payload.content or ""
        # 🔒 A sealed group message edited: sealed for its members now.
        if new.startswith("🔒s1.") and message.conversation_id:
            import e2ee_scope
            from models import Conversation
            conv = db.query(Conversation).filter(
                Conversation.id == message.conversation_id).first()
            if (conv is not None and conv.is_group
                    and e2ee_scope.stale_group_key(db, conv.id, new)):
                raise HTTPException(status_code=409, detail="key_moved_on")
        message.content = new
    message.edited = True
    db.commit()
    db.refresh(message)

    validated = schemas.MessageWithSender.model_validate(message)
    serialized = serialize_message(validated)
    _fanout_others(db, message, current_user.id,
                   {"type": "message_edited", "data": serialized},
                   include_self=True)
    return validated

# ❤️ SECRET HEARTS — opened receipt, timed unseal, love-letter shelf (hearts.py)
def _heart_or_404(db, message_id: int, me: int) -> Message:
    m = db.query(Message).filter(Message.id == message_id).first()
    if not m or (m.message_type or "") != "heart" or m.is_deleted:
        raise HTTPException(status_code=404, detail="Heart not found")
    if int(me) not in [int(u) for u in _access_ids(db, m)]:
        raise HTTPException(status_code=403, detail="Not your heart")
    return m


@router.post("/{message_id}/heart/opened", response_model=schemas.MessageWithSender)
def heart_opened(
    message_id: int,
    background: BackgroundTasks,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """A recipient opened a secret heart. Records each member's FIRST open
    (a DM has one opener, a group many) and tells the sender live + with a
    tender push. Idempotent per user; the sender opening their own heart is a
    no-op."""
    import json
    m = _heart_or_404(db, message_id, current_user.id)
    if not hearts.can_open(m, current_user.id):
        raise HTTPException(status_code=403, detail="This heart is for someone else")
    if int(m.sender_id) == int(current_user.id) or hearts.is_sealed(m):
        return schemas.MessageWithSender.model_validate(m)
    try:
        opens = json.loads(m.heart_opens) if m.heart_opens else {}
        if not isinstance(opens, dict):
            opens = {}
    except Exception:
        opens = {}
    key = str(current_user.id)
    if key in opens:
        return schemas.MessageWithSender.model_validate(m)
    now = datetime.now(timezone.utc)
    opens[key] = now.isoformat()
    m.heart_opens = json.dumps(opens)
    if m.opened_at is None:
        m.opened_at = now
    db.commit()
    db.refresh(m)
    validated = schemas.MessageWithSender.model_validate(m)
    is_group = m.receiver_id is None
    total = 1
    if is_group and m.conversation_id and not getattr(m, "heart_for", None):
        total = max(0, len(crud_conversations.member_ids(db, m.conversation_id)) - 1)
    opened_event = {
        "type": "heart_opened",
        "data": {
            "message_id": m.id,
            "conversation_id": m.conversation_id,
            "opened_at": m.opened_at.isoformat(),
            "heart_opens": m.heart_opens,
            "opened_count": len(opens),
            "total": total,
            "by_id": current_user.id,
            "by_name": current_user.username or "",
            "by_phone": getattr(current_user, "phone", None) or "",
        },
    }
    safe_notify_user(int(m.sender_id), opened_event)
    # A heart meant for ONE member: the whole group watches for that moment
    # ("Neema opened it"), so tell every other member too (no content in it).
    if is_group and getattr(m, "heart_for", None) and m.conversation_id:
        for uid in crud_conversations.member_ids(db, m.conversation_id):
            if int(uid) not in (int(m.sender_id), int(current_user.id)):
                safe_notify_user(int(uid), opened_event)
    background.add_task(send_push_to_user, int(m.sender_id), {
        "type": "heart_opened",
        "sender_id": str(current_user.id),
        "sender_name": current_user.username or "Someone",
        # Groups only (DMs open by sender_id on the client).
        "conversation_id": (str(m.conversation_id or "") if is_group else ""),
        "message_id": str(m.id),
        "body": "",
    })
    return validated


@router.get("/{message_id}/heart/sealed")
def heart_sealed_preview(
    message_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """The SENDER peeks at their own timed heart before its moment (they wrote
    it — hiding it from them protects nothing). Everyone else: 403. Returns
    the note + media fields, or the live ones once it has unsealed."""
    import json
    m = _heart_or_404(db, message_id, current_user.id)
    if int(m.sender_id) != int(current_user.id):
        raise HTTPException(status_code=403, detail="Only the sender can peek")
    # 🔒 A sealed heart's note is only on the sender's own devices (the
    # server holds just its locked copies): the app shows its own text.
    if getattr(m, "e2ee", None):
        return {"sealed": hearts.is_sealed(m), "e2ee": True, "content": "",
                "unlock_at": m.unlock_at.isoformat() if m.unlock_at else None,
                "media_url": m.media_url, "media_name": m.media_name,
                "media_mime": m.media_mime, "media_size": m.media_size,
                "media_duration": m.media_duration}
    if not hearts.is_sealed(m):
        return {
            "sealed": False, "content": m.content or "",
            "media_url": m.media_url, "media_name": m.media_name,
            "media_mime": m.media_mime, "media_size": m.media_size,
            "media_duration": m.media_duration,
        }
    media = {}
    if getattr(m, "sealed_media", None):
        try:
            media = json.loads(m.sealed_media) or {}
        except Exception:
            media = {}
    return {
        "sealed": True,
        "content": m.sealed_content or "",
        "unlock_at": m.unlock_at.isoformat() if m.unlock_at else None,
        **{c: media.get(c) for c in ("media_url", "media_name", "media_mime",
                                     "media_size", "media_duration")},
    }


@router.post("/{message_id}/heart/unseal", response_model=schemas.MessageWithSender)
def heart_unseal(
    message_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Open up a timed heart whose moment has come (covers the notifier loop
    lagging or the server having restarted). 423 while still sealed."""
    m = _heart_or_404(db, message_id, current_user.id)
    if hearts.is_sealed(m):
        if not hearts.unseal(m):
            raise HTTPException(status_code=423, detail="Still sealed")
        db.commit()
        db.refresh(m)
        try:
            hearts._announce_unsealed(db, m)
        except Exception:
            pass
    return schemas.MessageWithSender.model_validate(m)


@router.get("/hearts/{peer_id}", response_model=List[schemas.MessageWithSender])
def love_letters(
    peer_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """The love-letter shelf: every secret heart between me and {peer_id},
    newest first. Sealed (timed, not yet due) hearts come back with empty
    content so the shelf can show them as 'opens …' without the note."""
    me = current_user.id
    rows = (
        db.query(Message)
        .filter(Message.message_type == "heart")
        .filter(Message.is_deleted.is_(False))
        .filter(
            ((Message.sender_id == me) & (Message.receiver_id == peer_id)
             & (Message.visible_to_sender.is_(True)))
            | ((Message.sender_id == peer_id) & (Message.receiver_id == me)
               & (Message.visible_to_receiver.is_(True)))
        )
        .order_by(Message.timestamp.desc())
        .limit(500)
        .all()
    )
    return [schemas.MessageWithSender.model_validate(m) for m in rows]


# 5️⃣ Single message delivery endpoint
@router.put("/{message_id}/delivered", response_model=schemas.Message)
def mark_delivered(message_id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    message = crud.mark_single_message_as_delivered(db, message_id, current_user.id)
    serialized = serialize_message(schemas.MessageWithSender.model_validate(message))
    safe_notify_user(message.sender_id, {"type": "message_delivered", "data": serialized})
    return message

# ✅ Specific GET endpoints for message status (read-only)
@router.get("/{friend_id}/unread", response_model=List[schemas.MessageWithSender], operation_id="messages_get_unread_messages_with_friend")
def get_unread_messages_with_friend(friend_id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    return crud.get_unread_messages_with_friend(db, current_user.id, friend_id)

@router.get("/{friend_id}/unread_count", response_model=int, operation_id="messages_get_unread_count_with_friend")
def get_unread_count_with_friend(friend_id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    return crud.get_unread_messages_count_with_friend(db, current_user.id, friend_id)

@router.get("/{friend_id}/last_message", response_model=schemas.MessageWithSender, operation_id="messages_get_last_message_with_friend")
def get_last_message_with_friend(friend_id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    last_message = crud.get_last_message_with_friend(db, current_user.id, friend_id)
    if not last_message:
        raise HTTPException(status_code=404, detail="No messages found")
    return schemas.MessageWithSender.model_validate(last_message)

@router.get("/{friend_id}/last_message_time", response_model=datetime, operation_id="messages_get_last_message_time_with_friend")
def get_last_message_time_with_friend(friend_id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    last_message_time = crud.get_last_message_time_with_friend(db, current_user.id, friend_id)
    if not last_message_time:
        raise HTTPException(status_code=404, detail="No messages found")
    return last_message_time


@router.get("/{friend_id}/all_messages_count", response_model=int, operation_id="messages_get_all_messages_count_with_friend")
def get_all_messages_count_with_friend(friend_id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    return crud.get_all_messages_count_with_friend(db, current_user.id, friend_id)


# ✅ DELETE chat with friend
@router.delete("/{friend_id}", status_code=200, operation_id="messages_delete_chat_with_friend")
def delete_chat_with_friend(friend_id: int, delete_for_all: bool = Query(False), db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    return crud.clear_chat_messages(db, current_user.id, friend_id, delete_for_all)




@router.get("/{user1_id}/{user2_id}", response_model=List[schemas.MessageWithSender], operation_id="messages_get_chat_history_between_users")
def get_chat_history(
    user1_id: int,
    user2_id: int,
    skip: int = 0,
    limit: int = 20,
    after: datetime = Query(None),
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user)
):
    # 🔒 Only one of the two people in this chat may read it. Without this,
    # any signed-in user could read ANY pair's DMs by changing the ids — and
    # (below) trigger the purge of their server copies.
    if current_user.id not in (user1_id, user2_id):
        raise HTTPException(status_code=403, detail="Not your conversation")
    # Store-and-forward: drop server copies of delivered messages in this pair
    # (devices keep their own). Best-effort; never blocks the fetch.
    _conv = crud_conversations.find_dm_conversation(db, user1_id, user2_id)
    if _conv:
        crud_conversations.purge_cached_conversation(db, _conv.id)
    if after:
        return crud.get_messages_after(db, user1_id, user2_id, after)
    else:
        return crud.get_messages_between_users(db, user1_id, user2_id, skip, limit)
