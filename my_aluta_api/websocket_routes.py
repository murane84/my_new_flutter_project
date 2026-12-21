# websocket_routes.py
import asyncio
import time

_REINVITE_TASKS: set = set()  # delayed "rejoin" invites in flight

import json
from typing import Optional

from fastapi import APIRouter, WebSocket, WebSocketDisconnect
from jose import JWTError, jwt

from config import SECRET_KEY, ALGORITHM
from database import SessionLocal
from models import User, Conversation, ConversationMember, Friend
from websocket_manager import (
    connected_users, disconnect_user, notify_user,
    set_now_playing, clear_now_playing,
    set_active_conv, clear_active_conv, is_viewing,
)
from push import send_push_to_user, _tokens_for

router = APIRouter()


# ── "Show to …" / "Ask to resend" helpers ─────────────────────────────────────
def _msg_kind(m) -> str:
    """What a message IS (never what it says) — for 'a photo from 12 Mar'."""
    t = (m.message_type or "text").lower()
    mime = (m.media_mime or "").lower()
    if t == "heart":
        return "secret heart"
    if t == "poll":
        return "poll"
    if t == "song":
        return "song"
    if t == "audio":
        return "voice note"
    if t == "video" or mime.startswith("video/"):
        return "video"
    if t == "image":
        return "GIF" if "gif" in mime else "photo"
    if t == "file":
        return "file"
    return "message"


def _chat_message(db, mid: int, me: int, to=None, cid=None):
    """The message, only if it belongs to the chat between me and [to] (DM)
    or to group [cid] that I'm a member of. Else None."""
    from models import Message
    import crud_conversations as cc
    m = db.query(Message).filter(Message.id == int(mid)).first()
    if m is None or getattr(m, "is_deleted", False):
        return None
    if cid is not None:
        if m.conversation_id != int(cid):
            return None
        if int(me) not in [int(x) for x in cc.member_ids(db, int(cid))]:
            return None
        return m
    if to is None:
        return None
    pair = {int(me), int(to)}
    if {int(m.sender_id or 0), int(m.receiver_id or 0)} != pair:
        return None
    return m


def _presence_in(uid: int, conv_key: str) -> str:
    """'here' = that chat is open on their screen; 'away' = online elsewhere
    in the app; 'offline' = not connected. No queueing — the caller just
    tells the user to try again."""
    if is_viewing(int(uid), conv_key):
        return "here"
    return "away" if connected_users.get(int(uid)) else "offline"

# Aluta in-app voice-call signaling message types, relayed peer-to-peer.
_CALL_SIGNALS = {
    "call_offer",     # caller → callee: SDP offer (starts ringing)
    "call_ringing",   # callee → caller: my device received it and is ringing
    "call_rejoin",    # callee → caller: I accepted from a notification, re-offer
    "call_answer",    # callee → caller: SDP answer (accepted)
    "call_ice",       # both ways: an ICE candidate
    "call_decline",   # callee → caller: rejected
    "call_end",       # either: hang up an ongoing/answered call
    "call_cancel",    # caller → callee: cancelled before it was answered
    "call_busy",      # callee → caller: already in another call
    # Mid-call network drop recovery (ICE restart) — pure relay, no push:
    "call_restart",   # callee → caller: my path broke, please re-offer
    "call_reoffer",   # caller → callee: ICE-restart offer
    "call_reanswer",  # callee → caller: answer to the ICE-restart offer
}

# "Tune in": ask a friend to let you listen along to what THEY are playing
# (they host their own song and invite you). Pure relay, stamped with who
# it's from; a request to someone with no live app is answered at once.
_TUNE_SIGNALS = {
    "tune_in_request",  # me → friend: may I listen along?
    "tune_in_accept",   # friend → me: yes (an invite follows)
    "tune_in_decline",  # friend → me: not now (reason: busy/not_playing/no)
    "tune_in_cancel",   # me → friend: I stopped waiting
}


class _TuneHandled(Exception):
    """A tune-in ask answered by the server itself (a rejoin): stop there."""

# Group (mesh) call per-peer negotiation messages, relayed to the `to` peer.
_GROUP_RELAY = {"group_offer", "group_answer", "group_ice"}

# In-memory registry of active group-call rooms: conversation_id -> set of the
# user ids currently in that call. In-memory is consistent with the rest of the
# WS layer (connected_users) and fine for a single replica; a multi-replica
# deploy would move this to Redis. Media is peer-to-peer (mesh) — the server
# only relays signaling here, never audio.
_group_rooms: dict[int, set[int]] = {}

# The starter's plan sets how long a group call runs, for everyone in it:
# room_id -> {"starter", "ends_at" (epoch s, None = unlimited), "task"}.
# A minute before the end everyone gets a heads-up; at the end the call
# closes for all (group_call_ended, reason "time_up") — the starter can ring
# everyone again in a new call.
_group_meta: dict[int, dict] = {}


