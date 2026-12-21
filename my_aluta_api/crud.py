# ------------------ Imports ------------------
from sqlalchemy.orm import Session
from fastapi import HTTPException
from datetime import datetime, timezone
from sqlalchemy import func, or_

from models import Message, User, Friend, MuteStatus, BlockStatus
from schemas import MessageCreate, FriendWithUnread
import crud_conversations
import net_grades
from hearts import heart_kwargs, seal_media as hearts_seal_media
from message_meta import clean_meta


# Presence window: a user is shown "online" only if the server heard from them
# (any authenticated request) within this many seconds; otherwise friends see
# "last seen". This is decoupled from the login session, which stays alive in
# the background so messages still deliver. Covers app-closed, backgrounded and
# no-internet uniformly — in every case the device simply stops checking in.
PRESENCE_ONLINE_SECONDS = 90


def is_recently_active(last_seen) -> bool:
    if last_seen is None:
        return False
    if last_seen.tzinfo is None or last_seen.tzinfo.utcoffset(last_seen) is None:
        last_seen = last_seen.replace(tzinfo=timezone.utc)
    return (datetime.now(timezone.utc) - last_seen).total_seconds() <= PRESENCE_ONLINE_SECONDS


def looks_online(user) -> bool:
    """The ONE presence reading every endpoint shows: the is_online flag AND
    recent activity. The flag alone can be stale: an app killed without a
    clean disconnect leaves it True for days, which made group members
    who'd been gone since last week show as "Online"."""
    return bool(user is not None and user.is_online
                and is_recently_active(user.last_seen))


# ------------------ User Status ------------------
def update_user_status(db: Session, user_id: int, is_online: bool):
    user = db.query(User).filter(User.id == user_id).first()
    if user:
        user.is_online = is_online
        if not is_online:
            user.last_seen = datetime.now(timezone.utc)
        db.commit()
        db.refresh(user)
    return user


# ------------------ Messaging Core ------------------
def create_message(db: Session, sender_id: int, message: MessageCreate) -> Message:
    # Resolve (or create) the DM conversation so every message — including 1:1 —
    # belongs to a conversation. receiver_id is still set, so all the existing
    # 1:1 endpoints and read/delivered logic keep working exactly as before.
    conv = crud_conversations.get_or_create_dm_conversation(
        db, sender_id, message.receiver_id
    )
    db_message = Message(
        sender_id=sender_id,
        receiver_id=message.receiver_id,
        conversation_id=conv.id,
        **heart_kwargs(message, message.content or ""),
        message_type=(message.message_type or "text"),
        media_url=message.media_url,
        media_name=message.media_name,
        media_mime=message.media_mime,
        media_size=message.media_size,
        media_duration=message.media_duration,
        meta=clean_meta(getattr(message, "meta", None)),
        # Sealed text: validated by the caller (e2ee_msgs.clean).
        e2ee=getattr(message, "e2ee", None) or None,
        e2ee_rev=0,
        envelopes=(getattr(message, "envelopes", None)
                   if getattr(message, "e2ee", None) else None),
        timestamp=datetime.now(timezone.utc),
        is_read=False,
        delivered=False,
        visible_to_sender=True,
        visible_to_receiver=True
    )
    # A timed heart's photo/clip stays sealed with its note (hearts.py).
    hearts_seal_media(db_message)
    # 🔒 A sealed TIMED heart keeps its locked copies with the message (the
    # phones open them on arrival — a ratchet key can't wait months — and
    # keep the note covered until its moment; see SealIngress.open).
    db.add(db_message)
    db.commit()
    db.refresh(db_message)
    # Keep the conversation ordering fresh + advance the sender's own read
    # pointer (so group-style unread/receipts stay consistent for DMs too).
    conv.updated_at = datetime.now(timezone.utc)
    sm = crud_conversations.get_member(db, conv.id, sender_id)
    if sm:
        sm.last_read_message_id = db_message.id
        sm.last_read_at = db_message.timestamp
        sm.last_delivered_message_id = db_message.id
        sm.last_delivered_at = db_message.timestamp
    db.commit()
    return db_message


