import os
import subprocess
import tempfile
import uuid
from datetime import datetime, timedelta, timezone
from typing import Optional

from fastapi import (
    APIRouter, UploadFile, File, Depends, HTTPException, Response, Request,
)
from fastapi.responses import FileResponse, StreamingResponse
from sqlalchemy import text
from sqlalchemy.orm import Session

from database import get_db
from models import (
    User, MediaAsset, Message, Conversation, ConversationMember,
    PinnedMoment, SpaceMember, Dedication, PlaylistTrack,
)
from .users import get_current_user
from auth import get_current_user_flexible

import chat_media
from file_headers import upload_headers

router = APIRouter(tags=["Attachments"])

# Max attachment size. Media is stored in Postgres, so keep this modest —
# voice notes and compressed images are small; big files should be capped.
MAX_BYTES = 15 * 1024 * 1024  # 15 MB (images / voice)
VIDEO_MAX_BYTES = 200 * 1024 * 1024  # 200 MB (video — large; client sends big ones ephemeral)
# Arbitrary files (APK, PDF, Excel, zip, …). Large, but uploaded ephemeral by
# the client so the bytes are purged once the recipient caches them (or after
# the TTL) — the server stays a relay, not a warehouse.
FILE_MAX_BYTES = 200 * 1024 * 1024  # 200 MB

# Ephemeral uploads (shared songs, big videos, files like APK/PDF/zip) leave the
# server this long after upload even if nobody fetched them — the server is a
# relay, not a warehouse. After that the bubble offers "Ask to resend".
EPHEMERAL_TTL = timedelta(hours=24)
# Songs added to Our Playlist ride ephemeral too, but the partner gets longer to
# open the Space and cache them on their phone.
PLAYLIST_TTL = timedelta(days=7)
# After a recipient says "I have it" (POST /attachments/<id>/cached), keep the
# bytes a little longer so a second device / a failed save can still fetch.
# (Songs too: purging on the FIRST device's ack left the person's other
# devices — phone + desktop — with "no longer on server".)
ACKED_GRACE = timedelta(hours=6)
# Log a warning when live media bytes pass this (≈60% of a 5 GB volume).
MEDIA_ALARM_BYTES = int(os.environ.get("MEDIA_ALARM_MB", "3000")) * 1024 * 1024

# Root of on-disk media (legacy /media/audio/* voice notes). Resolved absolute
# so we can reject path-traversal attempts.
_MEDIA_DIR = os.path.abspath("media")

# Cached video poster frames (lazily generated with ffmpeg, which is already
# installed for Chromaprint). Disk cache; regenerates if wiped on redeploy.
_THUMB_DIR = os.path.join(_MEDIA_DIR, "thumbs")


def _thumb_path(asset_id: str) -> str:
    return os.path.join(_THUMB_DIR, f"{asset_id}.jpg")


def _generate_thumb(asset_id: str, data: bytes) -> str | None:
    """Extract a single poster frame from video bytes and cache it as JPEG.
    Best-effort: returns the path on success, else None (the client then shows
    its own placeholder)."""
    out = _thumb_path(asset_id)
    if os.path.isfile(out) and os.path.getsize(out) > 0:
        return out
    try:
        os.makedirs(_THUMB_DIR, exist_ok=True)
    except Exception:
        return None
    tmp_in = None
    try:
        with tempfile.NamedTemporaryFile(delete=False, suffix=".bin") as tf:
            tf.write(data)
            tmp_in = tf.name
        scale = "scale='min(720,iw)':-2"
        # Seek ~0.5s in first (skips a possible black opening frame); fall back
        # to the very first frame for very short clips.
        for pre in (["-ss", "0.5"], []):
            cmd = (
                ["ffmpeg", "-y"] + pre
                + ["-i", tmp_in, "-frames:v", "1", "-vf", scale, "-q:v", "4", out]
            )
            try:
                subprocess.run(
                    cmd, stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL, timeout=20,
                )
            except Exception:
                continue
            if os.path.isfile(out) and os.path.getsize(out) > 0:
                return out
        return None
    except Exception:
        return None
    finally:
        if tmp_in:
            try:
                os.remove(tmp_in)
            except Exception:
                pass