def _call_minutes_of(uid: int) -> int:
    db = SessionLocal()
    try:
        import billing
        u = db.query(User).filter(User.id == uid).first()
        return billing.limit(db, u, "call_minutes") if u else 10
    except Exception:
        return -1  # never cut a call because the plan lookup failed
    finally:
        db.close()


async def _group_clock(room_id: int, minutes: int, starter_name: str):
    try:
        total = minutes * 60
        if total > 60:
            await asyncio.sleep(total - 60)
            for x in list(_group_rooms.get(room_id, set())):
                try:
                    await notify_user(x, {
                        "type": "group_call_time_note", "room": room_id,
                        "seconds_left": 60, "minutes": minutes,
                        "starter_name": starter_name,
                    })
                except Exception:
                    pass
            await asyncio.sleep(60)
        else:
            await asyncio.sleep(total)
        if room_id in _group_rooms:
            _group_rooms.pop(room_id, None)
            _group_meta.pop(room_id, None)
            await _broadcast_group_ended(room_id, reason="time_up",
                                         minutes=minutes,
                                         starter_name=starter_name)
    except asyncio.CancelledError:
        pass


def _group_ends_at(room_id: int):
    m = _group_meta.get(room_id)
    return m.get("ends_at") if m else None


def _to_int(v):
    try:
        return int(v)
    except Exception:
        return None


def _room_members_and_title(room_id: int):
    """Return (member_user_ids, title) for a conversation, for ringing + auth."""
    db = SessionLocal()
    try:
        rows = db.query(ConversationMember.user_id).filter(
            ConversationMember.conversation_id == room_id).all()
        members = [int(r[0]) for r in rows]
        conv = db.query(Conversation).filter(
            Conversation.id == room_id).first()
        title = (conv.title if conv else None) or "Group call"
        return members, title
    except Exception:
        return [], "Group call"
    finally:
        db.close()


async def _group_start(room_id: int, uid: int, caller_name: str):
    """Caller starts a group call: mark them in the room and ring every other
    member over WS + push."""
    members, title = await asyncio.to_thread(_room_members_and_title, room_id)
    if uid not in members:
        return  # only members may start a call in their group
    fresh = not _group_rooms.get(room_id)
    _group_rooms.setdefault(room_id, set()).add(uid)
    if fresh:
        old = _group_meta.pop(room_id, None)
        if old and old.get("task"):
            old["task"].cancel()
        mins = await asyncio.to_thread(_call_minutes_of, uid)
        meta = {"starter": uid, "ends_at": None, "task": None}
        if mins > 0:
            meta["ends_at"] = time.time() + mins * 60
            meta["task"] = asyncio.create_task(
                _group_clock(room_id, mins, caller_name))
        _group_meta[room_id] = meta
    for m in members:
        if m == uid:
            continue
        try:
            await notify_user(m, {
                "type": "group_call_incoming", "room": room_id,
                "from": uid, "caller_name": caller_name, "title": title,
                "ends_at": _group_ends_at(room_id),
            })
        except Exception:
            pass
        try:
            asyncio.create_task(asyncio.to_thread(
                send_push_to_user, m,
                {"type": "group_call", "room": str(room_id),
                 "caller_name": caller_name, "title": title,
                 "caller_id": str(uid)}))
        except Exception:
            pass


async def _group_join(room_id: int, uid: int):
    """A member accepts: add them, tell them who's already in, and tell the
    existing participants about the newcomer so the mesh can form."""
    members, _ = await asyncio.to_thread(_room_members_and_title, room_id)
    if uid not in members:
        return
    existing = [x for x in _group_rooms.get(room_id, set()) if x != uid]
    _group_rooms.setdefault(room_id, set()).add(uid)
    try:
        await notify_user(uid, {
            "type": "group_call_participants", "room": room_id,
            "users": [{"id": x} for x in existing],
            "ends_at": _group_ends_at(room_id),
        })
    except Exception:
        pass
    for x in existing:
        try:
            await notify_user(x, {
                "type": "group_call_peer_joined", "room": room_id,
                "user_id": uid,
            })
        except Exception:
            pass


def _group_is_active(room_id: int) -> bool:
    """True if at least one member is currently in the room's call."""
    return bool(_group_rooms.get(room_id))


async def _broadcast_group_ended(room_id: int, reason: str = "empty",
                                 minutes: int = 0, starter_name: str = ""):
    """Tell EVERY member of the conversation the call is over, so any 'call in
    progress · Join' banner clears everywhere (not just for the participants)."""
    members, _ = await asyncio.to_thread(_room_members_and_title, room_id)
    for m in members:
        try:
            await notify_user(m, {
                "type": "group_call_ended", "room": room_id,
                "reason": reason, "minutes": minutes,
                "starter_name": starter_name,
            })
        except Exception:
            pass


