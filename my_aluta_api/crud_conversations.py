"""Conversation (DM + group) data access.

Design notes:
- A DM is a Conversation with is_group=False and exactly two members. Existing
  1:1 history is folded into DM conversations by the boot backfill; new DM
  messages are stamped with conversation_id at send time (dual-write) so the
  legacy 1:1 endpoints keep working unchanged.
- WhatsApp-style receipts use PER-MEMBER POINTERS on ConversationMember
  (last_delivered_message_id / last_read_message_id). A member has
  delivered/read every message with id <= their pointer. This gives per-member
  unread counts, "delivered/read by all" ticks, and seen-by lists without a row
  per (message, member).
"""
from datetime import datetime, timedelta, timezone

from sqlalchemy import func, or_
from sqlalchemy.orm import Session
from hearts import heart_kwargs, clean_target
from message_meta import clean_meta

from models import Conversation, ConversationMember, Message, User


def _now() -> datetime:
    return datetime.now(timezone.utc)


# ── Lookups ──────────────────────────────────────────────────────────────────

def get_conversation(db: Session, conversation_id: int) -> Conversation | None:
    return (
        db.query(Conversation).filter(Conversation.id == conversation_id).first()
    )


def get_member(db: Session, conversation_id: int, user_id: int) -> ConversationMember | None:
    return (
        db.query(ConversationMember)
        .filter(
            ConversationMember.conversation_id == conversation_id,
            ConversationMember.user_id == user_id,
        )
        .first()
    )


def is_member(db: Session, conversation_id: int, user_id: int) -> bool:
    return get_member(db, conversation_id, user_id) is not None


def is_admin(db: Session, conversation_id: int, user_id: int) -> bool:
    m = get_member(db, conversation_id, user_id)
    return bool(m and m.role == "admin")


def member_ids(db: Session, conversation_id: int) -> list[int]:
    return [
        r[0]
        for r in db.query(ConversationMember.user_id)
        .filter(ConversationMember.conversation_id == conversation_id)
        .all()
    ]


# ── Create ───────────────────────────────────────────────────────────────────

def get_or_create_dm_conversation(db: Session, u1: int, u2: int) -> Conversation:
    """Find (or create) the DM conversation between two users. Idempotent: the
    same pair always resolves to the same conversation."""
    conv = find_dm_conversation(db, u1, u2)
    if conv is not None:
        return conv
    a, b = sorted((int(u1), int(u2)))
    conv = Conversation(is_group=False)
    db.add(conv)
    db.flush()
    db.add(ConversationMember(conversation_id=conv.id, user_id=a, role="member"))
    db.add(ConversationMember(conversation_id=conv.id, user_id=b, role="member"))
    db.flush()
    return conv


def find_dm_conversation(db: Session, u1: int, u2: int):
    """The existing DM between two users, or None — never creates one."""
    a, b = sorted((int(u1), int(u2)))
    row = (
        db.query(ConversationMember.conversation_id)
        .join(Conversation, Conversation.id == ConversationMember.conversation_id)
        .filter(
            Conversation.is_group == False,  # noqa: E712
            ConversationMember.user_id.in_([a, b]),
        )
        .group_by(ConversationMember.conversation_id)
        .having(func.count(func.distinct(ConversationMember.user_id)) == 2)
        .first()
    )
    if row:
        return get_conversation(db, row[0])
    return None


# The most people a group chat holds: as many as its end-to-end key can be
# made for (e2ee_scope.MAX_NAMED_MEMBERS) — so a sealed group never grows
# past being able to write.
GROUP_MAX_MEMBERS = 1024
GROUP_FULL = f"A group holds up to {GROUP_MAX_MEMBERS} people"


def _group_title(t) -> str:
    """A group's name: a plain one cut to 200 letters; a sealed one whole
    (its size is checked where it comes in)."""
    t = (t or "").strip()
    return t if t.startswith("🔒s1.") else t[:200]


