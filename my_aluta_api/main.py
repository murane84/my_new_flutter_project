import asyncio
from contextlib import asynccontextmanager
import config
import os
import socket

from fastapi import FastAPI, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.openapi.utils import get_openapi
from fastapi.staticfiles import StaticFiles
from fastapi.responses import FileResponse, Response

from database import engine
from models import Base

from auth import router as auth_router
from routers import messages as messages_router
from routers import users as users_router
from routers import upload
from routers import attachments
from routers import devices as devices_router
from routers import live as live_router
from routers import webrtc as webrtc_router
from routers import conversations as conversations_router
from routers import recognize as recognize_router
from routers import stories as stories_router
from routers import policy as policy_router
from routers import spaces as spaces_router
from routers import plan as plan_router
from routers import wallpapers as wallpapers_router
from routers import ozilane as ozilane_router
from routers import releases as releases_router
import admin_panel
import static_web
import backup_media
import chat_media

# 🔒 Never write a login token into the logs. Addresses can still carry one
# (apps not yet updated open /ws/…?token=, and web images must use ?token=
# because a browser <img> can't send a header) — uvicorn prints those
# addresses in full, so the token is masked before any line is written.
import logging as _logging
import re as _re

_TOKEN_IN_URL = _re.compile(r"((?:^|[?&])(?:token|access_token)=)[^&\s\"']+")


class _RedactTokens(_logging.Filter):
    def filter(self, record: _logging.LogRecord) -> bool:
        try:
            msg = record.getMessage()
            clean = _TOKEN_IN_URL.sub(r"\1***", msg)
            if clean != msg:
                record.msg, record.args = clean, ()
        except Exception:
            pass
        return True


for _name in ("uvicorn.access", "uvicorn.error", "uvicorn"):
    _logging.getLogger(_name).addFilter(_RedactTokens())
from routers import feedback as feedback_router
from routers import wallet_formats as wallet_formats_router
from routers import pochi_names as pochi_names_router
from routers import our_wallet as our_wallet_router
from routers import wallet_sync as wallet_sync_router
from routers import pochi_categories as pochi_categories_router
from routers import phone_claims as phone_claims_router
from routers import free_music as free_music_router
from routers import cover_art as cover_art_router
from routers import e2ee_keys as e2ee_keys_router
import e2ee_handover
import e2ee_history
import e2ee_scope
import e2ee_backup
import invites
from websocket_routes import router as websocket_router
import websocket_manager
from sqlalchemy import text


# ✅ Lifespan (modern way instead of @on_event)
@asynccontextmanager
async def lifespan(app: FastAPI):
    websocket_manager.main_loop = asyncio.get_running_loop()
    # Fire love-capsule unlocks at their chosen time (push + socket to both).
    from capsule_notifier import capsule_unlock_loop
    _capsule_task = asyncio.create_task(capsule_unlock_loop())
    # Unseal timed secret hearts at their moment (hearts.py).
    async def _heart_loop():
        import hearts
        while True:
            try:
                await asyncio.to_thread(hearts.unseal_due_once)
            except asyncio.CancelledError:
                raise
            except Exception:
                pass
            await asyncio.sleep(20)
    _heart_task = asyncio.create_task(_heart_loop())
    # Messages held for a friend's morning: the overdue sweep (normally they
    # go out the moment the friend opens Aluta — websocket_routes).
    async def _morning_loop():
        import morning
        while True:
            try:
                await asyncio.to_thread(morning.release_overdue_once)
            except asyncio.CancelledError:
                raise
            except Exception:
                pass
            await asyncio.sleep(300)
    _morning_task = asyncio.create_task(_morning_loop())
    # Our Wallet Diary: join requests whose 14 days ran out are announced to
    # the requester and the members (routers/our_wallet.py).
    async def _wallet_loop():
        from routers.our_wallet import announce_due_once
        while True:
            try:
                await asyncio.to_thread(announce_due_once)
            except asyncio.CancelledError:
                raise
            except Exception:
                pass
            await asyncio.sleep(3600)
    _wallet_task = asyncio.create_task(_wallet_loop())
    # Hourly media housekeeping: expired chat files / videos / songs leave the
    # server (24 h rule), and a log alarm fires if storage gets high. Before
    # this, the sweep only ran when someone uploaded, so quiet weeks hoarded.
    async def _media_loop():
        from routers.attachments import media_housekeeping_once
        await asyncio.sleep(60)  # let startup settle first
        while True:
            try:
                await asyncio.to_thread(media_housekeeping_once)
            except asyncio.CancelledError:
                raise
            except Exception:
                pass
            # Memory backup: unfinished uploads, and what was deleted.
            try:
                await asyncio.to_thread(backup_media.housekeeping_once)
                await asyncio.to_thread(chat_media.housekeeping_once)
            except asyncio.CancelledError:
                raise
            except Exception:
                pass
            # Accounts whose 7-day delete freeze ended (admin) → gone.
            try:
                from account_control import purge_due
                await asyncio.to_thread(purge_due)
            except asyncio.CancelledError:
                raise
            except Exception:
                pass
            await asyncio.sleep(3600)
    _media_task = asyncio.create_task(_media_loop())
    # Directional friendships (mutual rule): give real two-way pairs their
    # missing side once per deploy (mutual.py). Off the event loop.
    async def _mutual_once():
        await asyncio.sleep(15)
        try:
            from mutual import backfill_mutual_once
            await asyncio.to_thread(backfill_mutual_once)
        except Exception:
            pass
    _mutual_task = asyncio.create_task(_mutual_once())
    try:
        yield
    finally:
        _capsule_task.cancel()
        _heart_task.cancel()
        _morning_task.cancel()
        _wallet_task.cancel()
        _media_task.cancel()
        _mutual_task.cancel()