async def _group_leave(room_id: int, uid: int):
    """A participant leaves: drop them and tell the rest to close that peer.
    When the room empties, broadcast group_call_ended to ALL members."""
    room = _group_rooms.get(room_id)
    if not room or uid not in room:
        return
    room.discard(uid)
    for x in list(room):
        try:
            await notify_user(x, {
                "type": "group_call_peer_left", "room": room_id,
                "user_id": uid,
            })
        except Exception:
            pass
    if not room:
        _group_rooms.pop(room_id, None)
        meta = _group_meta.pop(room_id, None)
        if meta and meta.get("task"):
            meta["task"].cancel()
        # Room is empty — the call is over. Clear the Join banner for everyone.
        await _broadcast_group_ended(room_id)


async def _group_cleanup_user(uid: int):
    """Remove a disconnected user from every group call they were in."""
    for room_id in list(_group_rooms.keys()):
        if uid in _group_rooms.get(room_id, set()):
            await _group_leave(room_id, uid)


def _authenticate_ws(token: Optional[str], user_id: int) -> Optional[User]:
    """Verify the JWT from the socket's query string and confirm it belongs to
    {user_id}.

    Mirrors the /live socket's auth exactly: decode the token with
    SECRET_KEY/ALGORITHM, load the user by the token's `sub` (email), and only
    accept the connection if that user's id matches the {user_id} in the path.
    Returns None on any failure (missing/invalid token, unknown user, or id
    mismatch) so the caller can close the socket with 4401.
    """
    if not token:
        return None
    try:
        payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
    except JWTError:
        return None
    email = payload.get("sub")
    if not isinstance(email, str):
        return None
    db = SessionLocal()
    try:
        user = db.query(User).filter(User.email == email).first()
    finally:
        db.close()
    if not user or user.id != user_id:
        return None
    import account_control
    if account_control.check(user.id, payload.get("iat")):
        return None  # paused / being deleted / signed out everywhere
    import device_sessions
    if not device_sessions.token_alive(payload):
        return None  # this device was signed out (Linked devices)
    return user


def _friend_ids(uid: int) -> list:
    """The user's circle (symmetric Friend rows), for friends-only presence
    fan-out. Mirrors crud._get_friend_ids but self-contained for the WS layer."""
    db = SessionLocal()
    try:
        # MUTUAL friends only — presence (listening, open rooms) is a "two
        # friends" thing; a one-sided contact can only message.
        import crud
        return list(crud._get_friend_ids(db, int(uid)))
    except Exception:
        return []
    finally:
        db.close()


async def _now_playing_update(uid: int, track, playing: bool, username: str,
                              audience=None):
    """A user's playback changed → update presence and tell their FRIENDS ONLY
    (privacy) so the friend list's 'Listening now' updates live. `track` is a
    small dict {title, artist, art}. `audience` is None (every friend) or the
    list of friend user-ids the user allows to see it — friends outside it get a
    'stopped' event so they never see this track. A falsy/empty track or
    playing=False clears the user's presence for everyone."""
    valid = bool(playing) and isinstance(track, dict) and bool(track.get("title"))
    if valid:
        set_now_playing(uid, track, audience)
        # One-shot "tell me when they play music" watches.
        try:
            from online_watch import fire_play_watches
            asyncio.get_running_loop().run_in_executor(
                None, fire_play_watches, uid, dict(track), audience)
        except Exception:
            pass
    else:
        clear_now_playing(uid)
    allowed = None if audience is None else set(int(x) for x in audience)
    for f in await asyncio.to_thread(_friend_ids, uid):
        f_sees = valid and (allowed is None or int(f) in allowed)
        try:
            await notify_user(f, {
                "type": "friend_now_playing",
                "user_id": uid,
                "username": username,
                "playing": f_sees,
                "track": track if f_sees else None,
            })
        except Exception:
            pass


# ── Database lookups for the socket, run off the event loop (to_thread) so
# a busy connection pool can never stall every other socket and request.

def _typing_info(cid: int, uid: int):
    import crud_conversations as cc
    db = SessionLocal()
    try:
        members = cc.member_ids(db, cid)
        if int(uid) not in {int(m) for m in members}:
            return ([], "", "")  # not in that group: nobody hears it
        sender = db.query(User).filter(User.id == uid).first()
        return (members, (sender.phone or "") if sender else "",
                (sender.username or "") if sender else "")
    finally:
        db.close()


def _tune_check(me_id: int, target: int):
    import crud as _crud
    db = SessionLocal()
    try:
        is_friend = _crud.are_mutual(db, me_id, target)
        blocked = _crud.blocked_either(db, me_id, target)
        me = db.query(User).filter(User.id == me_id).first()
        return (is_friend, blocked, (me.username or "") if me else "",
                (me.phone or "") if me else "")
    finally:
        db.close()