# ------------------ Chat Deletion ------------------
def clear_chat_messages(db: Session, user_id: int, friend_id: int, delete_for_all: bool = False):
    if delete_for_all:
        # Hard delete for both
        db.query(Message).filter(
            ((Message.sender_id == user_id) & (Message.receiver_id == friend_id)) |
            ((Message.sender_id == friend_id) & (Message.receiver_id == user_id))
        ).delete(synchronize_session=False)
    else:
        # Soft delete: hide messages from current user only
        db.query(Message).filter(
            (Message.sender_id == user_id) & (Message.receiver_id == friend_id)
        ).update({Message.visible_to_sender: False}, synchronize_session=False)

        db.query(Message).filter(
            (Message.sender_id == friend_id) & (Message.receiver_id == user_id)
        ).update({Message.visible_to_receiver: False}, synchronize_session=False)

        # Fully delete messages no longer visible to either user
        db.query(Message).filter(
            (Message.visible_to_sender == False) & (Message.visible_to_receiver == False)
        ).delete(synchronize_session=False)

    db.commit()
    return {"detail": "Chat cleared successfully"}


# ------------------ Message Querying ------------------
def get_messages_between_users(db: Session, user_id_1: int, user_id_2: int, skip: int = 0, limit: int = 10):
    return db.query(Message).filter(
        ((Message.sender_id == user_id_1) & (Message.receiver_id == user_id_2) & (Message.visible_to_sender == True)) |
        ((Message.sender_id == user_id_2) & (Message.receiver_id == user_id_1) & (Message.visible_to_receiver == True))
    # NEWEST-first: return the most recent `limit` messages. Was `.asc()`, which
    # returned the OLDEST `limit`; once a conversation grew past `limit`, skip=0
    # never included new messages, so the open thread stopped updating (while
    # home's notification socket still fired). The client re-sorts for display.
    ).order_by(Message.timestamp.desc()).offset(skip).limit(limit).all()


def get_messages_after(db: Session, user_id_1: int, user_id_2: int, last_ts: datetime):
    return db.query(Message).filter(
        (((Message.sender_id == user_id_1) & (Message.receiver_id == user_id_2) & (Message.visible_to_sender == True)) |
         ((Message.sender_id == user_id_2) & (Message.receiver_id == user_id_1) & (Message.visible_to_receiver == True))) &
        (Message.timestamp > last_ts)
    ).order_by(Message.timestamp.asc()).all()


def get_all_messages_with_friend(db: Session, user_id: int, friend_id: int, skip: int = 0, limit: int = 20):
    """Fetch visible messages only, newest → oldest handled in router if needed"""
    return db.query(Message).filter(
        (
            (Message.sender_id == user_id) &
            (Message.receiver_id == friend_id) &
            (Message.visible_to_sender == True)
        ) |
        (
            (Message.sender_id == friend_id) &
            (Message.receiver_id == user_id) &
            (Message.visible_to_receiver == True)
        )
    ).order_by(Message.timestamp.asc()).offset(skip).limit(limit).all()


def get_all_messages_count_with_friend(db: Session, user_id: int, friend_id: int) -> int:
    return db.query(Message).filter(
        (
            (Message.sender_id == user_id) & (Message.receiver_id == friend_id) & (Message.visible_to_sender == True)
        ) |
        (
            (Message.sender_id == friend_id) & (Message.receiver_id == user_id) & (Message.visible_to_receiver == True)
        )
    ).count()


def get_last_message_with_friend(db: Session, user_id: int, friend_id: int):
    return db.query(Message).filter(
        (
            (Message.sender_id == user_id) & (Message.receiver_id == friend_id) & (Message.visible_to_sender == True)
        ) |
        (
            (Message.sender_id == friend_id) & (Message.receiver_id == user_id) & (Message.visible_to_receiver == True)
        )
    ).order_by(Message.timestamp.desc()).first()


def get_last_message_time_with_friend(db: Session, user_id: int, friend_id: int) -> datetime:
    last_message = get_last_message_with_friend(db, user_id, friend_id)
    return last_message.timestamp if last_message else None


# ------------------ Read/Delivery ------------------
def mark_messages_as_read(db: Session, receiver_id: int, sender_id: int):
    """
    Mark all unread messages from sender to receiver as read.
    Returns list of updated message IDs.
    """
    messages_to_update = db.query(Message).filter(
        Message.receiver_id == receiver_id,
        Message.sender_id == sender_id,
        Message.is_read == False
    )

    updated_ids = [msg.id for msg in messages_to_update.all()]

    if updated_ids:
        now = datetime.now(timezone.utc)
        messages_to_update.update({
            Message.is_read: True,
            Message.read_at: now,
            Message.delivered: True,
        }, synchronize_session=False)
        # Read without a delivered stamp (opened straight away) → same time.
        db.query(Message).filter(
            Message.id.in_(updated_ids), Message.delivered_at.is_(None)
        ).update({Message.delivered_at: now}, synchronize_session=False)
        db.commit()

    return updated_ids