# ✅ Create FastAPI app ONCE
app = FastAPI(lifespan=lifespan)


# ⚠️ The public StaticFiles mount at /media was REMOVED: it served every
# uploaded file with no auth, so any URL was world-readable. Disk media (legacy
# /media/audio/*) is now served by an authenticated, participant-checked route
# in routers/attachments.py; DB attachments go through /attachments/{id}, also
# authenticated. See attachments.py.


# ✅ Include Routers
app.include_router(auth_router, prefix="/auth", tags=["Authentication"])
app.include_router(users_router.router)
app.include_router(messages_router.router)
app.include_router(upload.router)
app.include_router(attachments.router)
# Device (FCM) token registration for push notifications.
app.include_router(devices_router.router)
# Group + DM conversations (create group, list, fetch/send/read, members).
app.include_router(conversations_router.router)
# Listen-together (live session) endpoints: POST /live/sessions, /live/ws/{id},
# /live/sessions/{id}/end. Without this include the whole /live prefix 404s and
# starting a listen-together session fails.
app.include_router(live_router.router)
# ICE (STUN/TURN) config for calls + Listen Together, served from env so TURN
# can be swapped/renewed without an app rebuild: GET /webrtc/ice.
app.include_router(webrtc_router.router)
# Shazam-style song recognition (proxied to AudD; needs AUDD_API_TOKEN set).
app.include_router(recognize_router.router)
# Ephemeral 24h Stories (friends-only): post/feed/view/viewers/delete + media.
app.include_router(stories_router.router)
# Legal consent: GET /policy status + POST /policy/accept (versioned re-consent).
app.include_router(policy_router.router)
# "Our Space": pinned relationship profiles (CRUD + moments). New tables are
# created by Base.metadata.create_all below — no ALTER needed.
app.include_router(spaces_router.router)
# Monetization entitlement: GET /plan + dev/trial toggle POST /plan/together.
app.include_router(plan_router.router)
app.include_router(wallpapers_router.router)
app.include_router(ozilane_router.router)
# Aluta Admin (backoffice) API — device-authorized, signed requests only.
app.include_router(admin_panel.router)
# Admin Phase 4: plans, payments, subscribers.
import admin_billing
app.include_router(admin_billing.router)
# "Send feedback" from the app (worked through in the admin panel).
app.include_router(feedback_router.router)
# Wallet Diary formats learned together (5 people agree → everyone's app).
app.include_router(wallet_formats_router.router)
# My Wallet Diary: wallet names users add, shared so others can pick them
# (name, type and colour only — no money data).
app.include_router(pochi_names_router.router)
# Our Wallet Diary: a group's or Our Space's shared money record, kept apart
# from chat (sealed entries, all-yes join votes). our_wallet.py has the rules.
app.include_router(our_wallet_router.router)
# My Wallet Diary kept the same on an account's devices: sealed changes only
# (the key comes from the backup recovery key, never sent here).
app.include_router(wallet_sync_router.router)
app.include_router(pochi_categories_router.router)
app.include_router(phone_claims_router.router)
# "Free music": search songs that are legally free to download (Jamendo CC +
# Internet Archive CC / public domain). JAMENDO_CLIENT_ID enables Jamendo.
app.include_router(free_music_router.router)
app.include_router(cover_art_router.router)
app.include_router(e2ee_keys_router.router)
app.include_router(e2ee_handover.router)
app.include_router(e2ee_history.router)
app.include_router(e2ee_scope.router)
app.include_router(e2ee_backup.router)
app.include_router(backup_media.router)
app.include_router(invites.router)
# Releases outside the Play Store: /download page, /app/latest (in-app update
# check), /admin/release uploader. Files on the Railway volume, not Postgres.
app.include_router(releases_router.router)
app.include_router(websocket_router)