def _call_blocked(a: int, b: int) -> bool:
    import crud as _crud
    db = SessionLocal()
    try:
        if _crud.blocked_either(db, a, b):
            return True
        return not _crud.may_reach(db, a, b)
    finally:
        db.close()


@router.websocket("/ws/{user_id}")
async def websocket_endpoint(websocket: WebSocket, user_id: int, token: str = "",
                             seal: int = 0):
    # Accept the handshake first so we can deliver a proper 4401 close frame to
    # the client when auth fails (closing *before* accept surfaces as a generic
    # handshake error, not a 4401). This mirrors the /live socket.
    await websocket.accept()

    # 🔒 This socket used to trust the {user_id} in the path blindly, so anyone
    # could subscribe as anyone. Require a valid JWT (passed as ?token=<jwt>)
    # whose user matches {user_id}, exactly like /live/ws. The token comes in
    # the FIRST message (never the URL, which lands in access logs).
    from ws_auth import ws_token
    _tok = await ws_token(websocket, token)
    caller = await asyncio.to_thread(_authenticate_ws, _tok, user_id)
    if caller is None:
        await websocket.close(code=4401)  # unauthorized
        return
    # Column attributes are already loaded, so this is safe after the auth
    # helper closed its session. Used to label the incoming-call push.
    caller_name = caller.username or "Someone"
    # So the callee's phone can show ITS OWN saved name for the caller.
    caller_phone = caller.phone or ""

    # Register the now-authenticated socket. (We register here rather than via
    # connect_user() because that helper also calls websocket.accept(), and we
    # already accepted above to run the auth check.)
    uid = int(user_id)
    connected_users[uid].append(websocket)
    if seal:
        # An Aluta that opens sealed group messages (see seal_sockets).
        from websocket_manager import seal_sockets
        seal_sockets.add(websocket)
    print(f"✅ User {uid} connected. Total sockets: {len(connected_users[uid])}")

    # First socket = they just came online → one-shot "tell me when they're
    # online" watches fire (WS + push to each watcher, then end).
    if len(connected_users[uid]) == 1:
        try:
            from online_watch import fire_online_watches
            asyncio.get_running_loop().run_in_executor(
                None, fire_online_watches, uid)
        except Exception:
            pass
        # Daily rhythms: remember when they woke; open any "next time we're
        # together" heart with someone who's already here.
        try:
            import rhythms
            loop = asyncio.get_running_loop()
            loop.run_in_executor(None, rhythms.record_first_online, uid)
            here = [k for k, v in connected_users.items() if v and k != uid]
            loop.run_in_executor(None, rhythms.open_together_hearts, uid, here)
        except Exception:
            pass
    # Server-first updates: every (re)connect hears the latest published
    # builds, so someone offline at publish time is told the moment they
    # come back (the app prompts once per build, then re-reminds every 6 h).
    try:
        from routers.releases import is_beta, latest_versions
        # The beta circle hears the beta build while it's ahead.
        beta = await asyncio.get_running_loop().run_in_executor(
            None, is_beta, uid)
        # (It reads the published builds from disk: off the loop too.)
        versions = await asyncio.get_running_loop().run_in_executor(
            None, lambda: latest_versions(beta=beta))
        await websocket.send_json({"type": "app_versions",
                                   "versions": versions})
    except Exception:
        pass
    # Messages that reached them while they were away → delivered now (the
    # senders' ticks turn grey-double), even if no push got through.
    try:
        from delivery import deliver_pending
        asyncio.get_running_loop().run_in_executor(None, deliver_pending, uid)
    except Exception:
        pass
    # Messages held for this user's morning whose time has come.
    try:
        from morning import release_for
        asyncio.get_running_loop().run_in_executor(None, release_for, uid)
    except Exception:
        pass

    # Re-deliver any "listen together" invite that arrived while this user was
    # offline. The invite is otherwise a fire-and-forget WS event, so a listener
    # who was closed when it was sent never saw it and the host waited forever.
    try:
        from live_session import MANAGER as _LIVE
        from routers.live import _blocked as _lv_blocked, _in_group as _lv_in
        def _invite(s, rejoin=False):
            return {
                "type": "live_invite",
                "data": {
                    "session_id": s.session_id,
                    "host_id": s.host_id,
                    "host_username": s.host_username,
                    "track": s.track,
                    "rejoin": rejoin,
                },
            }

        async def _reinvite_later(sid: str):
            # Someone who was IN this session: their connection blip rejoins
            # on its own within seconds — re-inviting at once popped the
            # invite up mid-session on every reconnect. Still out after 20 s
            # (their app was closed) → the invite is their way back in.
            await asyncio.sleep(20)
            s2 = _LIVE.get(sid)
            if (s2 is not None and uid not in s2.connections
                    and s2.host_id in s2.connections
                    and uid not in s2.declined_ids):
                await notify_user(uid, _invite(s2, rejoin=True))

        for s in _LIVE.pending_invites_for(uid):
            if await asyncio.to_thread(_lv_blocked, uid, s.host_id):
                continue  # a block since the invite: it's gone for them
            if uid in s.joined_ids:
                t = asyncio.get_running_loop().create_task(
                    _reinvite_later(s.session_id))
                _REINVITE_TASKS.add(t)  # keep it alive till it's done
                t.add_done_callback(_REINVITE_TASKS.discard)
                continue
            await notify_user(uid, _invite(s))
        # Also surface any OPEN "Listening Room" a friend is hosting right now, so
        # a user who comes online mid-room sees the drop-in card immediately
        # (the same info GET /live/rooms returns on a fresh friend-list load).
        _fids = await asyncio.to_thread(_friend_ids, uid)
        for s in _LIVE.open_rooms_for(uid, _fids):
            if s.conversation_id is not None and \
                    not await asyncio.to_thread(
                        _lv_in, uid, s.conversation_id):
                continue  # left / removed from that group since it opened
            await notify_user(uid, {
                "type": "live_room_available",
                "data": {
                    "session_id": s.session_id,
                    "host_id": s.host_id,
                    "host_username": s.host_username,
                    "track": s.track,
                },
            })
    except Exception:
        pass

    try:
        while True:
            # Client may send lightweight realtime events (e.g. "typing").
            # Previously the payload was received and discarded, so the peer
            # never saw the typing indicator — relay it here.
            raw = await websocket.receive_text()
            try:
                data = json.loads(raw)
            except Exception:
                continue
            if not isinstance(data, dict):
                continue

            etype = data.get("type")
            if etype == "client_info":
                # Which Aluta this person runs (sent on every connect).
                # Anyone who invited them to this version hears they're here.
                # (This socket's build: what it can be sent — compat.py.)
                try:
                    import compat
                    compat.note_socket_build(websocket, data.get("build"))
                except Exception:  # noqa: BLE001
                    pass
                try:
                    import app_installs
                    loop = asyncio.get_running_loop()
                    ver = str(data.get("version") or "")
                    inviters = await loop.run_in_executor(
                        None, app_installs.record, uid, ver,
                        data.get("build"), data.get("slot"))
                    for f in inviters:
                        line = f"{caller_name} is on Ozily {ver} now ✨"
                        await notify_user(f, {
                            "type": "partner_updated",
                            "data": {"from_id": uid,
                                     "from_username": caller_name,
                                     "version": ver, "line": line},
                        })
                        try:
                            await loop.run_in_executor(
                                None, send_push_to_user, f, {
                                "type": "partner_updated",
                                # (an Our Space partner, or a friend invited
                                # to update for Our Wallet Diary)
                                "title": "Ozily ✨",
                                "body": line,
                                "from_id": str(uid),
                                "from_name": caller_name,
                            })
                        except Exception:
                            pass
                except Exception:
                    pass
                continue
            if etype == "typing":
                to = data.get("to")
                conv = data.get("conv")
                if to is not None:
                    # Never across a block (typing is presence too), nor
                    # from a stranger: only someone who may message them.
                    try:
                        if await asyncio.to_thread(
                                _call_blocked, int(user_id), int(to)):
                            to = None
                    except Exception:
                        to = None
                if to is not None:
                    try:
                        await notify_user(
                            int(to),
                            {
                                "type": "typing",
                                "user_id": int(user_id),
                                "kind": str(data.get("kind") or "typing"),
                            },
                        )
                    except Exception:
                        pass
                elif conv is not None:
                    # Group typing → fan out to the other members of the group.
                    try:
                        cid = int(conv)
                        members, sender_phone, sender_name = \
                            await asyncio.to_thread(
                                _typing_info, cid, int(user_id))
                        kind = str(data.get("kind") or "typing")
                        avatar = str(data.get("avatar") or "")
                        for m in members:
                            if int(m) == int(user_id):
                                continue
                            # phone + name let each recipient show the typer's
                            # own phone-book first name on the group tile.
                            await notify_user(int(m), {
                                "type": "typing",
                                "user_id": int(user_id),
                                "conversation_id": str(cid),
                                "kind": kind,
                                "avatar": avatar,
                                "phone": sender_phone,
                                "name": sender_name,
                            })
                    except Exception:
                        pass
            elif etype in ("msg_pulse", "resend_request"):
                # msg_pulse: "look at this one" — the message rings on the
                # other side's OPEN chat. resend_request: "I don't have this
                # anymore, could you send it again?" to the one who has it.
                # Both carry what the message IS + when, never its content,
                # and only between people who are in that chat. Nobody there →
                # the sender is told at once (no queueing).
                try:
                    mid = int(data.get("message_id"))
                    to = data.get("to")
                    conv = data.get("conv")
                    cid = int(conv) if conv is not None else None
                    def _look():
                      import crud_conversations as cc
                      db = SessionLocal()
                      try:
                        m = _chat_message(db, mid, int(user_id),
                                          to=to, cid=cid)
                        sender = (db.query(User)
                                  .filter(User.id == int(user_id)).first())
                        phone = (sender.phone or "") if sender else ""
                        name = (sender.username or "") if sender else ""
                        targets = []
                        if m is not None:
                            if etype == "resend_request":
                                if to is not None:
                                    targets = [int(to)]
                            elif cid is not None:
                                targets = [int(x) for x in cc.member_ids(db, cid)
                                           if int(x) != int(user_id)]
                            elif to is not None:
                                targets = [int(to)]
                        # Presence is for mutual friends only, and nothing
                        # crosses a block: others count as "offline" (no
                        # away/online hint), blocked ones never get it.
                        import crud as _crud_p
                        _mutual = _crud_p._get_friend_ids(db, int(user_id))
                        _blocked = _crud_p._blocked_with(db, int(user_id))
                        targets = [t for t in targets if t not in _blocked]
                        kind = _msg_kind(m) if m is not None else "message"
                        sent_at = (m.timestamp.isoformat()
                                   if m is not None and m.timestamp else None)
                        owner = int(m.sender_id) if m is not None else None
                        return (m is not None, phone, name, targets,
                                _mutual, kind, sent_at, owner)
                      finally:
                        db.close()
                    (found, phone, name, targets, _mutual, kind, sent_at,
                     owner) = await asyncio.to_thread(_look)
                    counts = {"here": 0, "away": 0, "offline": 0}
                    for t in targets:
                        key = f"grp:{cid}" if cid is not None else f"dm:{int(user_id)}"
                        state = _presence_in(t, key)
                        if state == "away" and t not in _mutual:
                            state = "offline"
                        counts[state] += 1
                        # "Show to …" also reaches a friend who's in the app
                        # but in another chat / screen: a gentle nudge there
                        # ("… wants to show you a message · See"), instead
                        # of a dead-end "try again" for the sender. (A
                        # resend request stays live-only.)
                        nudge = (etype == "msg_pulse" and state == "away")
                        if state != "here" and not nudge:
                            continue
                        await notify_user(t, {
                            "type": etype,
                            **({"away": True} if nudge else {}),
                            "user_id": int(user_id),
                            "message_id": mid,
                            **({"conversation_id": str(cid)} if cid is not None else {}),
                            "kind": kind,
                            "sent_at": sent_at,
                            "owner_id": owner,
                            "phone": phone,
                            "name": name,
                        })
                    await notify_user(int(user_id), {
                        "type": ("msg_pulse_result" if etype == "msg_pulse"
                                 else "resend_result"),
                        "message_id": mid,
                        "found": found,
                        **counts,
                    })
                except Exception:
                    pass
            elif etype == "bond_ping":
                # Little live signals between two mutual friends, never
                # stored and never pushed:
                #   here / leave — "I'm in our chat" (the other side shows
                #       "Here together" only while they're in it too);
                #   touch / touch_end — holding the heart: they feel a
                #       lub-dub while their app is open.
                try:
                    to = int(data.get("to"))
                    kind = str(data.get("kind") or "")
                    if kind in ("here", "leave", "touch", "touch_end"):
                        ok = to in await asyncio.to_thread(
                            _friend_ids, int(user_id))
                        state = _presence_in(to, f"dm:{int(user_id)}")
                        live = (state == "here") if kind in ("here", "leave") \
                            else (state != "offline")
                        if ok and live:
                            await notify_user(to, {
                                "type": "bond_ping",
                                "user_id": int(user_id),
                                "kind": kind,
                            })
                except Exception:
                    pass
            elif etype == "active_conv":
                # The client reports which conversation it is actively viewing
                # (e.g. "dm:42" / "grp:7"), or null when it leaves. We skip the
                # new-message push for that chat while it's on screen.
                try:
                    set_active_conv(int(user_id), data.get("conv"))
                except Exception:
                    pass
            elif etype in _TUNE_SIGNALS:
                to = data.get("to")
                if to is not None:
                    try:
                        target = int(to)
                        me_id = int(user_id)
                        # Friends only (mutual) — a stranger can't knock —
                        # and a block (either way) stops tune-in asks too.
                        is_friend, blocked, name, phone = \
                            await asyncio.to_thread(_tune_check, me_id, target)
                        if not is_friend:
                            raise ValueError("not friends")
                        if blocked:
                            raise ValueError("blocked")
                        # Asking to tune in to a friend whose session I'm
                        # ALREADY part of (I dropped out — a closed app, a
                        # lost connection, Leave by mistake): they let me in
                        # before, so no second ask — straight back in, to the
                        # same session, right where it is now.
                        if etype == "tune_in_request":
                            from live_session import MANAGER as _LV
                            back = next(
                                (s for s in _LV.sessions.values()
                                 if s.host_id == target
                                 and me_id in s.allowed_ids
                                 # (a socket of mine the server still holds
                                 # is a dead one — my app is asking from
                                 # outside the session; joining replaces it)
                                 and target in s.connections), None)
                            if back is not None:
                                back.declined_ids.discard(me_id)
                                await notify_user(me_id, {
                                    "type": "tune_in_accept", "from": target})
                                await notify_user(me_id, {
                                    "type": "live_invite",
                                    "data": {
                                        "session_id": back.session_id,
                                        "host_id": back.host_id,
                                        "host_username": back.host_username,
                                        "track": back.track,
                                        "rejoin": True,
                                    },
                                })
                                raise _TuneHandled()
                        online = bool(connected_users.get(target))
                        # Their socket can look "online" while the app sleeps
                        # in the background (or the link silently died) — a
                        # socket-only ask was then never seen. Always push a
                        # tune-in ask too; an app in front shows the in-app
                        # card and ignores the push.
                        if etype == "tune_in_request" and online:
                            try:
                                if len(await asyncio.to_thread(
                                        _tokens_for, target)) > 0:
                                    await asyncio.to_thread(
                                        send_push_to_user, target, {
                                            "type": "tune_in_request",
                                            "from_id": str(me_id),
                                            "from_name": name,
                                            "sender_phone": phone,
                                            "title": str(data.get("title") or "")[:120],
                                        })
                            except Exception:
                                pass
                        if etype == "tune_in_cancel":
                            # The asker stopped waiting. Push it too, so a
                            # backgrounded / closed phone drops the stale
                            # "wants to tune in" banner — and, when the ask
                            # simply went unanswered, leaves a gentle "they
                            # wanted to listen along" note in its place.
                            try:
                                if len(await asyncio.to_thread(
                                        _tokens_for, target)) > 0:
                                    await asyncio.to_thread(
                                        send_push_to_user, target, {
                                            "type": "tune_in_cancel",
                                            "from_id": str(me_id),
                                            "from_name": name,
                                            "sender_phone": phone,
                                            "missed": "1" if data.get("missed") else "",
                                            "title": str(data.get("title") or "")[:120],
                                        })
                            except Exception:
                                pass
                        if etype == "tune_in_request" and not online:
                            # App closed → ask by push (with Let them in /
                            # Not now buttons); tell the asker it went out.
                            try:
                                has_token = len(await asyncio.to_thread(
                                    _tokens_for, target)) > 0
                            except Exception:
                                has_token = False
                            if has_token:
                                await asyncio.to_thread(send_push_to_user, target, {
                                    "type": "tune_in_request",
                                    # NB: 'from' is a RESERVED FCM data key
                                    # (FCM rejects the whole push with 400).
                                    "from_id": str(me_id),
                                    "from_name": name,
                                    "sender_phone": phone,
                                    "title": str(data.get("title") or "")[:120],
                                })
                                await notify_user(me_id, {
                                    "type": "tune_in_pushed",
                                    "from": target,
                                })
                            else:
                                await notify_user(me_id, {
                                    "type": "tune_in_unreachable",
                                    "from": target,
                                })
                        else:
                            payload = {k: v for k, v in data.items() if k != "to"}
                            payload["from"] = me_id
                            payload["name"] = name
                            payload["phone"] = phone
                            await notify_user(target, payload)
                    except Exception:
                        pass
            elif etype in _CALL_SIGNALS:
                # Aluta voice-call signaling (WebRTC). Relay the whole payload
                # to the target user, stamping who it's `from`, so the two
                # peers can negotiate an internet call in real time. The server
                # is a pure relay here — no media ever passes through it.
                to = data.get("to")
                if to is not None and etype == "call_offer":
                    # A block (either way): the call never rings them. The
                    # caller just hears "can't be reached", like a phone off.
                    # A call needs SOME link: a contact (either side) or a
                    # shared chat — never a stranger ringing a guessed id.
                    try:
                        _blk = await asyncio.to_thread(
                            _call_blocked, int(user_id), int(to))
                    except Exception:
                        _blk = False
                    if _blk:
                        try:
                            await notify_user(int(user_id), {
                                "type": "call_unreachable", "to": int(to)})
                        except Exception:
                            pass
                        to = None
                if to is not None:
                    payload = {k: v for k, v in data.items() if k != "to"}
                    payload["from"] = int(user_id)
                    if etype == "call_offer":
                        payload["caller_phone"] = caller_phone
                    try:
                        await notify_user(int(to), payload)
                    except Exception:
                        pass
                    # Wake the callee if their app is backgrounded/closed — only
                    # for the initial offer (that's what starts the ringing).
                    # Runs off the event loop so a slow FCM call never stalls
                    # signaling.
                    # A re-offer (killed-app rejoin re-negotiation) must NOT ring
                    # again — the callee is already online and connecting. Skip
                    # the push + reachability signals; the WS relay above is all
                    # it needs. Otherwise the callee gets a fresh ringing
                    # notification mid-call.
                    if etype == "call_offer" and not data.get("reoffer"):
                        # Give the caller honest feedback about whether the
                        # friend can even be rung, instead of a silent 45s
                        # ring-out. Two facts decide it:
                        #   ws_online  — the friend has a live app socket, so the
                        #                offer we just relayed will ring in-app
                        #                (their client also sends call_ringing).
                        #   has_token  — the friend has a device push token, so a
                        #                closed/backgrounded app can still be woken
                        #                to ring.
                        ws_online = bool(connected_users.get(int(to)))
                        try:
                            has_token = len(await asyncio.to_thread(
                                _tokens_for, int(to))) > 0
                        except Exception:
                            has_token = False

                        if not ws_online and not has_token:
                            # No live app AND no way to push — the friend is
                            # fully offline. Tell the caller now; it never rang.
                            try:
                                await notify_user(int(user_id), {
                                    "type": "call_unreachable",
                                    "to": int(to),
                                })
                            except Exception:
                                pass
                        else:
                            if not ws_online and has_token:
                                # Their app is closed; only a push can reach them.
                                # Let the caller know we're ringing their phone
                                # (we can't confirm it actually rings).
                                try:
                                    await notify_user(int(user_id), {
                                        "type": "call_delivered",
                                        "to": int(to),
                                    })
                                except Exception:
                                    pass
                            if has_token:
                                try:
                                    asyncio.create_task(asyncio.to_thread(
                                        send_push_to_user,
                                        int(to),
                                        {
                                            # NB: 'from' is a RESERVED FCM data
                                            # key — including it makes FCM reject
                                            # the whole message with HTTP 400, so
                                            # the ringing push never rings. Use
                                            # 'caller_id' instead.
                                            "type": "call_offer",
                                            "caller_id": str(user_id),
                                            "caller_name": caller_name,
                                        },
                                    ))
                                except Exception:
                                    pass
                    elif etype in (
                        "call_cancel", "call_end",
                        "call_decline", "call_busy",
                    ):
                        # The call ended: push a dismiss so a killed/backgrounded
                        # callee's ringing notification stops instead of ringing
                        # out the full 45s window.
                        # (Only from someone who could have called them: a
                        # stranger can't keep waking a phone by its id.)
                        try:
                            try:
                                _stop = await asyncio.to_thread(
                                    _call_blocked, int(user_id), int(to))
                            except Exception:
                                _stop = False  # can't tell: stop the ringing
                            if not _stop:
                                asyncio.create_task(asyncio.to_thread(
                                    send_push_to_user,
                                    int(to),
                                    {"type": etype},
                                ))
                        except Exception:
                            pass
            elif etype == "now_playing":
                # Live "now playing" presence: the client sends this when its
                # track or play/pause state changes. Fan it out to friends only.
                await _now_playing_update(
                    uid,
                    data.get("track"),
                    bool(data.get("playing")),
                    caller_name,
                    data.get("audience"),  # None = everyone, else allowed ids
                )
            elif etype == "group_call_start":
                room_id = _to_int(data.get("room"))
                if room_id is not None:
                    await _group_start(room_id, uid, caller_name)
            elif etype == "group_call_join":
                room_id = _to_int(data.get("room"))
                if room_id is not None:
                    await _group_join(room_id, uid)
            elif etype == "group_call_leave":
                room_id = _to_int(data.get("room"))
                if room_id is not None:
                    await _group_leave(room_id, uid)
            elif etype in _GROUP_RELAY:
                # Per-peer mesh negotiation (offer/answer/ice) → relay to `to`.
                to = _to_int(data.get("to"))
                # Only between two people in the same live group call (both
                # joined) — never a free relay to any id.
                if to is not None and not any(
                        uid in r and to in r for r in _group_rooms.values()):
                    to = None
                if to is not None:
                    payload = {k: v for k, v in data.items() if k != "to"}
                    payload["from"] = uid
                    try:
                        await notify_user(int(to), payload)
                    except Exception:
                        pass
            # (Other event types are still accepted and ignored, keeping the
            #  socket alive as a heartbeat.)

    except WebSocketDisconnect:
        disconnect_user(user_id, websocket)
        # If this was the user's last socket, drop them from any group calls so
        # the remaining participants tear down that peer connection.
        if not connected_users.get(uid):
            try:
                await _group_cleanup_user(uid)
            except Exception:
                pass
            # Last socket gone → they're no longer listening; clear presence and
            # tell friends so the "Listening now" zone drops them.
            try:
                await _now_playing_update(uid, None, False, caller_name)
            except Exception:
                pass
            # No sockets left → not actively viewing any chat.
            try:
                clear_active_conv(uid)
            except Exception:
                pass