def mark_messages_as_delivered(db: Session, receiver_id: int, sender_id: int):
    """
    Mark all undelivered messages from sender to receiver as delivered.
    Returns list of updated message IDs.
    """
    messages_to_update = db.query(Message).filter(
        Message.receiver_id == receiver_id,
        Message.sender_id == sender_id,
        Message.delivered == False
    )

    updated_ids = [msg.id for msg in messages_to_update.all()]
    
    if updated_ids:
        messages_to_update.update(
            {Message.delivered: True,
             Message.delivered_at: datetime.now(timezone.utc)},
            synchronize_session=False)
        db.commit()
    
    return updated_ids

def mark_single_message_as_delivered(db: Session, message_id: int, receiver_id: int):
    """
    Mark a single message as delivered (if current user is receiver)
    Returns the message object.
    """
    msg = db.query(Message).filter(Message.id == message_id).first()
    if not msg:
        raise HTTPException(status_code=404, detail="Message not found")
    if msg.receiver_id != receiver_id:
        raise HTTPException(status_code=403, detail="Not authorized")
    if msg.visible_to_receiver is False:
        raise HTTPException(status_code=404, detail="Message not found")
    
    if not msg.delivered:
        msg.delivered = True
        db.commit()
        db.refresh(msg)
    return msg

# ------------------ Unread Counts ------------------
def get_unread_messages_count_with_friend(db: Session, user_id: int, friend_id: int) -> int:
    return db.query(Message).filter(
        Message.receiver_id == user_id,
        Message.sender_id == friend_id,
        Message.is_read == False,
        # The same messages the chat can show: never one held back from me
        # (sent while I had them blocked)…
        Message.visible_to_receiver.isnot(False),
        # …and a resend of an old message fills that message's bubble — it
        # isn't a new one to count.
        or_(Message.meta.is_(None), ~Message.meta.like('%"resent_of"%')),
    ).count()


def get_unread_messages_with_friend(db: Session, user_id: int, friend_id: int):
    return db.query(Message).filter(
        Message.receiver_id == user_id,
        Message.sender_id == friend_id,
        Message.is_read == False,
        # Never a message held back from me (sent while I had them blocked):
        # it isn't in my chat, so it can't be read — or tick blue for them.
        Message.visible_to_receiver.isnot(False),
    ).all()


# ------------------ Friend Lists ------------------
def get_all_users(db: Session, current_user_id: int):
    # The caller's OWN circle only — NOT the whole user table. Friends enter the
    # circle via contacts sync (mobile phone-book match) or an explicit add
    # (by username/phone). This is what the chat list is built from, so a user
    # never sees every registered account by default.
    # Contacts (either direction): someone who saved my number can message
    # me and shows in my list, even before I've saved theirs.
    friend_ids = _get_contact_ids(db, current_user_id)
    if not friend_ids:
        return []
    return db.query(User).filter(User.id.in_(friend_ids)).all()


def hidden_phones(db: Session, me: int) -> set:
    """Whose number I may not see: people I added by @username who haven't
    added me back. (Adding takes nobody's permission, so by itself it must not
    show what the search hid.)"""
    mine = {i for (i,) in db.query(Friend.friend_id).filter(
        Friend.user_id == me, Friend.by_name.is_(True)).all()}
    if not mine:
        return mine
    return mine - {i for (i,) in db.query(Friend.user_id).filter(
        Friend.friend_id == me, Friend.user_id.in_(mine)).all()}


def public_users(db: Session, me: int, users) -> list:
    """[users] as I may see them."""
    import schemas
    hidden = hidden_phones(db, me)
    out = [schemas.PublicUser.model_validate(u) for u in users]
    for u in out:
        if u.id in hidden:
            u.phone = None
    return out


def get_friends(db: Session, user_id: int):
    return db.query(User).join(Friend, (Friend.user_id == User.id) | (Friend.friend_id == User.id)).filter(
        (Friend.user_id == user_id) | (Friend.friend_id == user_id)
    ).all()