# ✅ Create DB tables (creates new tables like media_assets; does NOT alter
#    existing ones).
Base.metadata.create_all(bind=engine)


# ✅ Idempotently add the media columns to the existing `messages` table.
#    create_all() won't ALTER an existing table, so we add them by hand. Uses
#    Postgres "ADD COLUMN IF NOT EXISTS" so it's safe to run on every boot.
def ensure_media_schema():
    stmts = [
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS message_type VARCHAR DEFAULT 'text'",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS media_url VARCHAR",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS media_name VARCHAR",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS media_mime VARCHAR",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS media_size INTEGER",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS media_duration INTEGER",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS purged BOOLEAN DEFAULT FALSE",
        "ALTER TABLE conversation_members ADD COLUMN IF NOT EXISTS last_cached_message_id INTEGER",
        "ALTER TABLE relationship_spaces ADD COLUMN IF NOT EXISTS background_url VARCHAR",
        # Wallet Diary's "Report a problem": which wallet / entry it's about.
        "ALTER TABLE feedback ADD COLUMN IF NOT EXISTS context VARCHAR",
        "ALTER TABLE relationship_spaces ADD COLUMN IF NOT EXISTS background_key TEXT",
        # Our Space without a photo: motif (NULL) or the Aluta watermark.
        "ALTER TABLE relationship_spaces ADD COLUMN IF NOT EXISTS background_style VARCHAR",
        "ALTER TABLE pinned_moments ADD COLUMN IF NOT EXISTS ref_key TEXT",
        # Conversation features: reactions / edit marker / delete tombstone.
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS reactions TEXT",
        # End-to-end encryption (e2ee_msgs.py).
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS e2ee INTEGER",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS e2ee_rev INTEGER DEFAULT 0",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS envelopes TEXT",
        "ALTER TABLE held_messages ADD COLUMN IF NOT EXISTS e2ee INTEGER",
        "ALTER TABLE held_messages ADD COLUMN IF NOT EXISTS envelopes TEXT",
        "ALTER TABLE device_tokens ADD COLUMN IF NOT EXISTS seal_device VARCHAR(64)",
        "ALTER TABLE e2ee_devices ADD COLUMN IF NOT EXISTS caps VARCHAR(80)",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS delivered_at TIMESTAMPTZ",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS edited BOOLEAN DEFAULT FALSE",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS is_deleted BOOLEAN DEFAULT FALSE",
        # Pin-a-message: expiry timestamp (NULL = not pinned).
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS pinned_until TIMESTAMPTZ",
        "ALTER TABLE messages ALTER COLUMN content DROP NOT NULL",
        # Group conversations: every message belongs to a conversation; group
        # messages have no single receiver, so receiver_id becomes nullable
        # (DMs still set it, keeping the 1:1 path unchanged).
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS conversation_id INTEGER",
        "ALTER TABLE messages ALTER COLUMN receiver_id DROP NOT NULL",
        # Direct-call phone number + profile picture on the user profile.
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS phone VARCHAR",
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS avatar_url VARCHAR",
        # Two-factor / password-recovery via TOTP (Google Authenticator).
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS totp_secret VARCHAR",
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS totp_enabled BOOLEAN DEFAULT FALSE",
        # Owner of a DB-stored attachment, for the authenticated media endpoint.
        # New uploads set this at upload time; pre-existing rows stay NULL and
        # are handled by the endpoint's legacy path (see routers/attachments.py).
        "ALTER TABLE media_assets ADD COLUMN IF NOT EXISTS uploader_id INTEGER",
        # Ephemeral shared songs: bytes are purged after the recipient caches
        # them locally (or after a 7-day TTL), keeping the row as a reference.
        # `data` must be nullable so it can be emptied on purge.
        "ALTER TABLE media_assets ADD COLUMN IF NOT EXISTS ephemeral BOOLEAN DEFAULT FALSE",
        "ALTER TABLE media_assets ADD COLUMN IF NOT EXISTS cached_at TIMESTAMPTZ",
        "ALTER TABLE media_assets ADD COLUMN IF NOT EXISTS purged_at TIMESTAMPTZ",
        "ALTER TABLE media_assets ALTER COLUMN data DROP NOT NULL",
        "ALTER TABLE media_assets ADD COLUMN IF NOT EXISTS obj VARCHAR(80)",
        "ALTER TABLE cloud_backups ADD COLUMN IF NOT EXISTS kid VARCHAR(16)",
        "ALTER TABLE friends ADD COLUMN IF NOT EXISTS by_name BOOLEAN",
        # QR device-linking: the desktop's platform/label carried on the pending
        # link (added here too in case login_links was created before these).
        "ALTER TABLE login_links ADD COLUMN IF NOT EXISTS device_label VARCHAR",
        "ALTER TABLE login_links ADD COLUMN IF NOT EXISTS device_platform VARCHAR",
        # 🔒 History hand-over at linking (e2ee_handover.py).
        "ALTER TABLE login_links ADD COLUMN IF NOT EXISTS seal_pub VARCHAR",
        "ALTER TABLE login_links ADD COLUMN IF NOT EXISTS sid VARCHAR",
        "ALTER TABLE login_links ADD COLUMN IF NOT EXISTS handover_state VARCHAR",
        "ALTER TABLE login_links ADD COLUMN IF NOT EXISTS handover TEXT",
        # Text-only stories: background colour (kind == "text"); added here in
        # case the stories table was created before this column existed.
        "ALTER TABLE stories ADD COLUMN IF NOT EXISTS background VARCHAR",
        # Legal consent: which Privacy Policy / Terms version the user accepted,
        # and when. Existing rows default to 0 so they're re-prompted once.
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS policy_version INTEGER DEFAULT 0",
        # Invitations (invites.py): who brought them to Aluta.
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS invited_by INTEGER",
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS member_no INTEGER",
        # The beta circle: new builds reach them before everyone else.
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS beta_circle BOOLEAN DEFAULT FALSE",
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS policy_accepted_at TIMESTAMPTZ",
        # Monetization: the 'Together' entitlement (free | together) + when it began.
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS plan_tier VARCHAR DEFAULT 'free'",
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS together_since TIMESTAMPTZ",
        # Our Diary: the author's per-memory typeface (client font key; null =
        # default). Added here in case diary_entries predates the column.
        "ALTER TABLE diary_entries ADD COLUMN IF NOT EXISTS font VARCHAR",
        # Our Playlist → Soundtrack of Us: how a track entered, and an
        # optional one-line memory. Added here in case playlist_tracks
        # predates these columns.
        "ALTER TABLE playlist_tracks ADD COLUMN IF NOT EXISTS source VARCHAR DEFAULT 'manual'",
        "ALTER TABLE playlist_tracks ADD COLUMN IF NOT EXISTS memo TEXT",
        "ALTER TABLE playlist_tracks ADD COLUMN IF NOT EXISTS audio_url VARCHAR",
        # 🔒 Sealed song copies / dedication voice notes: the key, sealed.
        "ALTER TABLE playlist_tracks ADD COLUMN IF NOT EXISTS audio_url_key TEXT",
        "ALTER TABLE dedications ADD COLUMN IF NOT EXISTS voice_note_url_key TEXT",
        # Daily "Us" question — mood variant (an emoji + label answer).
        "ALTER TABLE daily_prompt_answers ADD COLUMN IF NOT EXISTS mood VARCHAR",
        # Pinned-moment reactions become Slack-style multi-emoji (like the
        # diary): drop the one-per-user unique so a person can hold several
        # distinct emojis. The endpoint prevents duplicate (moment,user,emoji).
        "ALTER TABLE moment_reactions DROP CONSTRAINT IF EXISTS _moment_react_uc",
        # Our Diary entries can be grown from a kept Pinned Moment — link back
        # to the source moment and carry its thumbnail. Added here in case
        # diary_entries predates these columns.
        "ALTER TABLE diary_entries ADD COLUMN IF NOT EXISTS source_moment_id INTEGER",
        "ALTER TABLE diary_entries ADD COLUMN IF NOT EXISTS source_thumb TEXT",
        # Love capsule: the one-time unlock ping timestamp (so the background
        # notifier never double-fires). Added here in case love_capsules was
        # created by slice 1 before this column existed.
        "ALTER TABLE love_capsules ADD COLUMN IF NOT EXISTS notified_at TIMESTAMPTZ",
        # Secret hearts: mood, timed unsealing, opened receipt (hearts.py).
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS heart_mood VARCHAR",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS unlock_at TIMESTAMPTZ",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS sealed_content TEXT",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS opened_at TIMESTAMPTZ",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS heart_opens TEXT",
        # Group admins-only posting + polls (polls.py).
        "ALTER TABLE conversations ADD COLUMN IF NOT EXISTS admins_only BOOLEAN DEFAULT FALSE",
        "ALTER TABLE conversations ADD COLUMN IF NOT EXISTS share_history BOOLEAN DEFAULT FALSE",
        "ALTER TABLE conversations ADD COLUMN IF NOT EXISTS avatar_asset VARCHAR",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS poll TEXT",
        # Hearts with a photo/clip + group hearts for one member (hearts.py).
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS heart_for INTEGER",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS sealed_media TEXT",
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS heart_save BOOLEAN DEFAULT FALSE",
        # Song bed / lullaby extras (message_meta.py).
        "ALTER TABLE messages ADD COLUMN IF NOT EXISTS meta TEXT",
        # Video status preview (stories list).
        "ALTER TABLE stories ADD COLUMN IF NOT EXISTS thumb TEXT",
        # Song moments + duo statuses.
        "ALTER TABLE stories ADD COLUMN IF NOT EXISTS song_asset_id VARCHAR",
        "ALTER TABLE stories ADD COLUMN IF NOT EXISTS song_title VARCHAR",
        "ALTER TABLE stories ADD COLUMN IF NOT EXISTS media_key TEXT",
        "ALTER TABLE stories ADD COLUMN IF NOT EXISTS song_key TEXT",
        "ALTER TABLE stories ADD COLUMN IF NOT EXISTS song_start_ms INTEGER",
        "ALTER TABLE stories ADD COLUMN IF NOT EXISTS co_author_id INTEGER",
        # 🔒 A sealed duo for its co-author's audience.
        "ALTER TABLE stories ADD COLUMN IF NOT EXISTS caption_co TEXT",
        "ALTER TABLE stories ADD COLUMN IF NOT EXISTS media_key_co TEXT",
        # Ozilane Key: opaque per-user subject, linked-at cache, two-step flag.
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS ozkey_subject VARCHAR",
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS ozkey_linked_at TIMESTAMPTZ",
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS ozkey_2fa_enabled BOOLEAN DEFAULT FALSE",
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS must_change_password BOOLEAN DEFAULT FALSE",
        # Admin panel sign-up metrics: account creation time. New rows get
        # now(); existing rows are backfilled ONCE from their earliest known
        # activity (first message sent, else last login / last seen).
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS created_at TIMESTAMPTZ",
        "ALTER TABLE users ALTER COLUMN created_at SET DEFAULT now()",
        "UPDATE users SET created_at = COALESCE("
        "(SELECT MIN(m.timestamp) FROM messages m WHERE m.sender_id = users.id),"
        " last_login, last_seen, now()) WHERE created_at IS NULL",
        # Group scopes name up to 32 members. (Last: one transaction, so a
        # refusal here can't hold back the steps above.)
        "ALTER TABLE seal_scope_keys ALTER COLUMN scope TYPE VARCHAR(400)",
        "ALTER TABLE seal_scopes ALTER COLUMN scope TYPE VARCHAR(400)",
    ]
    try:
        with engine.begin() as conn:
            for s in stmts:
                try:
                    conn.execute(text(s))
                except Exception as e:  # noqa: BLE001
                    print(f"⚠️ ensure_media_schema stmt skipped: {e}")
    except Exception as e:  # noqa: BLE001
        print(f"⚠️ ensure_media_schema failed: {e}")


