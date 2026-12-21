from fastapi import APIRouter, Depends, HTTPException, Request, status
from sqlalchemy.orm import Session
from typing import List
from datetime import datetime, timezone
import re
import json
from models import BlockStatus
from database import get_db
from models import User, MuteStatus, Friend, UserContactBook, UserTrackOverrides
import crud, schemas
from schemas import UserOut  # Ensure this contains fields like id, email, username, is_online
from auth import get_current_user, get_password_hash, verify_password

router = APIRouter()


def _phone_keys(p: str) -> set:
    """Match keys for a phone number. Prefers the FULL E.164 digits (country
    code + national number) — the modern, cross-country-correct key — and also
    includes the last 9 digits as a fallback so numbers stored before the E.164
    switch (no country code) still match."""
    digits = re.sub(r"\D", "", p or "")
    keys = set()
    if len(digits) >= 8:
        keys.add(digits)          # full E.164 (e.g. 255765123456)
    if len(digits) >= 9:
        keys.add(digits[-9:])     # legacy fallback (national tail)
    return keys


@router.post("/users/contacts/sync", tags=["Users"])
def sync_contacts(
    payload: schemas.ContactsSync,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Match phone-book numbers against registered users and auto-add the ones
    found as friends. Returns the matched users + how many were newly added, so
    a user only ever discovers people already in their own contacts — never the
    whole registered-user table."""
    contact_keys = set()
    for p in payload.phones:
        contact_keys |= _phone_keys(p)
    if not contact_keys:
        return {"matched": [], "added": 0}
    candidates = (
        db.query(User)
        .filter(User.phone.isnot(None), User.id != current_user.id)
        .all()
    )
    matched = [u for u in candidates if _phone_keys(u.phone) & contact_keys]
    added = 0
    for u in matched:
        # MY side only: they're in my phone book. They become a full friend
        # when they've saved me too (their own sync / add adds their side).
        exists = (
            db.query(Friend)
            .filter(Friend.user_id == current_user.id, Friend.friend_id == u.id)
            .first()
        )
        if not exists:
            db.add(Friend(user_id=current_user.id, friend_id=u.id))
            added += 1
    if added:
        db.commit()
    # They're in my phone book, so name / photo / number — never their email.
    return {
        "matched": [{"id": u.id, "username": u.username,
                     "avatar_url": u.avatar_url, "phone": u.phone}
                    for u in matched],
        "added": added,
    }

@router.post("/users/contacts/names", tags=["Users"])
def upload_contact_names(
    payload: schemas.ContactNamesUpload,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """The phone uploads its number→saved-name map (already normalised keys) so
    the DESKTOP app can show the user's own saved contact names. Private to the
    user — one row per user, replaced on each sync."""
    names = payload.names or {}
    data = json.dumps({str(k): str(v) for k, v in names.items()})
    row = (
        db.query(UserContactBook)
        .filter(UserContactBook.user_id == current_user.id)
        .first()
    )
    if row:
        row.data = data
    else:
        db.add(UserContactBook(user_id=current_user.id, data=data))
    db.commit()
    return {"ok": True, "count": len(names)}


@router.get(
    "/users/contacts/names",
    response_model=schemas.ContactNamesOut,
    tags=["Users"],
)
def get_contact_names(
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """The desktop app downloads the user's saved-name map after QR login."""
    row = (
        db.query(UserContactBook)
        .filter(UserContactBook.user_id == current_user.id)
        .first()
    )
    names = {}
    if row and row.data:
        try:
            parsed = json.loads(row.data)
            if isinstance(parsed, dict):
                names = {str(k): str(v) for k, v in parsed.items()}
        except Exception:
            names = {}
    return schemas.ContactNamesOut(names=names)


@router.post("/users/track-overrides", tags=["Users"])
def upload_track_overrides(
    payload: schemas.TrackOverridesUpload,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """The app backs up the user's edited song details (custom title/artist/…)
    so they survive a reinstall/update or a new device on the same account.
    Private to the user — one row per user, replaced on each sync. The client
    only pushes AFTER it has pulled and merged the server copy, so a full
    replace here never loses server-side edits."""
    overrides = payload.overrides or {}
    # Store verbatim (values are the client's compact {t,a,al,g,y} maps).
    data = json.dumps({str(k): v for k, v in overrides.items() if isinstance(v, dict)})
    row = (
        db.query(UserTrackOverrides)
        .filter(UserTrackOverrides.user_id == current_user.id)
        .first()
    )
    if row:
        row.data = data
    else:
        db.add(UserTrackOverrides(user_id=current_user.id, data=data))
    db.commit()
    return {"ok": True, "count": len(overrides)}


@router.get(
    "/users/track-overrides",
    response_model=schemas.TrackOverridesOut,
    tags=["Users"],
)
def get_track_overrides(
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """The app pulls the user's backed-up song-detail edits after login and
    merges them into local storage (local edits win on conflict)."""
    row = (
        db.query(UserTrackOverrides)
        .filter(UserTrackOverrides.user_id == current_user.id)
        .first()
    )
    overrides = {}
    if row and row.data:
        try:
            parsed = json.loads(row.data)
            if isinstance(parsed, dict):
                overrides = {
                    str(k): v for k, v in parsed.items() if isinstance(v, dict)
                }
        except Exception:
            overrides = {}
    return schemas.TrackOverridesOut(overrides=overrides)


# ---------------------------
# Routes
# ---------------------------

@router.get("/users/me", response_model=UserOut, tags=["Users"])
def read_users_me(request: Request, db: Session = Depends(get_db),
                  current_user: User = Depends(get_current_user)):
    # A day the app was opened, and from which install (trust.py): how
    # established the account is when people agree on shared things.
    import trust
    trust.note_activity(db, current_user, request)
    return current_user


def _sid_of_request(request: Request):
    """The device session (sid) of the token on [request], if any."""
    auth = (request.headers.get("authorization") or "")
    tok = auth[7:] if auth.lower().startswith("bearer ") else ""
    if not tok:
        return None
    try:
        from jose import jwt as _jwt
        from config import SECRET_KEY, ALGORITHM
        return _jwt.decode(tok, SECRET_KEY, algorithms=[ALGORITHM]).get("sid")
    except Exception:
        return None


# Update own profile: username / phone / password. Email is immutable.
@router.patch("/users/me/update", response_model=UserOut, tags=["Users"])
def update_profile(
    payload: schemas.UserUpdate,
    request: Request,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    if payload.username is not None:
        new_username = payload.username.strip()
        if new_username and new_username != current_user.username:
            if len(new_username) > 60:
                raise HTTPException(
                    status_code=400,
                    detail="Enter a username (up to 60 characters).")
            clash = (
                db.query(User)
                .filter(User.username == new_username, User.id != current_user.id)
                .first()
            )
            if clash:
                raise HTTPException(status_code=400, detail="Username already taken")
            current_user.username = new_username

    if payload.phone is not None:
        new_phone = payload.phone.strip()
        if new_phone:
            # Must be valid E.164 and unique (it's the contact-discovery key).
            if not re.fullmatch(r"\+\d{8,15}", new_phone):
                raise HTTPException(
                    status_code=400,
                    detail="Enter a valid phone number with country code (e.g. +255…).",
                )
            if new_phone != (current_user.phone or ""):
                # Not another account's (or one left behind by another email
                # lately), and not too many changes (phone_binding.py).
                import phone_binding
                phone_binding.check_free(db, new_phone, current_user.email,
                                         user_id=current_user.id)
                if current_user.phone:
                    phone_binding.check_change_allowed(db, current_user)
                    phone_binding.note_change(db, current_user)
                    phone_binding.release(db, current_user, current_user.phone)
                phone_binding.bind(db, current_user, new_phone)
                current_user.phone = new_phone
        else:
            if current_user.phone:
                import phone_binding
                phone_binding.release(db, current_user, current_user.phone)
            current_user.phone = None

    if payload.avatar_url is not None:
        current_user.avatar_url = payload.avatar_url.strip() or None

    if payload.new_password:
        if not payload.current_password or not verify_password(
            payload.current_password, current_user.hashed_password
        ):
            raise HTTPException(status_code=400, detail="Current password is incorrect")
        from auth import check_new_password
        check_new_password(payload.new_password)
        current_user.hashed_password = get_password_hash(payload.new_password)
        current_user.must_change_password = False
        # A new password signs out every OTHER device (this one stays), like
        # a reset does — someone with the old one is out.
        import device_sessions as sessions
        sessions.revoke_all(db, current_user.id,
                            keep_sid=_sid_of_request(request))

    db.commit()
    db.refresh(current_user)
    return current_user


# Permanently delete the account and wipe the user's data from the server.
@router.delete("/users/me", tags=["Users"])
def delete_account(
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    user = db.query(User).filter(User.id == current_user.id).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    hard_delete_user(db, user)
    return {"detail": "Account deleted"}


def hard_delete_user(db: Session, user: User) -> None:
    """Permanently delete one account and its server data (the user's own
    request, or the end of an admin's 7-day delete freeze)."""
    from models import Message, MediaAsset

    # Its number stays bound to its email (hashes only) for the hold time,
    # so it can't reappear at once on another account (phone_binding.py).
    import phone_binding
    phone_binding.release(db, user, user.phone)

    # 🔒 Its memory backup leaves the bucket (backup_media.py).
    import backup_media
    backup_media.forget_all(db, user.id)

    # Wipe attachment blobs referenced by this user's messages.
    msgs = (
        db.query(Message)
        .filter((Message.sender_id == user.id) | (Message.receiver_id == user.id))
        .all()
    )
    asset_ids = [
        m.media_url.rsplit("/", 1)[-1]
        for m in msgs
        if m.media_url and m.media_url.startswith("/attachments/")
    ]
    if asset_ids:
        db.query(MediaAsset).filter(MediaAsset.id.in_(asset_ids)).delete(
            synchronize_session=False
        )

    # 🔒 Morning messages still waiting from / for this account (they have
    # no link to the user row), and the Our Space key groups it belonged to
    # with every member's copy: nothing sealed outlives the account.
    from sqlalchemy import or_
    from models import (HeldMessage, SealScope, SealScopeEpoch, SealScopeGrant,
                        SealScopeKey)
    db.query(HeldMessage).filter(
        (HeldMessage.sender_id == user.id)
        | (HeldMessage.receiver_id == user.id)
    ).delete(synchronize_session=False)
    uid = str(user.id)
    gone = [s for (s,) in db.query(SealScope.scope).filter(or_(
        SealScope.scope.like(f"{uid},%"),
        SealScope.scope.like(f"%,{uid}"),
        SealScope.scope.like(f"%,{uid},%"),
    )).all() if uid in s.split(",")]
    # …and the key of this account's Stories (every viewer's copy).
    gone.append(f"s:{uid}")
    if gone:
        db.query(SealScopeEpoch).filter(SealScopeEpoch.scope.in_(gone)).delete(
            synchronize_session=False)
        db.query(SealScopeKey).filter(SealScopeKey.scope.in_(gone)).delete(
            synchronize_session=False)
        db.query(SealScope).filter(SealScope.scope.in_(gone)).delete(
            synchronize_session=False)
        db.query(SealScopeGrant).filter(SealScopeGrant.scope.in_(gone)).delete(
            synchronize_session=False)
    db.query(SealScopeGrant).filter(SealScopeGrant.user_id == user.id).delete(
        synchronize_session=False)
    # (Copies of older group keys someone handed this account.)
    db.query(SealScopeKey).filter(SealScopeKey.user_id == user.id).delete(
        synchronize_session=False)
    # Who a big group's / someone's Stories key was made for: not this
    # account any more.
    for row in db.query(SealScopeEpoch).filter(
            SealScopeEpoch.members.like(f"%{uid}%")).all():
        ids = [x for x in (row.members or "").split(",") if x]
        if uid in ids:
            row.members = ",".join(x for x in ids if x != uid)

    # 👛 Their place in shared wallets (the groups keep their records), the
    # key that locked their Wallet Diary on phones, and what they sent as
    # feedback.
    import our_wallet
    from models import Feedback, WalletVaultKey, WalletFormatVote, WalletSyncEvent
    our_wallet.forget_user(db, user.id)
    # Their votes on Wallet Diary formats (shapes only, no values) go too;
    # formats already learned by everyone stay.
    db.query(WalletFormatVote).filter(WalletFormatVote.user_id == user.id).delete(
        synchronize_session=False)
    db.query(WalletVaultKey).filter(WalletVaultKey.user_id == user.id).delete(
        synchronize_session=False)
    # Their devices' sealed Wallet Diary changes (unreadable here) go too.
    db.query(WalletSyncEvent).filter(WalletSyncEvent.user_id == user.id).delete(
        synchronize_session=False)
    db.query(Feedback).filter(Feedback.user_id == user.id).delete(
        synchronize_session=False)

    # Their invitations go too; who they brought keeps their account, just
    # not the "brought you here" line.
    from models import Invite
    db.query(Invite).filter(Invite.inviter_id == user.id).delete(
        synchronize_session=False)
    db.query(User).filter(User.invited_by == user.id).update(
        {User.invited_by: None}, synchronize_session=False)

    # Deleting the user cascades their messages (ORM relationship) and their
    # friend / mute / block rows (FK ON DELETE CASCADE).
    db.delete(user)
    db.commit()

@router.get("/users/", response_model=List[schemas.PublicUser], tags=["Users"])
def get_all_users_except_current(current_user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    # My own circle only — this used to list EVERY registered account with its
    # email and phone, against "you never see every user by default".
    return crud.get_all_users(db, current_user.id)

@router.post("/users/me/online", tags=["Users"])
def set_user_online_status(is_online: bool, tz_offset: int | None = None, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    # Their clock (UTC offset, minutes) — "deliver at their morning" uses it.
    if tz_offset is not None:
        try:
            from morning import save_offset
            save_offset(db, current_user.id, int(tz_offset))
        except Exception:
            db.rollback()
    current_user.is_online = is_online
    if not is_online:
        current_user.last_seen = datetime.now(timezone.utc)
    db.commit()
    return {"message": f"User '{current_user.username}' online status updated to {is_online}"}

def _share_a_chat(db: Session, a: int, b: int) -> bool:
    # A group together (a 1:1 thread is not a link of its own).
    return crud.share_a_group(db, a, b)


@router.get("/users/{user_id}/wake", tags=["Users"])
def get_user_wake(user_id: int, db: Session = Depends(get_db),
                  current_user: User = Depends(get_current_user)):
    """Their usual wake time (minutes after midnight UTC) for a heart that
    opens "when she wakes up" — mutual friends who may see their last seen
    only; otherwise (or too few days yet) null."""
    import privacy
    import rhythms
    if not crud.are_mutual(db, user_id, current_user.id) or \
            not privacy.last_seen_visible(db, user_id, current_user.id):
        return {"utc_minute": None}
    return {"utc_minute": rhythms.usual_wake_minute(db, user_id)}


@router.get("/users/{user_id}/status", tags=["Users"])
def get_user_status(user_id: int, db: Session = Depends(get_db),
                    current_user: User = Depends(get_current_user)):
    """Online / last seen for the chat header. Signed-in only, and "last
    seen" follows both people's privacy choice (privacy.py) — hidden comes
    back as null, so nothing tells the viewer it was hidden. When visible
    and they're offline, also the last song they played (within a day, if
    the viewer was allowed to see it)."""
    import privacy
    from websocket_manager import get_last_played_for
    user = db.query(User).filter(User.id == user_id).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    me = current_user.id
    mutual = crud.are_mutual(db, user.id, me)
    # Online is presence too — mutual friends (no block) only; anyone else
    # simply sees nothing, never a hint.
    online = bool(mutual and user.is_online
                  and crud.is_recently_active(user.last_seen))
    seen = privacy.last_seen_visible(db, user.id, me)
    last_track = None
    if seen and not online:
        try:
            if _shares_listening_with(db, user.id, current_user.id):
                last_track = get_last_played_for(user.id, current_user.id)
        except Exception:
            last_track = None
    # Their clock (UTC offset, minutes) so a long-distance friend's header can
    # say "🌙 2:14 AM there" — under the same privacy as last seen, and only
    # when their app has actually reported it.
    tz = None
    if seen:
        try:
            from models import UserClock
            row = db.query(UserClock).filter(
                UserClock.user_id == user.id).first()
            tz = int(row.tz_offset_min) if row is not None else None
        except Exception:
            tz = None
    return {"user_id": user.id, "is_online": online,
            "last_seen": (user.last_seen.isoformat()
                          if (seen and user.last_seen) else None),
            "last_track": last_track,
            "tz_offset": tz,
            # Their number only to someone who already has a link to them: a
            # contact (either side) or a fellow group member — never to a
            # stranger guessing ids.
            "phone": (user.phone if (user.id == me
                                     or user.id in crud._get_contact_ids(db, me)
                                     or _share_a_chat(db, me, user.id))
                      else None),
            "avatar_url": user.avatar_url}

@router.get("/users/friends/unread_counts", response_model=List[schemas.FriendWithUnread], tags=["Users"])
def get_friends_with_unread_counts(
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user)
):
    return crud.get_friends_with_unread_counts(db, current_user.id)


def _is_friend(db: Session, a: int, b: int) -> bool:
    """Has [a] added [b] (a's side)? — "Add" vs "Message" in lookup, and
    idempotent adds. Mutual friendship is crud.are_mutual."""
    return db.query(Friend).filter(
        Friend.user_id == a, Friend.friend_id == b).first() is not None


@router.get("/users/lookup", tags=["Users"])
def lookup_user(
    q: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Find ONE user to add as a friend, by EXACT @username or full phone number
    (no partial/browse search — strangers stay undiscoverable). Used by the
    desktop/web 'Add friend' flow where there's no phone-book to scan."""
    query = (q or "").strip()
    if not query:
        raise HTTPException(status_code=400, detail="Enter a username or phone number")
    user = None
    # Treat it as a phone number when it looks like one; else an exact username.
    digits = re.sub(r"\D", "", query)
    if query.startswith("+") or len(digits) >= 8:
        keys = _phone_keys(query)
        if keys:
            candidates = (
                db.query(User)
                .filter(User.phone.isnot(None), User.id != current_user.id)
                .all()
            )
            for u in candidates:
                if _phone_keys(u.phone) & keys:
                    user = u
                    break
    if user is None:
        # Exact, case-insensitive username match (ilike with no wildcards).
        # Escape % and _ so "a%" can't browse every username starting with a.
        esc = (query.replace("\\", "\\\\").replace("%", "\\%")
               .replace("_", "\\_"))
        user = (
            db.query(User)
            .filter(User.username.ilike(esc, escape="\\"),
                    User.id != current_user.id)
            .first()
        )
    if user is None:
        raise HTTPException(status_code=404, detail="No Ozily user with that username or number")
    friend = crud.are_mutual(db, current_user.id, user.id)
    added = _is_friend(db, current_user.id, user.id)
    by_phone = bool(query.startswith("+") or len(digits) >= 8)
    # 🔒 A stranger found by @username shows name + photo only — never their
    # email, and their phone only if I searched by that very number (I
    # already know it). Friends see what they'd see anyway.
    return {
        "user": {
            "id": user.id,
            "username": user.username,
            "avatar_url": user.avatar_url,
            "is_online": crud.looks_online(user) if friend else False,
            "phone": user.phone if (friend or by_phone) else None,
        },
        # "Message" once I've added them; mutual = full friends.
        "is_friend": added,
        "mutual": friend,
    }


@router.get("/users/friends/listening", tags=["Users"])
def friends_listening(
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Friends who are playing music RIGHT NOW — the snapshot that seeds the
    'Listening now' zone on load (live updates then arrive over the WebSocket as
    'friend_now_playing'). Returns [{user_id, username, avatar_url, track}]."""
    from websocket_manager import get_now_playing_for
    out = []
    for fid in crud._get_friend_ids(db, current_user.id):
        track = get_now_playing_for(int(fid), current_user.id)
        if not track:
            continue
        u = db.query(User).filter(User.id == fid).first()
        if not u:
            continue
        out.append({
            "user_id": int(fid),
            "username": u.username,
            "avatar_url": u.avatar_url,
            "track": track,
        })
    return {"listening": out}


@router.post("/users/friends/add", tags=["Users"])
def add_friend(
    payload: schemas.FriendAdd,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Add a friend instantly (mutual — both can chat). Idempotent."""
    target_id = payload.user_id
    if target_id == current_user.id:
        raise HTTPException(status_code=400, detail="You can't add yourself")
    target = db.query(User).filter(User.id == target_id).first()
    if not target:
        raise HTTPException(status_code=404, detail="User not found")
    if not _is_friend(db, current_user.id, target_id):
        db.add(Friend(user_id=current_user.id, friend_id=target_id))
        db.commit()
    return {"ok": True, "user": schemas.PublicUser.model_validate(target).model_dump()}


@router.delete("/users/friends/{friend_id}", tags=["Users"])
def remove_friend(
    friend_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Remove someone from your circle (drops the friendship for both sides)."""
    db.query(Friend).filter(
        ((Friend.user_id == current_user.id) & (Friend.friend_id == friend_id))
        | ((Friend.user_id == friend_id) & (Friend.friend_id == current_user.id))
    ).delete(synchronize_session=False)
    db.commit()
    return {"ok": True}

@router.post("/users/{friend_id}/mute", tags=["Users"])
def toggle_mute(friend_id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    mute = db.query(MuteStatus).filter_by(user_id=current_user.id, muted_user_id=friend_id).first()

    if mute:
        db.delete(mute)  # Unmute
        db.commit()
        return {"muted": False}
    else:
        new_mute = MuteStatus(user_id=current_user.id, muted_user_id=friend_id)
        db.add(new_mute)
        db.commit()
        return {"muted": True}
    
@router.get("/block/{user_id}", response_model=bool)
def have_i_blocked(user_id: int, db: Session = Depends(get_db),
                   current_user: User = Depends(get_current_user)):
    """Did I block {user_id}? (Only my own side — whether THEY blocked me is
    never revealed.)"""
    return db.query(BlockStatus).filter_by(
        user_id=current_user.id, blocked_user_id=user_id).first() is not None


def _toggle_block(db: Session, me: int, blocked_user_id: int) -> bool:
    """The database part of a block / unblock. True = blocked now."""
    block = db.query(BlockStatus).filter_by(
        user_id=me,
        blocked_user_id=blocked_user_id
    ).first()

    if block:
        db.delete(block)
        db.commit()
        return False  # Unblocked
    else:
        new_block = BlockStatus(user_id=me, blocked_user_id=blocked_user_id)
        db.add(new_block)
        db.commit()
        # A bond request still pending between them is withdrawn.
        try:
            from models import BondRequest
            from sqlalchemy import or_, and_
            db.query(BondRequest).filter(
                BondRequest.status == "pending",
                or_(and_(BondRequest.from_user_id == me,
                         BondRequest.to_user_id == blocked_user_id),
                    and_(BondRequest.from_user_id == blocked_user_id,
                         BondRequest.to_user_id == me)),
            ).update({BondRequest.status: "cancelled"},
                     synchronize_session=False)
            db.commit()
        except Exception:
            db.rollback()
        return True  # Blocked


@router.post("/block/{blocked_user_id}", response_model=bool)
async def toggle_block_user(
    blocked_user_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user)
):
    me = current_user.id
    if blocked_user_id == me:
        raise HTTPException(status_code=400, detail="You can't block yourself")
    # Database work off the event loop, so it never holds everyone else up.
    from starlette.concurrency import run_in_threadpool
    if not await run_in_threadpool(_toggle_block, db, me, blocked_user_id):
        return False  # Unblocked
    # Whatever is live between the two stops now, not at the next join:
    # their 1:1 Listen Together / circle room, and a call in progress
    # (each side gets the other's hang-up; an idle phone ignores it).
    try:
        from routers.live import cut_pair
        await cut_pair(me, blocked_user_id)
    except Exception:
        pass
    try:
        from websocket_manager import safe_notify_user
        safe_notify_user(blocked_user_id, {"type": "call_end", "from": me})
        safe_notify_user(me, {"type": "call_end", "from": blocked_user_id})
    except Exception:
        pass
    return True  # Blocked


@router.get("/users/{user_id}/muted", tags=["Users"])
def is_user_muted(user_id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    if user_id == current_user.id:
        raise HTTPException(status_code=400, detail="Cannot check mute status for self")

    mute = db.query(MuteStatus).filter_by(user_id=current_user.id, muted_user_id=user_id).first()
    return {"muted": mute is not None}

@router.get("/users/{user_id}/friends", response_model=List[schemas.PublicUser], tags=["Users"])
def get_friends(
    user_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user)
):
    if user_id != current_user.id:
        raise HTTPException(status_code=403, detail="Not authorized to view friends of another user")

    friends = crud.get_friends(db, user_id)
    return friends  

@router.get("/users/{user_id}/friends/online", response_model=List[schemas.PublicUser], tags=["Users"])
def get_online_friends(
    user_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user)
):
    if user_id != current_user.id:
        raise HTTPException(status_code=403, detail="Not authorized to view online friends of another user")

    online_friends = crud.get_online_friends(db, user_id)
    return online_friends       

@router.get("/users/{user_id}/friends/offline", response_model=List[schemas.PublicUser], tags=["Users"])
def get_offline_friends(    
    user_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user)
):
    if user_id != current_user.id:
        raise HTTPException(status_code=403, detail="Not authorized to view offline friends of another user")

    offline_friends = crud.get_offline_friends(db, user_id)
    return offline_friends  

@router.get("/users/{user_id}/friends/muted", response_model=List[schemas.PublicUser], tags=["Users"])
def get_muted_friends(                                  
    user_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user)
):
    if user_id != current_user.id:
        raise HTTPException(status_code=403, detail="Not authorized to view muted friends of another user")

    muted_friends = crud.get_muted_friends(db, user_id)
    return muted_friends    

@router.get("/users/{user_id}/friends/online_count", tags=["Users"])
def get_online_friends_count(               
    user_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user)
):
    if user_id != current_user.id:
        raise HTTPException(status_code=403, detail="Not authorized to view online friends count of another user")

    online_count = crud.get_online_friends_count(db, user_id)
    return {"online_friends_count": online_count}   

@router.get("/users/{user_id}/friends/offline_count", tags=["Users"])
def get_offline_friends_count(
    user_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user)
):
    if user_id != current_user.id:
        raise HTTPException(status_code=403, detail="Not authorized to view offline friends count of another user")

    offline_count = crud.get_offline_friends_count(db, user_id)
    return {"offline_friends_count": offline_count}     

@router.get("/users/{user_id}/friends/muted_count", tags=["Users"])
def get_muted_friends_count(            
    user_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user)
):
    if user_id != current_user.id:
        raise HTTPException(status_code=403, detail="Not authorized to view muted friends count of another user")

    muted_count = crud.get_muted_friends_count(db, user_id)
    return {"muted_friends_count": muted_count} 

@router.get("/users/{user_id}/friends/last_seen_count", tags=["Users"])
def get_friends_last_seen_count(                
    user_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user)
):
    if user_id != current_user.id:
        raise HTTPException(status_code=403, detail="Not authorized to view last seen count of another user's friends")

    last_seen_count = crud.get_friends_last_seen_count(db, user_id)
    return {"friends_last_seen_count": last_seen_count} 

@router.get("/users/{user_id}/friends/online_status", tags=["Users"])
def get_friends_online_status(      
    user_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user)
):
    if user_id != current_user.id:
        raise HTTPException(status_code=403, detail="Not authorized to view online status of another user's friends")

    online_status = crud.get_friends_online_status(db, user_id)
    return online_status    

@router.get("/users/{user_id}/friends/offline_status", tags=["Users"])
def get_friends_offline_status(             
    user_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user)
):
    if user_id != current_user.id:
        raise HTTPException(status_code=403, detail="Not authorized to view offline status of another user's friends")

    offline_status = crud.get_friends_offline_status(db, user_id)
    return offline_status   


@router.get("/users/{user_id}/friends/blocked", response_model=List[schemas.PublicUser], tags=["Users"])
def get_blocked_friends(
    user_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user)
):
    if user_id != current_user.id:
        raise HTTPException(status_code=403, detail="Not authorized to view blocked friends of another user")

    blocked_friends = crud.get_blocked_friends(db, user_id)
    return blocked_friends  

@router.get("/users/{user_id}/friends/blocked_count", tags=["Users"])
def get_blocked_friends_count(  
    user_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user)
):
    if user_id != current_user.id:
        raise HTTPException(status_code=403, detail="Not authorized to view blocked friends count of another user")

    blocked_count = crud.get_blocked_friends_count(db, user_id)
    return {"blocked_friends_count": blocked_count} 

@router.get("/users/{user_id}/friends/blocked_status", tags=["Users"])
def get_blocked_friends_status( 
    user_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user)
):
    if user_id != current_user.id:
        raise HTTPException(status_code=403, detail="Not authorized to view blocked status of another user's friends")

    blocked_status = crud.get_blocked_friends_status(db, user_id)
    return blocked_status   



# ── "Tell me when they're online" (one-shot watch) ───────────────────────────
def _are_friends(db: Session, a: int, b: int) -> bool:
    """MUTUAL friends (both saved each other) — watches, music week…"""
    return crud.are_mutual(db, a, b)


@router.get("/users/me/online-watches", tags=["Users"])
def my_online_watches(db: Session = Depends(get_db),
                      current_user: User = Depends(get_current_user)):
    """Friend ids I've asked to be told about (still waiting)."""
    from models import OnlineWatch
    from models import ListenIntent
    rows = db.query(OnlineWatch).filter(
        OnlineWatch.watcher_id == current_user.id).all()
    listen = db.query(ListenIntent).filter(
        ListenIntent.watcher_id == current_user.id).all()
    from models import PlayWatch
    play = db.query(PlayWatch).filter(
        PlayWatch.watcher_id == current_user.id).all()
    return {"watching": [int(r.target_id) for r in rows],
            "listen": [int(r.target_id) for r in listen],
            "play": [int(r.target_id) for r in play]}


@router.post("/users/{friend_id}/play-watch", tags=["Users"])
def watch_play(friend_id: int, db: Session = Depends(get_db),
               current_user: User = Depends(get_current_user)):
    """One heads-up the next time {friend_id} plays music I'm allowed to see
    (offers Tune in), then it ends. Already playing → nothing is stored
    ({"playing": true})."""
    from models import PlayWatch
    from websocket_manager import get_now_playing_for
    from online_watch import note_play_watch
    if friend_id == current_user.id or not _are_friends(
            db, current_user.id, friend_id):
        raise HTTPException(status_code=404, detail="Not in your circle")
    if get_now_playing_for(int(friend_id), current_user.id):
        return {"watching": False, "playing": True}
    row = db.query(PlayWatch).filter(
        PlayWatch.watcher_id == current_user.id,
        PlayWatch.target_id == friend_id).first()
    if row is None:
        db.add(PlayWatch(watcher_id=current_user.id, target_id=friend_id))
    else:
        row.created_at = datetime.now(timezone.utc)  # refresh the 7 days
    db.commit()
    note_play_watch(friend_id)
    return {"watching": True, "playing": False}


@router.delete("/users/{friend_id}/play-watch", tags=["Users"])
def unwatch_play(friend_id: int, db: Session = Depends(get_db),
                 current_user: User = Depends(get_current_user)):
    from models import PlayWatch
    db.query(PlayWatch).filter(
        PlayWatch.watcher_id == current_user.id,
        PlayWatch.target_id == friend_id).delete()
    db.commit()
    return {"watching": False}


@router.post("/users/{friend_id}/online-watch", tags=["Users"])
def watch_online(friend_id: int, purpose: str | None = None,
                 db: Session = Depends(get_db),
                 current_user: User = Depends(get_current_user)):
    """One heads-up the next time {friend_id} comes online, then it ends.
    Already online → nothing is stored ({"online": true}). purpose=listen →
    the heads-up offers Listen Together (kept on the account, so every one of
    my devices gets it)."""
    from models import OnlineWatch, ListenIntent
    from websocket_manager import connected_users
    if friend_id == current_user.id or not _are_friends(
            db, current_user.id, friend_id):
        raise HTTPException(status_code=404, detail="Not in your circle")
    if connected_users.get(int(friend_id)):
        return {"watching": False, "online": True}
    row = db.query(OnlineWatch).filter(
        OnlineWatch.watcher_id == current_user.id,
        OnlineWatch.target_id == friend_id).first()
    if row is None:
        db.add(OnlineWatch(watcher_id=current_user.id, target_id=friend_id))
    else:
        row.created_at = datetime.now(timezone.utc)  # refresh the 7-day window
    if purpose == "listen" and db.query(ListenIntent).filter(
            ListenIntent.watcher_id == current_user.id,
            ListenIntent.target_id == friend_id).first() is None:
        db.add(ListenIntent(watcher_id=current_user.id, target_id=friend_id))
    db.commit()
    return {"watching": True, "online": False}


@router.delete("/users/{friend_id}/online-watch", tags=["Users"])
def unwatch_online(friend_id: int, db: Session = Depends(get_db),
                   current_user: User = Depends(get_current_user)):
    from models import OnlineWatch, ListenIntent
    db.query(OnlineWatch).filter(
        OnlineWatch.watcher_id == current_user.id,
        OnlineWatch.target_id == friend_id).delete()
    db.query(ListenIntent).filter(
        ListenIntent.watcher_id == current_user.id,
        ListenIntent.target_id == friend_id).delete()
    db.commit()
    return {"watching": False}


# ── Quick status ("Free to talk" · Busy · Driving · Sleeping) ────────────────
QUICK_STATUSES = {"free": 60, "busy": 60, "driving": 60, "sleeping": 8 * 60}


def _friend_id_list(db: Session, uid: int) -> list:
    """Mutual friends — a quick status is for people who saved me back."""
    return list(crud._get_friend_ids(db, int(uid)))


def _status_out(row) -> dict | None:
    if row is None:
        return None
    exp = row.expires_at
    if exp is not None and exp.tzinfo is None:
        exp = exp.replace(tzinfo=timezone.utc)
    if exp is None or exp <= datetime.now(timezone.utc):
        return None
    return {"user_id": int(row.user_id), "status": row.status,
            "expires_at": exp.isoformat()}


@router.get("/users/me/quick-status", tags=["Users"])
def my_quick_status(db: Session = Depends(get_db),
                    current_user: User = Depends(get_current_user)):
    from models import QuickStatus
    row = db.query(QuickStatus).filter(
        QuickStatus.user_id == current_user.id).first()
    return {"status": _status_out(row)}


@router.put("/users/me/quick-status", tags=["Users"])
def set_quick_status(body: dict, db: Session = Depends(get_db),
                     current_user: User = Depends(get_current_user)):
    """{"status": "free"|"busy"|"driving"|"sleeping"|null}. Expires on its
    own (1 h; sleeping 8 h). Friends get a live `friend_status` event."""
    from datetime import timedelta
    from models import QuickStatus
    from websocket_manager import safe_broadcast_users
    status_val = (body or {}).get("status")
    row = db.query(QuickStatus).filter(
        QuickStatus.user_id == current_user.id).first()
    if not status_val:
        if row is not None:
            db.delete(row)
            db.commit()
        out = None
    else:
        if status_val not in QUICK_STATUSES:
            raise HTTPException(status_code=400, detail="Unknown status")
        exp = datetime.now(timezone.utc) + timedelta(
            minutes=QUICK_STATUSES[status_val])
        if row is None:
            row = QuickStatus(user_id=current_user.id, status=status_val,
                              expires_at=exp)
            db.add(row)
        else:
            row.status = status_val
            row.expires_at = exp
        db.commit()
        out = _status_out(row)
    try:
        safe_broadcast_users(_friend_id_list(db, current_user.id), {
            "type": "friend_status",
            "data": out or {"user_id": current_user.id, "status": None},
        })
    except Exception:
        pass
    return {"status": out}


@router.get("/users/friends/quick-statuses", tags=["Users"])
def friends_quick_statuses(db: Session = Depends(get_db),
                           current_user: User = Depends(get_current_user)):
    from models import QuickStatus
    ids = _friend_id_list(db, current_user.id)
    if not ids:
        return {"statuses": []}
    rows = db.query(QuickStatus).filter(QuickStatus.user_id.in_(ids)).all()
    return {"statuses": [o for o in (_status_out(r) for r in rows) if o]}


# ── Account-backed settings (wallpapers, …) ─────────────────────────────────
_SETTING_KEYS = {"chat_wallpaper", "app_prefs", "song_insights"}
# Per-key size caps (bytes of JSON). Listening history is the big one;
# app_prefs carries saved Glow cards + pins + EQ + every Appearance choice,
# and a rejected upload silently backed up NOTHING (so a later choice like
# the section transition was lost on update) — give it real room.
_SETTING_CAPS = {"song_insights": 768 * 1024, "app_prefs": 256 * 1024}


@router.get("/users/me/settings/{key}", tags=["Users"])
def get_user_setting(key: str, db: Session = Depends(get_db),
                     current_user: User = Depends(get_current_user)):
    from models import UserSetting
    if key not in _SETTING_KEYS:
        raise HTTPException(status_code=404, detail="Unknown setting")
    row = db.query(UserSetting).filter(
        UserSetting.user_id == current_user.id, UserSetting.key == key).first()
    if row is None:
        return {"rev": 0, "data": None}
    try:
        data = json.loads(row.data or "null")
    except Exception:
        data = None
    return {"rev": int(row.rev or 0), "data": data}


@router.put("/users/me/settings/{key}", tags=["Users"])
def put_user_setting(key: str, body: dict, db: Session = Depends(get_db),
                     current_user: User = Depends(get_current_user)):
    """{"rev": <client ms>, "data": {...}}. An older rev never overwrites a
    newer one (two devices editing → the latest change wins)."""
    from models import UserSetting
    if key not in _SETTING_KEYS:
        raise HTTPException(status_code=404, detail="Unknown setting")
    rev = int((body or {}).get("rev") or 0)
    raw = json.dumps((body or {}).get("data"))
    if len(raw) > _SETTING_CAPS.get(key, 64 * 1024):
        raise HTTPException(status_code=413, detail="Too large")
    row = db.query(UserSetting).filter(
        UserSetting.user_id == current_user.id, UserSetting.key == key).first()
    if row is None:
        db.add(UserSetting(user_id=current_user.id, key=key, data=raw,
                           rev=str(rev)))
    elif rev >= int(row.rev or 0):
        row.data = raw
        row.rev = str(rev)
    else:
        return {"saved": False, "rev": int(row.rev or 0)}
    db.commit()
    return {"saved": True, "rev": rev}


# ── Partner's week in music (for the shared recap) ───────────────────────────
def _bonded(db: Session, a: int, b: int) -> bool:
    """An accepted bond that BOTH still keep (neither un-pinned their Our
    Space) — un-pinning ends what a partner can see, like it ends the
    "Bonds only" last seen (privacy.py)."""
    import privacy
    return b in privacy.bond_ids(db, a) and b in privacy.bonded_to(db, a)


def _shares_listening_with(db: Session, owner: int, viewer: int) -> bool:
    """The owner's own "share what I'm listening to" choice (synced in their
    app_prefs): off → nobody; 'selected' → only the picked friends."""
    from models import UserSetting
    row = db.query(UserSetting).filter(
        UserSetting.user_id == owner, UserSetting.key == "app_prefs").first()
    if row is None:
        return True  # default: shared with everyone
    try:
        d = json.loads(row.data or "{}") or {}
    except Exception:
        return True
    def val(k, default):
        box = d.get(k)
        return box.get("v", default) if isinstance(box, dict) else default
    if val("share_listening_now", True) is False:
        return False
    if val("share_listening_mode", "everyone") == "selected":
        allowed = val("share_listening_allowed", []) or []
        return str(viewer) in [str(x) for x in allowed]
    return True


@router.get("/users/{friend_id}/music-week", tags=["Users"])
def partner_music_week(friend_id: int, days: int = 7,
                       db: Session = Depends(get_db),
                       current_user: User = Depends(get_current_user)):
    """My bonded partner's top songs over the last [days] (7 or 30), from
    their account-backed listening history — only if they share their
    listening with me. Titles + plays only."""
    from datetime import timedelta
    from models import UserSetting
    if not _bonded(db, current_user.id, friend_id):
        raise HTTPException(status_code=404, detail="Not your partner")
    if not _shares_listening_with(db, friend_id, current_user.id):
        return {"shared": False, "top": []}
    row = db.query(UserSetting).filter(
        UserSetting.user_id == friend_id,
        UserSetting.key == "song_insights").first()
    if row is None:
        return {"shared": True, "top": []}
    try:
        d = json.loads(row.data or "{}") or {}
    except Exception:
        d = {}
    days = 30 if days > 7 else 7
    cut = (datetime.now(timezone.utc) - timedelta(days=days - 1)).strftime("%Y%m%d")
    top = []
    for s in (d.get("s") or {}).values():
        if not isinstance(s, dict):
            continue
        plays = sum(int(v) for k, v in (s.get("d") or {}).items()
                    if str(k) >= cut and isinstance(v, (int, float)))
        if plays > 0:
            top.append({"title": str(s.get("t") or ""), "plays": plays})
    top.sort(key=lambda e: -e["plays"])
    return {"shared": True, "top": top[:15]}