def create_group(
    db: Session,
    creator_id: int,
    title: str,
    members: list[int],
    avatar_url: str | None = None,
) -> Conversation:
    ids = {int(x) for x in members} | {int(creator_id)}
    if len(ids) > GROUP_MAX_MEMBERS:
        from fastapi import HTTPException
        raise HTTPException(status_code=400, detail=GROUP_FULL)
    conv = Conversation(
        is_group=True,
        title=_group_title(title) or "Group",
        avatar_url=avatar_url,
        created_by=int(creator_id),
    )
    db.add(conv)
    db.flush()
    for uid in ids:
        db.add(
            ConversationMember(
                conversation_id=conv.id,
                user_id=uid,
                role="admin" if uid == int(creator_id) else "member",
            )
        )
    db.commit()
    db.refresh(conv)
    return conv


# ── Messages ─────────────────────────────────────────────────────────────────

def add_message(db: Session, conversation_id: int, sender_id: int, payload) -> Message:
    """Append a message to a conversation (group send). `payload` carries
    content + optional media fields (a GroupMessageCreate). A 'poll' payload
    is validated here (ValueError → the router answers 422)."""
    poll_json = None
    if (getattr(payload, "message_type", None) or "") == "poll":
        import json
        from polls import clean_poll
        spec = clean_poll(getattr(payload, "poll", None))
        poll_json = json.dumps(spec, separators=(",", ":"))
        # (A sealed poll's question stays the sealed content it came with.)
        if not spec.get("sealed"):
            payload.content = spec["q"]
        elif not str(getattr(payload, "content", "") or "").startswith(
                "🔒s1."):
            raise ValueError("A sealed poll needs its sealed question")
    msg = Message(
        poll=poll_json,
        sender_id=int(sender_id),
        receiver_id=None,  # group message: no single receiver
        conversation_id=int(conversation_id),
        # Groups: moods yes, timed hearts no (a one-to-one ritual).
        **heart_kwargs(payload, getattr(payload, "content", "") or "",
                       allow_timed=False),
        message_type=(getattr(payload, "message_type", None) or "text"),
        media_url=getattr(payload, "media_url", None),
        media_name=getattr(payload, "media_name", None),
        media_mime=getattr(payload, "media_mime", None),
        media_size=getattr(payload, "media_size", None),
        media_duration=getattr(payload, "media_duration", None),
        meta=clean_meta(getattr(payload, "meta", None)),
        timestamp=_now(),
        is_read=False,
        delivered=False,
        visible_to_sender=True,
        visible_to_receiver=True,
    )
    # A heart meant for ONE member of the group (hearts.redact hides it from
    # everyone else).
    msg.heart_for = clean_target(payload, sender_id,
                                 member_ids(db, conversation_id))
    db.add(msg)
    # The sender has trivially "read" their own message.
    sender_member = get_member(db, conversation_id, sender_id)
    db.commit()
    db.refresh(msg)
    if sender_member:
        sender_member.last_read_message_id = msg.id
        sender_member.last_read_at = msg.timestamp
        sender_member.last_delivered_message_id = msg.id
        sender_member.last_delivered_at = msg.timestamp
    conv = get_conversation(db, conversation_id)
    if conv:
        conv.updated_at = _now()
    db.commit()
    return msg


def _not_sealed_before(joined_at, granted=()):
    """🔒 Leave out group messages sealed for the members BEFORE someone
    joined: they were locked with a key the newcomer never gets, so they'd
    only show as locked notes. (Plain older messages show as before.)
    [granted]: older scopes a member's phone did hand this reader (the
    group shared its history) — those stay readable even if the group
    later stops sharing."""
    from sqlalchemy import or_
    hidden = (func.coalesce(Message.content, "").startswith("🔒s1.")
              & (Message.timestamp < joined_at))
    if granted:
        hidden = hidden & ~or_(*[
            Message.content.startswith(f"🔒s1.{s}.") for s in granted])
    return ~hidden