ensure_media_schema()


# ✅ Indexes the busiest reads need (create_all() doesn't add them to a table
#    that already exists). Each in its own transaction, so one that can't be
#    made now never holds back the others or the start; the next boot retries.
def ensure_indexes():
    stmts = [
        # The friend list / a 1:1 chat: the messages between two people.
        "CREATE INDEX IF NOT EXISTS ix_messages_pair_time "
        "ON messages (sender_id, receiver_id, timestamp DESC)",
        # Unread counts.
        "CREATE INDEX IF NOT EXISTS ix_messages_unread "
        "ON messages (receiver_id, sender_id) WHERE is_read = false",
        # "Who added me" (the unique key only helps "whom I added").
        "CREATE INDEX IF NOT EXISTS ix_friends_friend_id ON friends (friend_id)",
    ]
    for s in stmts:
        try:
            with engine.begin() as conn:
                if engine.dialect.name == "postgresql":
                    # Never wait long behind a busy table at start-up.
                    conn.execute(text("SET LOCAL lock_timeout = '5s'"))
                conn.execute(text(s))
        except Exception as e:  # noqa: BLE001
            print(f"⚠️ ensure_indexes skipped: {e}")


ensure_indexes()


# ✅ Every account's current number bound to its email (phone_binding.py):
#    the first boot binds them all; later boots only any set before. Cheap.
def bind_phone_numbers():
    from database import SessionLocal
    import phone_binding
    db = SessionLocal()
    try:
        n = phone_binding.backfill(db)
        if n:
            print(f"✅ bound {n} phone numbers to their emails")
    except Exception as e:  # noqa: BLE001
        db.rollback()
        print(f"⚠️ bind_phone_numbers failed: {e}")
    finally:
        db.close()