def list_preview(msg) -> str:
    """Human-readable last-message preview for the friend list.

    Media messages (photo, GIF, voice note, file) are sent with EMPTY text
    content, which used to render as a blank last line. Show a type label
    instead so every message kind previews sensibly. Any text message just
    shows its content.
    """
    if msg is None:
        return ""
    # Deleted-for-everyone keeps its row (tombstone) with blank content.
    if getattr(msg, "is_deleted", False):
        return "This message was deleted"
    # A heart/secret note NEVER previews its content (list + push stay secret).
    if (getattr(msg, "message_type", None) or "").lower() == "heart":
        return "❤️ Secret message"
    # End-to-end encrypted: the server can't read it (the app previews it
    # from its own unlocked copy).
    from e2ee_msgs import scope_sealed
    group_sealed = scope_sealed(msg)  # a sealed group chat message
    if (getattr(msg, "e2ee", None) or group_sealed) and \
            (getattr(msg, "message_type", None) or "text") == "text":
        from e2ee_msgs import LOCKED_PREVIEW
        return LOCKED_PREVIEW
    if getattr(msg, "e2ee", None) or group_sealed:
        # Sealed media: its kind shows, as for plain media ("📷 Photo",
        # "🎤 0:12"); the name and caption are inside the sealed copy (the
        # app adds them from its own opened copy).
        msg_kind = (msg.message_type or "").lower()
        if msg_kind == "poll":
            return "📊 Poll"
        if msg_kind == "location":
            return "📍 Location"
        if msg_kind == "contact":
            return "👤 Contact"
        if msg_kind == "song":
            return "🎵 Song"
        if msg_kind == "audio":
            ms = getattr(msg, "media_duration", None) or 0
            if ms and ms > 0:
                sec = int(round(ms / 1000))
                return f"🎤 {sec // 60}:{sec % 60:02d}"
            return "🎤 Voice note"
        return {"image": "📷 Photo", "video": "🎬 Video"}.get(
            msg_kind, "📎 File")
    content = (msg.content or "").strip()
    # A reply stores the quoted message first ("> …" lines, a blank line),
    # then the answer: preview the ANSWER (the list said "You: <their words>"
    # and the push showed the quote).
    if content.startswith("> "):
        lines = content.split("\n")
        k = 0
        while k < len(lines) and lines[k].startswith("> "):
            k += 1
        content = "\n".join(lines[k:]).strip()
    mtype = (msg.message_type or "text").lower()
    mime = (msg.media_mime or "").lower()
    name = (msg.media_name or "").strip()
    # Call / Listen Together logs keep a bare outcome token as content
    # ("noanswer") — never show the token itself (list or push).
    if mtype in ("live", "call"):
        token = content.lower()
        if mtype == "live":
            return {
                "listened": "🎧 Listened together",
                "noanswer": "🎧 Missed a Listen Together invite",
                "declined": "🎧 Listen Together declined",
            }.get(token, "🎧 Listen Together")
        return {
            "noanswer": "📞 Missed call",
            "missed": "📞 Missed call",
            "busy": "📞 Line busy",
            "declined": "📞 Call declined",
            "cancelled": "📞 Missed call",
            "unreachable": "📞 Call didn't go through",
            "failed": "📞 Call didn't go through",
        }.get(token, "📞 Call")
    if mtype == "poll":
        return f"📊 {content}" if content else "📊 Poll"
    # Media with a caption / title: label + text, so a song or voice note
    # never previews as bare text (or not at all).
    if mtype == "song":
        if content:
            return f"🎵 {content}"
        if name:
            return "🎵 " + (name.rsplit(".", 1)[0] if "." in name else name)
        return "🎵 Song"
    if mtype == "audio":
        # "🎤 0:12" — the length reads better than the words "Voice note".
        ms = getattr(msg, "media_duration", None) or 0
        dur = ""
        if ms and ms > 0:
            s = int(round(ms / 1000))
            dur = f"{s // 60}:{s % 60:02d}"
        label = f"🎤 {dur}" if dur else "🎤 Voice note"
        return f"{label} · {content}" if content else label
    if content and mtype == "image":
        return f"{'🎞️ GIF' if 'gif' in mime else '📷 Photo'} · {content}"
    if content and mtype == "video":
        return f"🎬 Video · {content}"
    if content and mtype == "file":
        # The file's name as attached, then its caption (as photos do).
        return f"📎 {name or 'File'} · {content}"
    if content:
        return content
    if mtype == "image":
        # GIFs (incl. GIPHY) are sent as image/gif; plain photos are jpg/png.
        return "🎞️ GIF" if "gif" in mime else "📷 Photo"
    if mtype == "audio":
        return "🎤 Voice note"
    if mtype == "song":
        return "🎵 Song"
    if mtype == "video":
        return "🎬 Video"
    if mtype == "call":
        return "📞 Call"
    if mtype == "file":
        return f"📎 {name}" if name else "📎 File"
    # Unknown/other non-text type with no content → generic attachment label
    # rather than a blank line; plain empty text falls through to "".
    if mtype != "text":
        return f"📎 {name}" if name else "📎 Attachment"
    return content