# Which ephemeral assets are past their life (shared by the hourly sweep and
# the admin panel's "Sweep expired files now" preview, so they always agree).
_EXPIRED_WHERE = """
     m.ephemeral
 AND (m.data IS NOT NULL OR m.obj IS NOT NULL)
 -- kept in Our Space → the keepsake owns it (capped there)
 AND NOT EXISTS (
      SELECT 1 FROM pinned_moments p
       WHERE p.ref LIKE '%' || m.id)
 AND (
      (m.cached_at IS NOT NULL AND m.cached_at < :acked)
   OR m.created_at < :playlist
   OR (m.created_at < :ttl AND NOT EXISTS (
          SELECT 1 FROM playlist_tracks t
           WHERE t.audio_url LIKE '%' || m.id))
 )
"""


def _expired_params() -> dict:
    now = datetime.now(timezone.utc)
    return {"now": now, "acked": now - ACKED_GRACE,
            "ttl": now - EPHEMERAL_TTL, "playlist": now - PLAYLIST_TTL}


def expired_preview(db: Session) -> dict:
    """What the sweep would clear right now: {files, bytes} (read-only)."""
    row = db.execute(text(
        f"SELECT COUNT(*), COALESCE(SUM(m.size), 0) FROM media_assets m "
        f"WHERE {_EXPIRED_WHERE}"), _expired_params()).fetchone()
    return {"files": int(row[0] or 0), "bytes": int(row[1] or 0)}


def purge_expired_ephemeral(db: Session) -> int:
    """Null out the bytes of ephemeral assets that are past their life:
      • acked by the recipient more than ACKED_GRACE ago, or
      • older than EPHEMERAL_TTL (24 h) — except Our Playlist songs, which get
        PLAYLIST_TTL (7 days) so the partner has time to open the Space.
    Set-based SQL (never loads the bytes). Run hourly by the housekeeping loop
    and opportunistically on uploads / acks. Best-effort: never raises."""
    try:
        res = db.execute(
            text(f"UPDATE media_assets AS m SET data = NULL, obj = NULL, "
                 f"purged_at = :now "
                 f"WHERE {_EXPIRED_WHERE}"),
            _expired_params(),
        )
        db.commit()
        return res.rowcount or 0
    except Exception as e:  # noqa: BLE001
        print(f"⚠️ purge_expired_ephemeral failed: {e}")
        try:
            db.rollback()
        except Exception:
            pass
        return 0


def media_housekeeping_once() -> None:
    """One pass of the hourly media housekeeping (own DB session): purge expired
    ephemeral bytes, then warn in the logs if live media is getting big."""
    from database import SessionLocal
    db = SessionLocal()
    try:
        n = purge_expired_ephemeral(db)
        live = db.execute(
            text("SELECT COALESCE(SUM(size), 0) FROM media_assets "
                 "WHERE data IS NOT NULL")  # (the bucket has room)
        ).scalar() or 0
        if n:
            print(f"🧹 media housekeeping: cleared {n} expired file(s)")
        if live > MEDIA_ALARM_BYTES:
            print(f"🚨 media storage high: {live // (1024 * 1024)} MB live "
                  f"(alarm at {MEDIA_ALARM_BYTES // (1024 * 1024)} MB)")
    except Exception as e:  # noqa: BLE001
        print(f"⚠️ media housekeeping failed: {e}")
    finally:
        db.close()


def _owner_of(db: Session, fragment: str, uploader_id):
    """The user who legitimately owns the media referenced by `fragment`.

    For DB attachments we trust `uploader_id` (set server-side at upload time).
    For disk files / legacy rows with no recorded uploader, we fall back to the
    sender of the EARLIEST message that references it: a forged self-message is
    always newer than the real one, so an attacker can't hijack ownership of
    media someone else already sent. Returns None if ownership can't be
    established (e.g. an orphan file no message references).
    """
    if uploader_id is not None:
        return uploader_id
    first_ref = (
        db.query(Message.sender_id)
        .filter(Message.media_url.contains(fragment, autoescape=True))
        .order_by(Message.timestamp.asc(), Message.id.asc())
        .first()
    )
    return first_ref[0] if first_ref else None