bind_phone_numbers()


# ✅ One-time backfill: fold every existing 1:1 message pair into a DM
#    conversation and stamp conversation_id onto those rows. Idempotent — it
#    only touches messages whose conversation_id is still NULL, so it no-ops on
#    every boot after the first (new messages are stamped at send time).
def backfill_dm_conversations():
    from database import SessionLocal
    import crud_conversations as cc
    from sqlalchemy import text as _text
    db = SessionLocal()
    try:
        pairs = db.execute(_text(
            """
            SELECT DISTINCT LEAST(sender_id, receiver_id)  AS a,
                            GREATEST(sender_id, receiver_id) AS b
            FROM messages
            WHERE conversation_id IS NULL
              AND receiver_id IS NOT NULL
              AND sender_id <> receiver_id
            """
        )).fetchall()
        made = 0
        for a, b in pairs:
            conv = cc.get_or_create_dm_conversation(db, int(a), int(b))
            db.execute(
                _text(
                    """
                    UPDATE messages SET conversation_id = :cid
                    WHERE conversation_id IS NULL
                      AND ((sender_id = :a AND receiver_id = :b)
                        OR (sender_id = :b AND receiver_id = :a))
                    """
                ),
                {"cid": conv.id, "a": int(a), "b": int(b)},
            )
            made += 1
        db.commit()
        if made:
            print(f"[migrate] backfilled {made} DM conversation(s)")
    except Exception as e:  # noqa: BLE001
        db.rollback()
        print(f"⚠️ backfill_dm_conversations failed: {e}")
    finally:
        db.close()