def _sealed_preview(msg, uid):
    from e2ee_msgs import sealed_preview
    try:
        return sealed_preview(msg, uid)
    except Exception:  # noqa: BLE001
        return None


def get_friends_with_unread_counts(db: Session, user_id: int):
    friends = get_all_users(db, user_id)
    friends_with_data = []
    # Last seen follows both people's privacy choice (privacy.py).
    try:
        import privacy
        seen_ok = privacy.visible_to(db, user_id, [f.id for f in friends])
    except Exception:
        seen_ok = {}

    mine = _added_by(db, user_id)
    theirs = _added_me(db, user_id)
    hidden = hidden_phones(db, user_id)
    for friend in friends:
        last_message = get_last_message_with_friend(db, user_id, friend.id)
        unread_count = get_unread_messages_count_with_friend(db, user_id, friend.id)
        mutual = friend.id in mine and friend.id in theirs
        # Presence is a "two friends" thing: one-sided contacts never see it.
        online = bool(mutual and friend.is_online
                      and is_recently_active(friend.last_seen))

        friends_with_data.append(
            FriendWithUnread(
                id=friend.id,
                username=friend.username,
                is_online=online,
                net_grade=net_grades.grade_of(friend.id) if online else None,
                last_timestamp=last_message.timestamp.strftime('%Y-%m-%d %H:%M') if last_message else None,
                # Media-aware preview: tombstone text for deletions, a type
                # label ("📷 Photo", "🎞️ GIF", "🎤 Voice note", "📎 File") for
                # media messages with empty content, else the text content.
                last_message=list_preview(last_message),
                last_message_id=last_message.id if last_message else None,
                last_sealed=_sealed_preview(last_message, user_id),
                unread_count=unread_count,
                last_sender_id=last_message.sender_id if last_message else None,
                last_message_delivered=last_message.delivered if last_message else None,
                last_message_read=last_message.is_read if last_message else None,
                phone=None if friend.id in hidden else friend.phone,
                avatar_url=friend.avatar_url,
                last_seen=(friend.last_seen.isoformat()
                           if mutual and friend.last_seen
                           and seen_ok.get(friend.id, False)
                           else None),
                added_by_me=friend.id in mine,
                added_me=friend.id in theirs,
            )
        )

    friends_with_data.sort(key=lambda x: x.last_timestamp or "", reverse=True)
    return friends_with_data


# ------------------ Online/Offline ------------------
def get_online_friends(db: Session, user_id: int):
    friend_ids = _get_friend_ids(db, user_id)
    if not friend_ids:
        return []
    return [u for u in db.query(User).filter(User.id.in_(friend_ids)).all()
            if looks_online(u)]


def get_offline_friends(db: Session, user_id: int):
    friend_ids = _get_friend_ids(db, user_id)
    if not friend_ids:
        return []
    return [u for u in db.query(User).filter(User.id.in_(friend_ids)).all()
            if not looks_online(u)]


def get_online_friends_count(db: Session, user_id: int) -> int:
    return len(get_online_friends(db, user_id))


def get_offline_friends_count(db: Session, user_id: int) -> int:
    return len(get_offline_friends(db, user_id))


# ── Contacts vs friends ──────────────────────────────────────────────────────
# A Friend row is ONE direction: user_id added friend_id (saved their number
# in the phone book → contact sync, or added them in the app). Two levels:
#   • CONTACTS — either direction: they're in my chat list and we can MESSAGE.
#   • FRIENDS  — both directions (MUTUAL): only then do the "two friends"
#     features open — statuses, last seen, online / listening presence,
#     tune-in, watches, bonds, group adds, jams. Like WhatsApp: until they've
#     saved me back, I can only message them.

def _added_by(db: Session, user_id: int) -> set:
    """People [user_id] has added (their side)."""
    return {int(r[0]) for r in db.query(Friend.friend_id)
            .filter(Friend.user_id == user_id).all()} - {int(user_id)}


def _added_me(db: Session, user_id: int) -> set:
    """People who have added [user_id] (the other side)."""
    return {int(r[0]) for r in db.query(Friend.user_id)
            .filter(Friend.friend_id == user_id).all()} - {int(user_id)}