def _can_access(
    db: Session, user_id: int, fragment: str, uploader_id, allow_avatar: bool
) -> bool:
    """Whether `user_id` may view the media whose URL contains `fragment`.

    Access is granted when the requester is:
      1. the owner (uploader, or earliest-message sender for ownerless files);
      2. someone the *owner* sent it to in a message — the `sender_id == owner`
         clause is the crux: sender_id is server-set, so an attacker can't forge
         a message "from" the owner and self-authorize; or
      3. (only when `allow_avatar`) viewing a profile picture.

    `allow_avatar` is True only for the /attachments route — profile pictures
    are always DB attachments. The /media disk route passes False, so voice
    notes NEVER consult the avatar table (they are never avatars, and the
    avatar_url column is client-writable — see below).

    For an asset with a known uploader the avatar check is PINNED to that
    uploader's own avatar, so a user can't point their avatar at someone else's
    private asset to unlock it. For a LEGACY attachment with no uploader we fall
    back to the historical "is it anyone's avatar" check so existing profile
    pictures keep loading. That fallback trusts the client-writable avatar_url,
    but a legacy NULL-uploader asset was world-readable via the old public mount
    before this change, so it exposes nothing that wasn't already public — the
    graceful-migration tail. Every NEW asset gets an uploader_id at upload time
    and so is covered by the pinned branch, never the fallback.

    `autoescape=True` escapes LIKE wildcards (% and _) that can appear in disk
    filenames, so the substring match can't be widened. Both the asset uuid and
    the disk file path are unique, so `contains` can't collide across files.
    """
    owner_id = _owner_of(db, fragment, uploader_id)

    if owner_id is not None:
        if owner_id == user_id:
            return True
        owner_sent_to_me = (
            db.query(Message.id)
            .filter(
                Message.media_url.contains(fragment, autoescape=True),
                Message.sender_id == owner_id,
                Message.receiver_id == user_id,
                # Not a DM held back from them (sent while blocked).
                Message.visible_to_receiver.isnot(False),
            )
            .first()
            is not None
        )
        if owner_sent_to_me:
            return True

    # GROUP (and DM) conversation attachments: any MEMBER of the conversation
    # that carries this media may view it. Group messages have receiver_id = NULL
    # (they route by conversation_id), so the sender/receiver check above never
    # covers them — this does, for every member.
    conv_row = (
        db.query(Message.conversation_id, Message.message_type,
                 Message.heart_for, Message.sender_id,
                 Message.receiver_id, Message.visible_to_receiver)
        .filter(
            Message.media_url.contains(fragment, autoescape=True),
            Message.conversation_id.isnot(None),
        )
        .order_by(Message.id.asc())
        .first()
    )
    # A group heart meant for one member: its photo/clip is for that member
    # (and the sender, who is the owner above) — not the rest of the group.
    if (conv_row and (conv_row[1] or "") == "heart" and conv_row[2] is not None
            and int(user_id) not in (int(conv_row[2]), int(conv_row[3] or 0))):
        conv_row = None
    # A DM held back from its receiver (sent while blocked): not theirs.
    if (conv_row and conv_row[4] is not None and conv_row[5] is False
            and int(user_id) == int(conv_row[4])):
        conv_row = None
    if conv_row and conv_row[0]:
        is_member = (
            db.query(ConversationMember.user_id)
            .filter(
                ConversationMember.conversation_id == conv_row[0],
                ConversationMember.user_id == user_id,
            )
            .first()
            is not None
        )
        if is_member:
            return True

    # GROUP AVATAR: the photo lives on the Conversation (not on any User), so the
    # profile-picture branch below never matches it. Members of that group may
    # view its photo.
    # (🔒 A sealed group photo's address is sealed; its attachment is
    # named in avatar_asset.)
    grp_avatar = (
        db.query(Conversation.id)
        .filter(Conversation.avatar_url.contains(fragment, autoescape=True)
                | Conversation.avatar_asset.contains(fragment, autoescape=True))
        .first()
    )
    if grp_avatar and grp_avatar[0]:
        is_member = (
            db.query(ConversationMember.user_id)
            .filter(
                ConversationMember.conversation_id == grp_avatar[0],
                ConversationMember.user_id == user_id,
            )
            .first()
            is not None
        )
        if is_member:
            return True

    # OUR SPACE moments: a member of the space that pinned a moment referencing
    # this asset may view it. A moment can be kept from a chat the viewer was
    # never part of (a friend's DM, a group), so SPACE membership — not chat
    # membership — is the authorization, and it covers both partners (each owns
    # a mirror Space whose members are the two of them).
    mom_space_ids = [
        r[0]
        for r in db.query(PinnedMoment.space_id)
        .filter(PinnedMoment.ref.contains(fragment, autoescape=True))
        .all()
        if r[0] is not None
    ]
    if mom_space_ids:
        in_space = (
            db.query(SpaceMember.user_id)
            .filter(
                SpaceMember.space_id.in_(mom_space_ids),
                SpaceMember.user_id == user_id,
            )
            .first()
            is not None
        )
        if in_space:
            return True

    # Dedications / Our Playlist tracks kept into a bond: a member of the pair
    # may fetch the song/voice/video. These are keyed by pair_key ("lo:hi"), not
    # a space id, so authorize by pair membership.
    bond_pair_keys = set()
    for (pk,) in (
        db.query(Dedication.pair_key)
        .filter(Dedication.track_ref.contains(fragment, autoescape=True))
        .all()
    ):
        if pk:
            bond_pair_keys.add(pk)
    for (pk,) in (
        db.query(PlaylistTrack.pair_key)
        .filter(
            # The shared song copy lives in audio_url (ref is the adder's
            # local path) — both must authorize the partner.
            PlaylistTrack.ref.contains(fragment, autoescape=True)
            | PlaylistTrack.audio_url.contains(fragment, autoescape=True)
        )
        .all()
    ):
        if pk:
            bond_pair_keys.add(pk)
    if bond_pair_keys:
        uid_s = str(user_id)
        for pk in bond_pair_keys:
            if uid_s in str(pk).split(":"):
                return True

    if not allow_avatar:
        return False

    # Profile pictures are visible to any signed-in user (in Aluta anyone can DM
    # anyone). New/known-uploader avatars are pinned to their uploader; legacy
    # NULL-uploader avatars (already public pre-change) use the historical check.
    if uploader_id is not None:
        return (
            db.query(User.id)
            .filter(
                User.id == uploader_id,
                User.avatar_url.contains(fragment, autoescape=True),
            )
            .first()
            is not None
        )
    return (
        db.query(User.id)
        .filter(User.avatar_url.contains(fragment, autoescape=True))
        .first()
        is not None
    )