backfill_dm_conversations()


def number_existing_members():
    """Member numbers for accounts made before invitations (invites.py), in
    their true order of joining — once; later accounts get theirs at sign-up."""
    try:
        from database import SessionLocal
        import invites
        db = SessionLocal()
        try:
            n = invites.number_members(db)
            if n:
                print(f"[invites] numbered {n} member(s)")
        finally:
            db.close()
    except Exception as e:  # noqa: BLE001
        print(f"[invites] numbering skipped: {e}")


number_existing_members()


# ✅ Log whether push notifications can actually be sent. If this prints
#    "push=DISABLED", the backend has no Firebase service account, so incoming
#    calls / messages will NEVER wake a backgrounded or closed phone (the app
#    still works over the WebSocket while open). Set FIREBASE_SERVICE_ACCOUNT_JSON
#    and FIREBASE_PROJECT_ID on Railway to enable it.
def log_push_status():
    try:
        import push
        if push.push_available():
            print(f"[push] ENABLED (Firebase project={push._project_id()})")
        else:
            has_json = bool(config.FIREBASE_SERVICE_ACCOUNT_JSON)
            has_file = bool(config.FIREBASE_SERVICE_ACCOUNT_FILE)
            has_pid = bool(config.FIREBASE_PROJECT_ID)
            print(
                "[push] DISABLED — backgrounded phones will NOT wake on calls. "
                f"service_account_json={has_json} service_account_file={has_file} "
                f"project_id={has_pid}. Set FIREBASE_SERVICE_ACCOUNT_JSON + "
                "FIREBASE_PROJECT_ID to enable."
            )
    except Exception as e:  # noqa: BLE001
        print(f"[push] status check failed: {e}")


log_push_status()