def _get_contact_ids(db: Session, user_id: int) -> set:
    """Either direction — chat list + messaging."""
    return _added_by(db, user_id) | _added_me(db, user_id)


def _blocked_with(db: Session, user_id: int) -> set:
    """Everyone with a block between them and [user_id], either way."""
    rows = db.query(BlockStatus.user_id, BlockStatus.blocked_user_id).filter(
        (BlockStatus.user_id == user_id)
        | (BlockStatus.blocked_user_id == user_id)).all()
    return {int(b if int(a) == int(user_id) else a) for a, b in rows}


def _get_friend_ids(db: Session, user_id: int) -> set:
    """MUTUAL friends — both have added each other, and no block either way.
    Every "two friends" feature uses this (stories, presence, last seen,
    tune-in, quick status, rooms, bonds, groups…), so a block switches all
    of them off at once."""
    return (_added_by(db, user_id) & _added_me(db, user_id)) \
        - _blocked_with(db, user_id)


def are_mutual(db: Session, a: int, b: int) -> bool:
    if int(a) == int(b):
        return True
    n = db.query(Friend).filter(
        ((Friend.user_id == a) & (Friend.friend_id == b))
        | ((Friend.user_id == b) & (Friend.friend_id == a))
    ).count()
    return n >= 2 and not blocked_either(db, a, b)


def share_a_group(db: Session, a: int, b: int) -> bool:
    """Both are members of the same GROUP chat. (A 1:1 thread doesn't count:
    that link is the contact itself, and a DM row must never be a back door
    that turns a stranger into "someone you share a chat with".)"""
    from models import Conversation, ConversationMember as CM
    mine = {r[0] for r in db.query(CM.conversation_id)
            .join(Conversation, Conversation.id == CM.conversation_id)
            .filter(CM.user_id == a, Conversation.is_group == True)  # noqa: E712
            .all()}
    return bool(mine) and db.query(CM).filter(
        CM.user_id == b, CM.conversation_id.in_(mine)).first() is not None


def may_reach(db: Session, a: int, b: int) -> bool:
    """May [a] message / call [b] at all? A contact either way (one saved the
    other's number) or a fellow member of a group — never a stranger."""
    if int(a) == int(b):
        return False
    return int(b) in _get_contact_ids(db, a) or share_a_group(db, a, b)


# ------------------ Mute/Block ------------------
def is_user_muted(db: Session, user_id: int, muted_user_id: int) -> bool:
    return db.query(MuteStatus).filter(
        MuteStatus.user_id == user_id,
        MuteStatus.muted_user_id == muted_user_id
    ).first() is not None


def toggle_mute(db: Session, user_id: int, muted_user_id: int) -> bool:
    mute = db.query(MuteStatus).filter(
        MuteStatus.user_id == user_id,
        MuteStatus.muted_user_id == muted_user_id
    ).first()
    if mute:
        db.delete(mute)
        db.commit()
        return False
    else:
        db.add(MuteStatus(user_id=user_id, muted_user_id=muted_user_id))
        db.commit()
        return True


def block_state(db: Session, me: int, other: int) -> tuple[bool, bool]:
    """(i_blocked_them, they_blocked_me) — one query."""
    rows = db.query(BlockStatus.user_id).filter(
        ((BlockStatus.user_id == me) & (BlockStatus.blocked_user_id == other))
        | ((BlockStatus.user_id == other) & (BlockStatus.blocked_user_id == me))
    ).all()
    who = {int(r[0]) for r in rows}
    return (int(me) in who, int(other) in who)


def blocked_either(db: Session, a: int, b: int) -> bool:
    i, they = block_state(db, a, b)
    return i or they


def toggle_block(db: Session, user_id: int, blocked_user_id: int) -> bool:
    block = db.query(BlockStatus).filter(
        BlockStatus.user_id == user_id,
        BlockStatus.blocked_user_id == blocked_user_id
    ).first()
    if block:
        db.delete(block)
        db.commit()
        return False
    else:
        db.add(BlockStatus(user_id=user_id, blocked_user_id=blocked_user_id))
        db.commit()
        return True


def get_blocked_friends(db: Session, user_id: int):
    blocked = db.query(BlockStatus).filter(BlockStatus.user_id == user_id).all()
    return db.query(User).filter(User.id.in_([b.blocked_user_id for b in blocked])).all()