def granted_scopes(db: Session, conversation_id: int, user_id: int) -> list:
    from models import SealScopeGrant, SealScopeKey
    out = [r[0] for r in db.query(SealScopeGrant.scope).filter(
        SealScopeGrant.user_id == user_id,
        SealScopeGrant.conversation_id == conversation_id).all()]
    # A group of more than 32: each key of its own it gave me ("g:<id>.<n>"
    # — matched as that field prefix), including older ones it shared while
    # it shared its history.
    g = f"g:{conversation_id}"
    out += [f"{g}.{e}" for (e,) in db.query(SealScopeKey.epoch).filter(
        SealScopeKey.scope == g, SealScopeKey.user_id == user_id)
        .distinct().all()]
    return out


def get_messages(db: Session, conversation_id: int, skip: int = 0,
                 limit: int = 20, joined_at=None, granted=()):
    """Newest-first page of a conversation's (non-deleted-for-sender) messages.
    [joined_at]: the reader joined then (see [_not_sealed_before])."""
    q = db.query(Message).filter(Message.conversation_id == conversation_id)
    if joined_at is not None:
        q = q.filter(_not_sealed_before(joined_at, granted))
    return (
        q
        .order_by(Message.id.desc())
        .offset(skip)
        .limit(limit)
        .all()
    )


def _visible_to(viewer: int):
    """What [viewer] may see: not their own 'deleted for me' sends, and not
    a DM hidden from them (sent while blocked / deleted for them)."""
    # IS FALSE (not "= false"): legacy NULL flags count as visible.
    return ~(((Message.sender_id == viewer)
              & Message.visible_to_sender.is_(False))
             | ((Message.sender_id != viewer)
                & Message.visible_to_receiver.is_(False)))


def last_message(db: Session, conversation_id: int,
                 viewer: int | None = None) -> Message | None:
    q = db.query(Message).filter(
        Message.conversation_id == conversation_id,
        Message.is_deleted == False,  # noqa: E712
    )
    if viewer is not None:
        q = q.filter(_visible_to(int(viewer)))
        m = get_member(db, conversation_id, int(viewer))
        conv = get_conversation(db, conversation_id)
        if (m is not None and getattr(m, "joined_at", None) is not None
                and not getattr(conv, "share_history", False)):
            q = q.filter(_not_sealed_before(
                m.joined_at,
                granted_scopes(db, conversation_id, int(viewer))))
    return q.order_by(Message.id.desc()).first()


def latest_message_id(db: Session, conversation_id: int) -> int:
    row = (
        db.query(func.max(Message.id))
        .filter(Message.conversation_id == conversation_id)
        .scalar()
    )
    return int(row or 0)


# ── Receipts (per-member pointers) ───────────────────────────────────────────

def mark_delivered_up_to(db: Session, conversation_id: int, user_id: int, up_to: int) -> bool:
    m = get_member(db, conversation_id, user_id)
    if not m:
        return False
    if (m.last_delivered_message_id or 0) < up_to:
        m.last_delivered_message_id = up_to
        m.last_delivered_at = _now()
        db.commit()
        return True
    return False


def mark_read_up_to(db: Session, conversation_id: int, user_id: int, up_to: int) -> bool:
    m = get_member(db, conversation_id, user_id)
    if not m:
        return False
    changed = (m.last_read_message_id or 0) < up_to
    if changed:
        now = _now()
        m.last_read_message_id = up_to
        m.last_read_at = now
        if (m.last_delivered_message_id or 0) < up_to:
            m.last_delivered_message_id = up_to
            m.last_delivered_at = now
        db.commit()
    return changed


def mark_cached_up_to(db: Session, conversation_id: int, user_id: int, up_to: int) -> bool:
    """Record that this member's device has locally cached every message with
    id <= up_to (store-and-forward: lets the server safely drop its copy)."""
    m = get_member(db, conversation_id, user_id)
    if not m:
        return False
    if (m.last_cached_message_id or 0) < up_to:
        m.last_cached_message_id = up_to
        db.commit()
        return True
    return False


# How long a delivered attachment stays downloadable before the store-and-forward
# purge may sweep its bytes (see purge_cached_conversation).
MEDIA_PURGE_GRACE = timedelta(hours=24)