# ✅ Health / discovery endpoint — Flutter uses this to auto-detect server IP
@app.get("/health")
def health_check():
    hostname = socket.gethostname()
    return {
        "status": "ok",
        "app": "aluta",
        "host": hostname,
    }


# ✅ API info endpoint. The site root ("/") now serves the Flutter web app (see
#    the StaticFiles mount at the bottom of this file), so the JSON welcome
#    message moved here to /api.
@app.get("/api")
def api_info():
    # Never the database URL (it holds the DB password): ENVIRONMENT
    # defaults to "development", so one missing variable on Railway used
    # to hand it to anyone who opened /api.
    return {"message": "Welcome to My Aluta API"}


# ✅ Legal documents. Served by the API itself so the app can link to them
#    directly (the consent gate opens /privacy and /terms) and they update with
#    a redeploy. Declared BEFORE the SPA catch-all below so these exact paths
#    win over the index.html fallback.
_LEGAL_DIR = os.path.join(os.path.dirname(__file__), "legal")


@app.get("/privacy", include_in_schema=False)
def privacy_policy():
    path = os.path.join(_LEGAL_DIR, "privacy.html")
    if os.path.isfile(path):
        return FileResponse(path, media_type="text/html")
    return Response(status_code=404)


@app.get("/terms", include_in_schema=False)
def terms_of_use():
    path = os.path.join(_LEGAL_DIR, "terms.html")
    if os.path.isfile(path):
        return FileResponse(path, media_type="text/html")
    return Response(status_code=404)


# ✅ Search engines: what to crawl and which pages exist. The app itself is a
#    Flutter canvas (not readable text), so these + the meta / loading-screen
#    text in web/index.html are what Google and link previews use.
_PUBLIC_BASE = os.getenv("PUBLIC_BASE_URL", "https://aluta.ozilane.com").rstrip("/")


@app.get("/robots.txt", include_in_schema=False)
def robots_txt():
    body = (
        "User-agent: *\n"
        "Allow: /\n"
        "Disallow: /admin/\n"
        "Disallow: /auth/\n"
        "Disallow: /attachments/\n"
        "Disallow: /media/\n"
        f"Sitemap: {_PUBLIC_BASE}/sitemap.xml\n"
    )
    return Response(body, media_type="text/plain")


@app.get("/sitemap.xml", include_in_schema=False)
def sitemap_xml():
    pages = [("/", "1.0", "weekly"), ("/about", "0.8", "monthly"),
             ("/privacy", "0.3", "yearly"), ("/terms", "0.3", "yearly")]
    urls = "".join(
        f"<url><loc>{_PUBLIC_BASE}{p}</loc><changefreq>{f}</changefreq>"
        f"<priority>{pr}</priority></url>"
        for p, pr, f in pages)
    xml = ('<?xml version="1.0" encoding="UTF-8"?>'
           '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">'
           f"{urls}</urlset>")
    return Response(xml, media_type="application/xml")


@app.get("/about", include_in_schema=False)
def about_aluta():
    path = os.path.join(_LEGAL_DIR, "about.html")
    if os.path.isfile(path):
        return FileResponse(path, media_type="text/html")
    return Response(status_code=404)


# ✅ Release uploads: key + size checked BEFORE the body is read (FastAPI
#    would otherwise spool a stranger's multi-GB upload to disk first).
app.add_middleware(releases_router.GuardUpload)


# ✅ CORS
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
    # "That number is already registered" → the app offers a claim.
    expose_headers=["X-Phone-Claimable"],
)


# ✅ Swagger Authorize Button
def custom_openapi():
    if app.openapi_schema:
        return app.openapi_schema

    openapi_schema = get_openapi(
        title="My Aluta API",
        version="1.0.0",
        description="API for My Aluta App with JWT Auth",
        routes=app.routes,
    )

    openapi_schema["components"]["securitySchemes"] = {
        "BearerAuth": {
            "type": "http",
            "scheme": "bearer",
            "bearerFormat": "JWT",
        }
    }

    for path in openapi_schema["paths"].values():
        for method in path.values():
            method["security"] = [{"BearerAuth": []}]

    app.openapi_schema = openapi_schema
    return app.openapi_schema


app.openapi = custom_openapi