@router.post("/upload/media")
def upload_media(
    file: UploadFile = File(...),
    ephemeral: bool = False,
    kind: Optional[str] = None,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Accept any chat attachment (image / file / voice note), store its bytes
    in the database, and return a relative URL the client can reference.

    When `ephemeral=true` (a shared song), the bytes are marked for early purge:
    the recipient caches the file locally and acks via /attachments/<id>/cached,
    which empties the bytes here; a 7-day TTL is the fallback. This keeps big
    audio files off the server long-term while the message keeps a reference.

    A plain (sync) route on purpose: it runs in the thread pool, so storing
    the bytes never holds up the server's event loop (an album uploads
    several photos at once)."""
    _mime = (file.content_type or "").lower()
    # 🔒 Locked on the phone (sealed media): the bytes are unreadable here,
    # so the size check follows the kind the app says it is.
    _sealed = _mime == "application/x-aluta-sealed"
    if _sealed:
        _mime = {"image": "image/", "audio": "audio/", "song": "audio/",
                 "video": "video/"}.get(
            (kind or "").lower(), "application/")
    # Files and videos: the sender's plan sets the size (a light free amount,
    # more with Together). Photos / voice / songs keep the fixed cap.
    import billing
    _plan_cap = billing.limit(db, current_user, "file_mb") * 1024 * 1024
    if _mime.startswith("video/"):
        _cap = min(VIDEO_MAX_BYTES, _plan_cap)
    elif _mime.startswith("image/") or _mime.startswith("audio/"):
        _cap = MAX_BYTES
    else:
        _cap = min(FILE_MAX_BYTES, _plan_cap)
    if _sealed:
        _cap += _cap // 2048 + 64  # the lock's own few bytes per 64 KiB
    # (Its size first: one that's too big is never read into memory.)
    size = file.size
    if size is None:
        size = file.file.seek(0, 2)
        file.file.seek(0)
    if not size:
        raise HTTPException(status_code=400, detail="Empty file")
    if size > _cap:
        _mb = _cap // (1024 * 1024)
        _hint = ("" if _mime.startswith("image/") or _mime.startswith("audio/")
                 else billing.upgrade_hint(db, current_user))
        raise HTTPException(
            status_code=413,
            detail=f"File too large (max {_mb} MB). {_hint}".strip())

    # Opportunistic housekeeping: every new upload sweeps out expired ephemeral
    # bytes so old shared songs don't accumulate even if no one re-fetched them.
    purge_expired_ephemeral(db)

    asset_id = uuid.uuid4().hex
    me = current_user.id
    mime = file.content_type or "application/octet-stream"
    # A big one goes to the bucket when that's on (else, or when the bucket
    # doesn't answer, into the database as always).
    db.rollback()  # no connection held while it's on its way there
    obj = chat_media.put(asset_id, file.file, size)
    if obj is None:
        file.file.seek(0)
    asset = MediaAsset(
        id=asset_id,
        data=None if obj else file.file.read(),
        obj=obj,
        mime=mime,
        name=file.filename or asset_id,
        size=size,
        uploader_id=me,
        ephemeral=bool(ephemeral),
    )
    db.add(asset)
    db.commit()

    return {
        "url": f"/attachments/{asset_id}",
        "name": file.filename,
        "mime": mime,
        "size": size,
        "ephemeral": bool(ephemeral),
    }


@router.get("/attachments/{asset_id}")
def get_attachment(
    asset_id: str,
    request: Request,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user_flexible),
):
    """Stream a DB attachment ONLY to someone entitled to it: the uploader, a
    participant the uploader sent it to, or — for profile pictures — any signed-
    in user. Requires a valid JWT, so media is no longer world-readable."""
    asset = db.query(MediaAsset).filter(MediaAsset.id == asset_id).first()
    if not asset:
        raise HTTPException(status_code=404, detail="Attachment not found")
    if not _can_access(
        db, current_user.id, asset_id, asset.uploader_id, allow_avatar=True
    ):
        raise HTTPException(status_code=403, detail="Not authorized to view this file")
    # Ephemeral song whose bytes were purged after delivery: the row survives as
    # a reference but the file lives only in the participants' local caches now.
    # 410 Gone tells the client to fall back to its cached copy (or show that the
    # song is no longer available if it never cached it).
    if not chat_media.is_live(asset):
        raise HTTPException(status_code=410, detail="Attachment no longer on server")
    headers = {
        **upload_headers(asset.name or asset_id, asset.mime),
        # Immutable, but PRIVATE now that access is per-user — shared proxies /
        # CDNs must not cache it; the client may.
        "Cache-Control": "private, max-age=31536000, immutable",
    }
    # Serve with HTTP Range support so players (video especially) can start
    # after the first chunk instead of downloading the whole file first, and
    # can seek. Falls back to a full 200 when no Range header is present.
    media_type = asset.mime or "application/octet-stream"
    headers["Accept-Ranges"] = "bytes"
    obj = asset.obj
    data = None if obj else asset.data
    total = int(asset.size or 0) if obj else len(data)
    start, end, status = 0, total - 1, 200
    want = (request.headers.get("range") or "").strip()
    if want.lower().startswith("bytes="):
        try:
            a, _, b = want.split("=", 1)[1].split(",")[0].strip().partition("-")
            if a:
                start = int(a)
                end = min(int(b) if b else total - 1, total - 1)
            else:  # "the last N bytes"
                start = max(total - int(b), 0)
            status = 206
        except ValueError:
            start, end = 0, total - 1
        if status == 206 and (start > end or start >= total):
            return Response(status_code=416, headers={
                "Content-Range": f"bytes */{total}", "Accept-Ranges": "bytes"})
    if status == 206:
        headers["Content-Range"] = f"bytes {start}-{end}/{total}"
    headers["Content-Length"] = str(end - start + 1)
    if obj:
        # From the bucket, through here: every app version opens it by the
        # same address as before. The database's connection goes back first
        # (a big video may take minutes).
        db.close()
        return StreamingResponse(
            chat_media.stream(obj, start, end, total),
            status_code=status, media_type=media_type, headers=headers)
    return Response(content=data[start:end + 1] if status == 206 else data,
                    status_code=status, media_type=media_type, headers=headers)


@router.get("/attachments/{asset_id}/thumb")
def get_attachment_thumb(
    asset_id: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user_flexible),
):
    """Serve a video's poster frame (the true first frame) to anyone entitled to
    the attachment. Generated lazily on first request and cached on disk. 404 if
    the asset isn't a video or a frame can't be produced — the client falls back
    to its own placeholder."""
    asset = db.query(MediaAsset).filter(MediaAsset.id == asset_id).first()
    if not asset:
        raise HTTPException(status_code=404, detail="Attachment not found")
    if not _can_access(
        db, current_user.id, asset_id, asset.uploader_id, allow_avatar=True
    ):
        raise HTTPException(
            status_code=403, detail="Not authorized to view this file")
    out = _thumb_path(asset_id)
    if not (os.path.isfile(out) and os.path.getsize(out) > 0):
        if not chat_media.is_live(asset):
            raise HTTPException(
                status_code=410, detail="Attachment no longer on server")
        if not (asset.mime or "").lower().startswith("video/"):
            raise HTTPException(
                status_code=415, detail="No thumbnail for this type")
        out = _generate_thumb(asset_id, chat_media.body(asset))
        if not out:
            raise HTTPException(
                status_code=404, detail="Thumbnail unavailable")
    return FileResponse(
        out,
        media_type="image/jpeg",
        headers={"Cache-Control": "private, max-age=31536000, immutable"},
    )


@router.post("/attachments/{asset_id}/cached")
def ack_cached(
    asset_id: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """The recipient of an ephemeral shared song acknowledges it's now cached on
    their device. We record the ack and purge the bytes from the server (keeping
    the row as a reference). Idempotent: acking an already-purged asset is a
    no-op success.

    Only the RECIPIENT may trigger the purge — verified by requiring a message
    that carries this asset TO the caller. The sender must not purge (the
    recipient may not have fetched yet); the sender keeps its own local copy from
    send time. `sender_id`/`receiver_id` are server-set, so this can't be forged."""
    asset = db.query(MediaAsset).filter(MediaAsset.id == asset_id).first()
    if not asset:
        raise HTTPException(status_code=404, detail="Attachment not found")

    # Non-ephemeral assets are never purged this way — treat as a harmless no-op
    # so an over-eager client can't delete ordinary attachments.
    if not asset.ephemeral:
        return {"ok": True, "purged": False}

    is_recipient = (
        db.query(Message.id)
        .filter(
            Message.media_url.contains(asset_id, autoescape=True),
            Message.receiver_id == current_user.id,
        )
        .first()
        is not None
    )
    if not is_recipient:
        # A GROUP member who downloaded it: fine, but one member's copy must not
        # delete it for the rest — the 24 h TTL handles group files.
        in_group = (
            db.query(Message.id)
            .join(
                ConversationMember,
                ConversationMember.conversation_id == Message.conversation_id,
            )
            .filter(
                Message.media_url.contains(asset_id, autoescape=True),
                Message.receiver_id.is_(None),
                ConversationMember.user_id == current_user.id,
            )
            .first()
            is not None
        )
        if in_group:
            return {"ok": True, "purged": False}
        raise HTTPException(status_code=403, detail="Not a recipient of this file")

    # Opportunistic TTL sweep while we're here (recipient activity).
    purge_expired_ephemeral(db)

    now = datetime.now(timezone.utc)
    if asset.cached_at is None:
        asset.cached_at = now
    # Everything (songs included) keeps ACKED_GRACE after the ack so the
    # user's other devices can still fetch it; the hourly housekeeping loop
    # clears it after that.
    db.commit()
    return {"ok": True, "purged": False}


@router.get("/media/{file_path:path}")
def get_media_file(
    file_path: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user_flexible),
):
    """Authenticated replacement for the old public /media static mount. Serves a
    disk file (voice notes at /media/audio/*) only to a participant of the
    conversation it belongs to. Path-traversal safe."""
    candidate = os.path.abspath(os.path.join(_MEDIA_DIR, file_path))
    if candidate != _MEDIA_DIR and not candidate.startswith(_MEDIA_DIR + os.sep):
        raise HTTPException(status_code=404, detail="Not found")
    if not os.path.isfile(candidate):
        raise HTTPException(status_code=404, detail="Not found")
    # Disk files have no MediaAsset row (no uploader) and are never avatars, so
    # the avatar table is never consulted for them.
    if not _can_access(db, current_user.id, file_path, None, allow_avatar=False):
        raise HTTPException(status_code=403, detail="Not authorized to view this file")
    return FileResponse(
        candidate,
        headers={"Cache-Control": "private, max-age=31536000, immutable"},
    )