def purge_cached_conversation(db: Session, conversation_id: int) -> int:
    """Drop the content + media bytes of messages EVERY member has already
    cached locally (min cached pointer covers them), keeping a lightweight
    tombstone (purged=True). Nothing purges until all members hold it, so a
    device never loses data it has not stored. Best-effort; returns the count."""
    try:
        members = (
            db.query(ConversationMember.last_cached_message_id)
            .filter(ConversationMember.conversation_id == conversation_id)
            .all()
        )
        if not members:
            return 0
        low = min((r[0] or 0) for r in members)
        if low <= 0:
            return 0
        rows = (
            db.query(Message)
            .filter(
                Message.conversation_id == conversation_id,
                Message.id <= low,
                Message.purged.is_(False),
                Message.is_deleted.is_(False),
                # Photos are never purged: the server keeps them so the user
                # can always (re)download the picture, even long after both
                # sides have cached it locally.
                Message.message_type != "image",
                # Hearts are keepsakes (and a timed heart's media must survive
                # until it unseals) — never swept here.
                Message.message_type != "heart",
                # Text (and call/live/location/contact logs) is never purged
                # either. The cached pointer is per USER, not per device, so
                # once one device acked, a user's other devices (phone + web +
                # desktop) fetched an empty tombstone and showed blank bubbles.
                # Text is tiny; only media bytes are worth sweeping.
                Message.media_url.isnot(None),
                # Grace period: "cached" here means the recipient's device saved
                # the chat (the message row), NOT that it downloaded the file.
                # Purging straight away killed downloads that dropped on a weak
                # network ("File is no longer available" on retry). Keep the
                # bytes for MEDIA_PURGE_GRACE so a retry always works — the same
                # 7-day window the large (ephemeral) uploads already get.
                Message.timestamp < datetime.now(timezone.utc) - MEDIA_PURGE_GRACE,
            )
            .all()
        )
        if not rows:
            return 0
        from models import MediaAsset
        purged = 0
        for m in rows:
            frag = m.media_url.rsplit("/", 1)[-1] if m.media_url else None
            if frag:
                asset = (
                    db.query(MediaAsset)
                    .filter(MediaAsset.id == frag)
                    .first()
                )
                # Ephemeral media (files like APK/PDF/Excel, large videos,
                # shared songs) is downloaded ON DEMAND and has its own
                # lifecycle: the bytes are purged on the attachment-level
                # /cached ack (recipient actually fetched it) or after the
                # 7-day TTL. Nulling it here — triggered merely by the
                # recipient caching the message METADATA when they open the
                # chat — deletes the file before they ever tap download (the
                # "file is no longer available" bug). Leave the whole message
                # intact and let that lifecycle handle it.
                if asset is not None and asset.ephemeral:
                    continue
                # Kept in Our Space (a keep whose durable copy fell back to the
                # chat's own file): the keepsake owns it now — leave it.
                from models import PinnedMoment
                if (
                    db.query(PinnedMoment.id)
                    .filter(PinnedMoment.ref.contains(frag, autoescape=True))
                    .first()
                    is not None
                ):
                    continue
                if asset is not None:
                    asset.data = None
                    asset.obj = None  # (its bucket copy: chat_media's sweep)
            # Keep `content` (a caption) — only the media goes.
            m.media_url = None
            m.media_name = None
            m.media_mime = None
            m.media_size = None
            m.media_duration = None
            m.purged = True
            purged += 1
        db.commit()
        return purged
    except Exception:
        db.rollback()
        return 0


def unread_count(db: Session, conversation_id: int, user_id: int) -> int:
    m = get_member(db, conversation_id, user_id)
    last = (m.last_read_message_id or 0) if m else 0
    return (
        db.query(func.count(Message.id))
        .filter(
            Message.conversation_id == conversation_id,
            Message.id > last,
            Message.sender_id != user_id,
            Message.is_deleted == False,  # noqa: E712
            _visible_to(int(user_id)),
            # A resend fills an old message's bubble — not a new one.
            or_(Message.meta.is_(None), ~Message.meta.like('%"resent_of"%')),
        )
        .scalar()
        or 0
    )