# ✅ Serve the Flutter web app (built into ./webapp) at the site root.
#
#    IMPORTANT: this is a GET-only catch-all, NOT `app.mount("/", StaticFiles)`.
#    A Mount at "/" also matches WEBSOCKET scopes and can swallow the /ws and
#    /live/ws upgrade handshakes (which breaks chat read-receipts and listen-
#    together with "was not upgraded to websocket"). A plain @app.get route can
#    never match a WebSocket, so the API's WebSocket routes always win. It also
#    gives SPA deep-link fallback to index.html. Declared LAST so it only
#    handles GET paths the API routers / /health / /api / /media didn't.
_WEBAPP_DIR = os.path.join(os.path.dirname(__file__), "webapp")


# ✅ Aluta's emoji font for the Windows app (Google's Noto Color Emoji, SIL
#    Open Font Licence — assets/fonts/OFL.txt). Not bundled in the app so the
#    Android APK and web build stay small; Windows fetches it once and keeps
#    it (lib/services/emoji_font.dart). Public: it's just a font.
_EMOJI_FONT = os.path.join(os.path.dirname(__file__), "assets", "fonts",
                           "NotoColorEmoji.ttf")


@app.get("/fonts/emoji.ttf", include_in_schema=False)
async def _emoji_font():
    if not os.path.isfile(_EMOJI_FONT):
        return Response(status_code=404)
    resp = FileResponse(_EMOJI_FONT, media_type="font/ttf")
    resp.headers["Cache-Control"] = "public, max-age=31536000, immutable"
    return resp


# ✅ Aluta Admin web app (a separate Flutter web build) at /admin/. Lives in
#    ./adminapp so copying the main web build into ./webapp never touches it.
#    Its API is /admin/api/* (routed above, so it always wins over this).
_ADMINAPP_DIR = os.path.join(os.path.dirname(__file__), "adminapp")


@app.get("/admin", include_in_schema=False)
async def _admin_root():
    from fastapi.responses import RedirectResponse
    return RedirectResponse("/admin/")


@app.get("/admin/{full_path:path}", include_in_schema=False)
def _serve_admin_app(full_path: str, request: Request):
    if full_path.startswith("api/"):
        return Response(status_code=404)
    if os.path.isdir(_ADMINAPP_DIR):
        candidate = os.path.normpath(os.path.join(_ADMINAPP_DIR, full_path))
        if (full_path
                and candidate.startswith(_ADMINAPP_DIR)
                and os.path.isfile(candidate)):
            resp = static_web.serve(
                candidate, request,
                recheck=os.path.basename(candidate) in _WEB_SHELL)
        else:
            index = os.path.join(_ADMINAPP_DIR, "index.html")
            if not os.path.isfile(index):
                return Response("Admin app not deployed yet", status_code=404)
            resp = static_web.serve(index, request, recheck=True)
        # The admin panel must never be framed (clickjacking) or indexed.
        resp.headers["X-Frame-Options"] = "DENY"
        resp.headers["Content-Security-Policy"] = "frame-ancestors 'none'"
        resp.headers["X-Robots-Tag"] = "noindex, nofollow"
        resp.headers["Referrer-Policy"] = "no-referrer"
        return resp
    return Response("Admin app not deployed yet", status_code=404)


_WEB_SHELL = {
    "index.html", "flutter_bootstrap.js", "flutter_service_worker.js",
    "flutter.js", "main.dart.js", "version.json", "manifest.json",
}


@app.get("/{full_path:path}", include_in_schema=False)
def _serve_web_app(full_path: str, request: Request):
    if os.path.isdir(_WEBAPP_DIR):
        # Serve the requested static file if it exists (assets, js, wasm, …),
        # guarding against path traversal, else fall back to index.html.
        candidate = os.path.normpath(os.path.join(_WEBAPP_DIR, full_path))
        if (full_path
                and candidate.startswith(_WEBAPP_DIR)
                and os.path.isfile(candidate)):
            # The app's "shell" must always be re-checked, or a browser keeps
            # running last week's Aluta after a deploy. (Hashed assets and
            # big files keep normal caching.)
            return static_web.serve(
                candidate, request,
                recheck=os.path.basename(candidate) in _WEB_SHELL)
        index = os.path.join(_WEBAPP_DIR, "index.html")
        if os.path.isfile(index):
            return static_web.serve(index, request, recheck=True)
    return Response(status_code=404)


# ✅ Run server
if __name__ == "__main__":
    ip = socket.gethostbyname(socket.gethostname())
    print(f"🔗 Server running on: http://{ip}:8001")

    import uvicorn
    uvicorn.run("main:app", host="0.0.0.0", port=8001, reload=True)