def message_receipts(db: Session, conversation_id: int, message_id: int, sender_id: int) -> dict:
    """WhatsApp ticks for a SENT message: delivered/read counts across the OTHER
    members, plus 'all' flags used to paint the single/double/blue ticks."""
    others = (
        db.query(ConversationMember)
        .filter(
            ConversationMember.conversation_id == conversation_id,
            ConversationMember.user_id != sender_id,
        )
        .all()
    )
    total = len(others)
    delivered = sum(1 for m in others if (m.last_delivered_message_id or 0) >= message_id)
    read = sum(1 for m in others if (m.last_read_message_id or 0) >= message_id)
    return {
        "total": total,
        "delivered": delivered,
        "read": read,
        "delivered_all": total > 0 and delivered == total,
        "read_all": total > 0 and read == total,
    }


def message_info(db: Session, conversation_id: int, message_id: int, sender_id: int) -> dict:
    """Bucket every OTHER member of the conversation into read / delivered (but
    not yet read) / sent (not yet delivered), for a single sent message. This is
    the data behind the WhatsApp-style "Message info" screen."""
    members = (
        db.query(ConversationMember)
        .filter(
            ConversationMember.conversation_id == conversation_id,
            ConversationMember.user_id != sender_id,
        )
        .all()
    )
    import crud
    hidden = crud.hidden_phones(db, sender_id)
    read: list[dict] = []
    delivered: list[dict] = []
    sent: list[dict] = []
    # Secret hearts: who has actually OPENED it (beyond just seeing it).
    opened: list[dict] = []
    opens = {}
    msg = db.query(Message).filter(Message.id == message_id).first()
    is_heart = bool(msg) and (msg.message_type or "") == "heart"
    # A DM held back from its receiver (sent while they had the sender
    # blocked) quietly stays "sent" — never delivered / read / opened.
    held = (bool(msg) and msg.receiver_id is not None
            and msg.visible_to_receiver is False)
    if is_heart and msg.heart_opens:
        try:
            import json
            opens = json.loads(msg.heart_opens) or {}
        except Exception:
            opens = {}
    for m in members:
        u = db.query(User).filter(User.id == m.user_id).first()
        base = {
            "user_id": m.user_id,
            "username": (u.username if u else str(m.user_id)),
            "avatar_url": (u.avatar_url if u else None),
            "phone": (u.phone if u and u.id not in hidden else None),
        }
        lr = 0 if held else (m.last_read_message_id or 0)
        ld = 0 if held else (m.last_delivered_message_id or 0)
        # A 1:1: the message itself knows exactly when it arrived / was read
        # (the member pointers only know the latest time they moved).
        dm = (bool(msg) and not held and msg.receiver_id is not None
              and int(msg.receiver_id) == int(m.user_id))
        if is_heart and not held and str(m.user_id) in opens:
            opened.append({**base, "timestamp": opens[str(m.user_id)]})
        if dm and msg.is_read:
            read.append({**base, "timestamp": msg.read_at or m.last_read_at,
                         "delivered_at": msg.delivered_at})
        elif dm and msg.delivered:
            delivered.append({**base,
                              "timestamp": msg.delivered_at or m.last_delivered_at})
        elif lr >= message_id:
            read.append({**base, "timestamp": m.last_read_at})
        elif ld >= message_id:
            delivered.append({**base, "timestamp": m.last_delivered_at})
        else:
            sent.append({**base, "timestamp": None})
    out = {"read": read, "delivered": delivered, "sent": sent}
    if is_heart:
        out["opened"] = opened
    return out


def seen_by(db: Session, conversation_id: int, message_id: int, exclude_user: int | None = None) -> list[dict]:
    msg = db.query(Message).filter(Message.id == message_id).first()
    if msg is not None and msg.receiver_id is not None and \
            msg.visible_to_receiver is False:
        return []  # held back by a block: nobody "saw" it
    q = (
        db.query(ConversationMember)
        .filter(
            ConversationMember.conversation_id == conversation_id,
            ConversationMember.last_read_message_id >= message_id,
        )
    )
    if exclude_user is not None:
        q = q.filter(ConversationMember.user_id != exclude_user)
    out = []
    for m in q.all():
        u = db.query(User).filter(User.id == m.user_id).first()
        out.append(
            {
                "user_id": m.user_id,
                "username": (u.username if u else str(m.user_id)),
                "avatar_url": (u.avatar_url if u else None),
                "read_at": m.last_read_at,
            }
        )
    return out


# ── Membership admin ─────────────────────────────────────────────────────────

def add_members(db: Session, conversation_id: int, user_ids: list[int]) -> list[int]:
    added = []
    have = db.query(ConversationMember.user_id).filter(
        ConversationMember.conversation_id == conversation_id).count()
    for uid in user_ids:
        uid = int(uid)
        if uid not in added and not is_member(db, conversation_id, uid):
            db.add(
                ConversationMember(
                    conversation_id=conversation_id, user_id=uid, role="member"
                )
            )
            added.append(uid)
    if have + len(added) > GROUP_MAX_MEMBERS:
        db.rollback()
        from fastapi import HTTPException
        room = max(0, GROUP_MAX_MEMBERS - have)
        raise HTTPException(
            status_code=400,
            detail=(f"{GROUP_FULL} — room for {room} more" if room
                    else f"{GROUP_FULL} — this one is full"))
    if added:
        db.commit()
    return added


def remove_member(db: Session, conversation_id: int, user_id: int) -> bool:
    m = get_member(db, conversation_id, int(user_id))
    if not m:
        return False
    db.delete(m)
    # Out of the group → out of its Our Wallet Diary too, so a join vote
    # never waits for someone who is no longer there.
    try:
        import our_wallet
        w = our_wallet.find(db, "group", str(conversation_id))
        if w is not None and our_wallet.is_in(db, w, int(user_id)):
            our_wallet.remove(db, w, int(user_id), int(user_id))
    except Exception:
        pass
    db.commit()
    return True


def set_role(db: Session, conversation_id: int, user_id: int, role: str) -> None:
    m = get_member(db, conversation_id, int(user_id))
    if m:
        m.role = role
        db.commit()


def update_group(
    db: Session,
    conversation_id: int,
    title: str | None = None,
    avatar_url: str | None = None,
    admins_only: bool | None = None,
    share_history: bool | None = None,
    avatar_asset: str | None = None,
) -> None:
    conv = get_conversation(db, conversation_id)
    if not conv:
        return
    if admins_only is not None:
        conv.admins_only = bool(admins_only)
    if share_history is not None:
        conv.share_history = bool(share_history)
    if title is not None:
        new = _group_title(title)
        if new:
            conv.title = new
    if avatar_url is not None:
        conv.avatar_url = avatar_url.strip() or None
        # A plain photo is its own attachment; a sealed one names it apart
        # (sealed again for new members: the same attachment stays named).
        a = (avatar_asset or "").strip()
        if a:
            conv.avatar_asset = a.split("#", 1)[0]
        elif not conv.avatar_url:
            conv.avatar_asset = None
        elif not conv.avatar_url.startswith("🔒s1."):
            conv.avatar_asset = conv.avatar_url.split("#", 1)[0]
    conv.updated_at = _now()
    db.commit()


# ── Listing ──────────────────────────────────────────────────────────────────

def conversations_for_user(db: Session, user_id: int) -> list[Conversation]:
    ids = [
        r[0]
        for r in db.query(ConversationMember.conversation_id)
        .filter(ConversationMember.user_id == user_id)
        .all()
    ]
    if not ids:
        return []
    return (
        db.query(Conversation)
        .filter(Conversation.id.in_(ids))
        .order_by(Conversation.updated_at.desc())
        .all()
    )
