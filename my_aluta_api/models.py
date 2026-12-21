from sqlalchemy import (
    BigInteger,
    Column, DateTime, Integer, String, Text, TIMESTAMP, ForeignKey, Boolean,
    UniqueConstraint, LargeBinary, Date
)
from sqlalchemy.ext.declarative import declarative_base
from sqlalchemy.orm import relationship, deferred
from sqlalchemy.sql import func
from datetime import datetime, timezone

Base = declarative_base()

class User(Base):
    __tablename__ = "users"

    id = Column(Integer, primary_key=True, index=True)
    username = Column(String, unique=True, index=True, nullable=False)
    email = Column(String, unique=True, index=True, nullable=False)
    hashed_password = Column(String, nullable=False)

    is_online = Column(Boolean, default=False, nullable=False)
    last_seen = Column(TIMESTAMP, nullable=True)
    last_login = Column(DateTime, nullable=True)
    refresh_token = Column(String, nullable=True)
    # Optional phone number, used for one-tap direct calls between friends.
    phone = Column(String, nullable=True)
    # Optional profile picture, stored as an attachment ref (/attachments/<id>).
    avatar_url = Column(String, nullable=True)

    # Two-factor / account recovery (TOTP, e.g. Google Authenticator).
    # `totp_secret` is the base32 shared secret; `totp_enabled` flips true only
    # after the user confirms a first valid code. A user can reset a forgotten
    # password by proving a current TOTP code (see auth.py password-reset).
    totp_secret = Column(String, nullable=True)
    totp_enabled = Column(Boolean, default=False, nullable=False)

    # Ozilane Key (auth.ozilane.com) — passwordless identity + two-step sign-in.
    # `ozkey_subject` is the opaque per-user id sent to the service (a random
    # uuid, generated on first use — never a name/email). `ozkey_linked_at`
    # caches when a phone was linked, so the sign-in gate is a fast local check.
    # `ozkey_2fa_enabled` is the user's two-step choice (password, then a phone
    # approval), mirroring Sweepercom.
    ozkey_subject = Column(String, unique=True, index=True, nullable=True)
    ozkey_linked_at = Column(DateTime(timezone=True), nullable=True)
    ozkey_2fa_enabled = Column(
        Boolean, default=False, nullable=False, server_default="false")

    # Admin-forced password change: set by a back-office reset, cleared when the
    # user sets their own password. Prompts a forced change at next sign-in.
    must_change_password = Column(
        Boolean, default=False, nullable=False, server_default="false")
    # Who brought them to Aluta (an invitation they joined with) — kept for
    # both: "Asha brought you here" (invites.py).
    invited_by = Column(Integer, nullable=True, index=True)
    # Their place in the order of joining, fixed the first time it's shown
    # (an earlier account deleted later never moves it) — invites.py.
    member_no = Column(Integer, nullable=True)
    # The beta circle (routers/releases.py): new builds reach them first.
    beta_circle = Column(Boolean, default=False)

    # Legal consent: the highest Privacy Policy / Terms version this user has
    # accepted (see legal.py). 0 means "never accepted"; whenever the server's
    # CURRENT_POLICY_VERSION is higher than this, the app re-prompts the user to
    # read and agree before they can continue. `policy_accepted_at` records when.
    policy_version = Column(Integer, default=0, nullable=False, server_default="0")
    policy_accepted_at = Column(DateTime(timezone=True), nullable=True)

    # Monetization entitlement. 'free' (default) or 'together' (the paid tier that
    # unlocks multiple Our Spaces, forever history, and custom Space themes).
    # Billing isn't wired yet — a dev/trial toggle flips this — but every gate
    # reads from here, so a real billing webhook later only needs to set it.
    plan_tier = Column(String, default="free", nullable=False, server_default="free")
    together_since = Column(DateTime(timezone=True), nullable=True)
    # When the account was created (added 26 Oct 2026 for the admin panel's
    # sign-up metrics; older rows were backfilled from their first activity).
    created_at = Column(DateTime(timezone=True), server_default=func.now(),
                        nullable=True)

    sent_messages = relationship(
        "Message",
        foreign_keys="[Message.sender_id]",
        back_populates="sender",
        cascade="all, delete-orphan",
        passive_deletes=True
    )
    received_messages = relationship(
        "Message",
        foreign_keys="[Message.receiver_id]",
        back_populates="receiver",
        cascade="all, delete-orphan",
        passive_deletes=True
    )

    def __repr__(self):
        return f"<User(id={self.id}, username='{self.username}')>"


class Message(Base):
    __tablename__ = "messages"

    id = Column(Integer, primary_key=True, index=True)
    sender_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False)
    # receiver_id is the OTHER party in a 1:1 DM. It is NULL for group messages
    # (which fan out to a conversation's members instead). DMs still set it so
    # all the existing 1:1 endpoints/logic keep working unchanged.
    receiver_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=True)
    # The conversation this message belongs to. Backfilled for existing DMs and
    # set on every new message (DM or group). DMs also keep receiver_id set.
    conversation_id = Column(
        Integer, ForeignKey("conversations.id", ondelete="CASCADE"),
        nullable=True, index=True,
    )
    # Nullable now: media messages may carry an empty (or caption) content.
    content = Column(Text, nullable=True, default="")
    timestamp = Column(DateTime(timezone=True), default=func.now())
    is_read = Column(Boolean, default=False)
    read_at = Column(DateTime(timezone=True), nullable=True)
    delivered = Column(Boolean, default=False)
    # When it reached the receiver (book ticks: "Delivered 6:09 PM").
    delivered_at = Column(DateTime(timezone=True), nullable=True)

    # ── Media attachment (image / file / audio voice note) ──────────────────
    # message_type: "text" | "image" | "file" | "audio"
    message_type = Column(String, default="text", nullable=True)
    media_url = Column(String, nullable=True)      # e.g. /attachments/<id>
    media_name = Column(String, nullable=True)     # original filename
    media_mime = Column(String, nullable=True)     # content type
    media_size = Column(Integer, nullable=True)    # bytes
    media_duration = Column(Integer, nullable=True)  # audio length in ms

    # ── Conversation features ───────────────────────────────────────────────
    # reactions: JSON object mapping a reactor's user id -> emoji, e.g.
    #   {"3": "❤️", "7": "👍"}  (one reaction per user, WhatsApp-style)
    reactions = Column(Text, nullable=True)
    edited = Column(Boolean, default=False)      # set once content is edited
    is_deleted = Column(Boolean, default=False)  # tombstone: delete-for-everyone
    # Store-and-forward purge: once a message is DELIVERED and past a short
    # grace, the server drops its content + media bytes (the devices keep their
    # local copy). This flag marks such a tombstone so the client keeps its own
    # copy instead of treating the emptied server row as an edit/delete.
    purged = Column(Boolean, default=False, nullable=False, server_default="false")
    # When set to a future time, this message is "pinned" in the conversation
    # until that moment; the client shows it in a banner and auto-hides it once
    # the time passes. NULL = not pinned.
    pinned_until = Column(DateTime(timezone=True), nullable=True)

    # ── Secret hearts (message_type 'heart') — see hearts.py ─────────────────
    heart_mood = Column(String, nullable=True)            # love|miss|sorry|thanks|proud
    unlock_at = Column(DateTime(timezone=True), nullable=True)   # timed heart
    sealed_content = Column(Text, nullable=True)         # withheld note while sealed
    opened_at = Column(DateTime(timezone=True), nullable=True)   # FIRST open
    # Every opener: JSON {"<user id>": "<iso time>"} — a DM has one entry, a
    # group one per member who opened it (the "2 of 3 opened" count + info).
    heart_opens = Column(Text, nullable=True)
    # Group heart meant for ONE member: only they (and the sender) receive its
    # note + photo/clip; everyone else gets a locked heart (hearts.redact).
    heart_for = Column(Integer, nullable=True)
    # Timed heart with a photo/clip: the media fields are held here (JSON) while
    # sealed and restored on unseal, exactly like sealed_content for the note.
    sealed_media = Column(Text, nullable=True)
    # The sender let the receiver SAVE the photo / clip / song (off = view
    # only; the client hides every save button for it).
    heart_save = Column(Boolean, default=False, nullable=False,
                        server_default="false")
    # ── Polls (message_type 'poll', groups) — see polls.py ───────────────────
    # JSON {"q": str, "options": [str], "multi": bool, "votes": {uid: [idx]}}
    poll = Column(Text, nullable=True)
    # Small validated extras (message_meta.py), e.g. a song bed under a
    # voice note / a good-night lullaby: {"bed": {"title", "url", "clip"}}.
    meta = Column(Text, nullable=True)
    # ── End-to-end encryption (e2ee_msgs.py) ─────────────────────────────────
    # Set = the text is sealed: `content` stays empty and `envelopes` holds one
    # encrypted copy per device ({"<uid>:<device>": b64}); `e2ee_rev` counts
    # edits so devices re-open the new text.
    e2ee = Column(Integer, nullable=True)
    e2ee_rev = Column(Integer, nullable=True, default=0)
    envelopes = Column(Text, nullable=True)

    # New fields for visibility
    visible_to_sender = Column(Boolean, default=True)
    visible_to_receiver = Column(Boolean, default=True)

    sender = relationship("User", foreign_keys=[sender_id], back_populates="sent_messages")
    receiver = relationship("User", foreign_keys=[receiver_id], back_populates="received_messages")

    def __repr__(self):
        return (
            f"<Message(id={self.id}, sender_id={self.sender_id}, "
            f"receiver_id={self.receiver_id}, visible_to_sender={self.visible_to_sender}, "
            f"visible_to_receiver={self.visible_to_receiver})>"
        )


class Conversation(Base):
    """A chat thread. `is_group=False` is a 1:1 DM (exactly two members, no
    title/avatar); `is_group=True` is a named group with any number of members.
    Existing 1:1 message history is migrated into DM conversations on boot."""
    __tablename__ = "conversations"

    id = Column(Integer, primary_key=True, index=True)
    is_group = Column(Boolean, default=False, nullable=False)
    title = Column(String, nullable=True)       # group name (NULL for DMs)
    avatar_url = Column(String, nullable=True)  # group photo (NULL for DMs)
    # 🔒 A sealed group's name and photo address are sealed with the
    # members' key ("🔒s1.…"); the photo's attachment (its locked bytes)
    # is named here so members may fetch it.
    avatar_asset = Column(String, nullable=True)
    created_by = Column(
        Integer, ForeignKey("users.id", ondelete="SET NULL"), nullable=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now())
    updated_at = Column(DateTime(timezone=True), server_default=func.now())
    # Group setting: only admins may post (members can still react / vote).
    # 🔒 New members can read the messages from before they joined (a
    # member's phone hands them the older keys — e2ee_scope.py grants).
    share_history = Column(Boolean, default=False, nullable=False,
                           server_default="false")
    admins_only = Column(Boolean, default=False, nullable=False,
                         server_default="false")

    members = relationship(
        "ConversationMember",
        back_populates="conversation",
        cascade="all, delete-orphan",
        passive_deletes=True,
    )

    def __repr__(self):
        return f"<Conversation(id={self.id}, is_group={self.is_group})>"


class ConversationMember(Base):
    """A user's membership in a conversation, plus WhatsApp-style per-member
    delivery/read POINTERS (the highest message id delivered to / read by this
    member). Pointers give per-member unread counts and 'delivered/read by all'
    ticks + seen-by lists without a row per (message, member)."""
    __tablename__ = "conversation_members"

    id = Column(Integer, primary_key=True, index=True)
    conversation_id = Column(
        Integer, ForeignKey("conversations.id", ondelete="CASCADE"),
        index=True, nullable=False,
    )
    user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"),
        index=True, nullable=False,
    )
    role = Column(String, default="member", nullable=False)  # "admin" | "member"
    joined_at = Column(DateTime(timezone=True), server_default=func.now())

    last_read_message_id = Column(Integer, nullable=True)
    last_read_at = Column(DateTime(timezone=True), nullable=True)
    last_delivered_message_id = Column(Integer, nullable=True)
    last_delivered_at = Column(DateTime(timezone=True), nullable=True)
    # Store-and-forward: highest message id this member's DEVICE has cached
    # locally. The server purges a message's content only once EVERY member's
    # cached pointer covers it, so nothing is dropped before the recipient
    # provably holds its own copy.
    last_cached_message_id = Column(Integer, nullable=True)

    conversation = relationship("Conversation", back_populates="members")
    user = relationship("User", foreign_keys=[user_id], passive_deletes=True)

    __table_args__ = (
        UniqueConstraint("conversation_id", "user_id", name="_conv_member_uc"),
    )

    def __repr__(self):
        return (
            f"<ConversationMember(conversation_id={self.conversation_id}, "
            f"user_id={self.user_id}, role='{self.role}')>"
        )


class MuteStatus(Base):
    __tablename__ = "mute_status"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False)
    muted_user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False)

    user = relationship("User", foreign_keys=[user_id], passive_deletes=True)
    muted_user = relationship("User", foreign_keys=[muted_user_id], passive_deletes=True)

    __table_args__ = (UniqueConstraint('user_id', 'muted_user_id', name='_user_muted_user_uc'),)

    def __repr__(self):
        return f"<MuteStatus(user_id={self.user_id}, muted_user_id={self.muted_user_id})>"


class BlockStatus(Base):
    __tablename__ = "block_status"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False)
    blocked_user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False)

    user = relationship("User", foreign_keys=[user_id], passive_deletes=True)
    blocked_user = relationship("User", foreign_keys=[blocked_user_id], passive_deletes=True)

    __table_args__ = (UniqueConstraint('user_id', 'blocked_user_id', name='_user_blocked_user_uc'),)

    def __repr__(self):
        return f"<BlockStatus(user_id={self.user_id}, blocked_user_id={self.blocked_user_id})>"


class Friend(Base):
    __tablename__ = "friends"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False)
    friend_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False)
    # I added them by @username, without having their number: it stays hidden
    # from me until they add me back, or it turns up in my phone book
    # (crud.hidden_phones).
    by_name = Column(Boolean, nullable=True)

    user = relationship("User", foreign_keys=[user_id], passive_deletes=True)
    friend = relationship("User", foreign_keys=[friend_id], passive_deletes=True)

    __table_args__ = (UniqueConstraint('user_id', 'friend_id', name='_user_friend_uc'),)

    def __repr__(self):
        return f"<Friend(user_id={self.user_id}, friend_id={self.friend_id})>"


class MediaAsset(Base):
    """A chat attachment stored directly in Postgres (survives Railway
    redeploys, no external storage needed). Referenced by Message.media_url as
    /attachments/<id> and streamed back by the attachments router."""
    __tablename__ = "media_assets"

    id = Column(String, primary_key=True, index=True)   # uuid hex
    # Nullable: for EPHEMERAL assets (shared songs) the bytes are purged from
    # the server once the recipient has cached them locally (or after the TTL),
    # leaving this row as a lightweight reference. Non-ephemeral assets keep
    # their bytes for the life of the row.
    # DEFERRED: the bytes load only when code actually reads `.data` (serving
    # the file). Every other lookup — permission checks, purge sweeps, acks —
    # used to pull the whole blob (a 90 MB APK per row, dozens per chat open),
    # which ran Postgres out of memory and crash-looped it ("in recovery mode").
    data = deferred(Column(LargeBinary, nullable=True))  # raw bytes (None once purged)
    mime = Column(String, nullable=True)
    name = Column(String, nullable=True)
    size = Column(Integer, nullable=True)
    # Who uploaded this asset. Lets the uploader always fetch their own file
    # (e.g. previewing before the message is sent), and is the fast-path owner
    # check for the authenticated attachment endpoint. Nullable for pre-existing
    # rows uploaded before this column existed.
    uploader_id = Column(Integer, index=True, nullable=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now())

    # ── Ephemeral songs (server-storage minimisation) ───────────────────────
    # An ephemeral asset is a shared song whose bytes should NOT live on the
    # server long-term. The recipient downloads + caches it locally, then acks
    # (POST /attachments/<id>/cached), which purges the bytes here. A 7-day TTL
    # is the fallback purge for songs the recipient never fetched. The row stays
    # so the chat message keeps a valid reference; playback then uses the local
    # cache on both ends.
    ephemeral = Column(Boolean, default=False, nullable=False)
    cached_at = Column(DateTime(timezone=True), nullable=True)   # recipient acked
    purged_at = Column(DateTime(timezone=True), nullable=True)   # bytes nulled
    # Big files live in the bucket under this name instead of in `data`
    # (chat_media.py). A file is still here while either is set.
    obj = Column(String(80), nullable=True)

    def __repr__(self):
        return f"<MediaAsset(id={self.id}, mime='{self.mime}', size={self.size})>"


class DeviceToken(Base):
    """A Firebase Cloud Messaging (FCM) registration token for one of a user's
    devices. Used to push new-message / incoming-call notifications when the app
    is backgrounded or closed (the WebSocket is dead then). One row per device
    token; a token is unique and re-homed to whoever last registered it (tokens
    can migrate between users on a shared device after logout/login)."""
    __tablename__ = "device_tokens"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"),
        index=True, nullable=False,
    )
    token = Column(String, unique=True, index=True, nullable=False)
    platform = Column(String, nullable=True)   # "android" | "ios" | "web"
    # 🔒 This phone's end-to-end device id: its push carries only ITS OWN
    # sealed copy of a message (always small enough to fit).
    seal_device = Column(String(64), nullable=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now())
    updated_at = Column(DateTime(timezone=True), server_default=func.now())

    user = relationship("User", foreign_keys=[user_id], passive_deletes=True)

    def __repr__(self):
        return f"<DeviceToken(user_id={self.user_id}, platform='{self.platform}')>"


class PasswordResetCode(Base):
    """A short-lived email-delivered code for resetting a forgotten password.

    The plaintext code is never stored — only an HMAC of it (see auth.py). Codes
    expire after a few minutes, are single-use (`used`), and lock after too many
    wrong `attempts` to blunt brute force. This is the email-based recovery path;
    the authenticator (TOTP) path is separate and needs no stored code.
    """
    __tablename__ = "password_reset_codes"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"),
        index=True, nullable=False,
    )
    code_hash = Column(String, nullable=False)
    expires_at = Column(DateTime(timezone=True), nullable=False)
    used = Column(Boolean, default=False, nullable=False)
    attempts = Column(Integer, default=0, nullable=False)
    created_at = Column(DateTime(timezone=True), server_default=func.now())

    user = relationship("User", foreign_keys=[user_id], passive_deletes=True)

    def __repr__(self):
        return f"<PasswordResetCode(user_id={self.user_id}, used={self.used})>"


class LoginLink(Base):
    """A desktop QR-login handshake (WhatsApp-Web style).

    The desktop creates a pending link and shows `code` as a QR (and `pair_code`
    for manual entry). The signed-in phone approves it, which mints tokens stored
    here; the desktop polls with `code`, picks the tokens up ONCE, then the row is
    marked consumed. Links expire after a few minutes.
    """
    __tablename__ = "login_links"

    id = Column(Integer, primary_key=True, index=True)
    code = Column(String, unique=True, index=True, nullable=False)
    pair_code = Column(String, unique=True, index=True, nullable=False)
    status = Column(String, default="pending", nullable=False)  # pending|approved|consumed
    device_label = Column(String, nullable=True)
    device_platform = Column(String, nullable=True)
    user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=True
    )
    access_token = Column(Text, nullable=True)
    refresh_token = Column(Text, nullable=True)
    expires_at = Column(DateTime(timezone=True), nullable=False)
    created_at = Column(DateTime(timezone=True), server_default=func.now())
    # 🔒 History hand-over (e2ee_handover.py): the computer's one-time public
    # key (its fingerprint is inside `code`, i.e. the QR), the linked session,
    # and the phone's sealed package until the computer collects it ONCE.
    seal_pub = Column(String, nullable=True)
    sid = Column(String, nullable=True)
    handover_state = Column(String, nullable=True)   # wait | none | ready
    handover = deferred(Column(Text, nullable=True))

    user = relationship("User", foreign_keys=[user_id], passive_deletes=True)

    def __repr__(self):
        return f"<LoginLink(status='{self.status}', user_id={self.user_id})>"


class HistoryRequest(Base):
    """🔒 "Bring my messages from my other device" (e2ee_history.py).

    A device that can't open older sealed messages (it was set up after
    them) asks for them: it makes a one-time key, the code it shows carries
    that key's fingerprint, and another device of the SAME account that
    scans or types the code seals its unlocked texts to it. The server only
    ever holds the sealed package, until the asking device collects it once
    (or the request expires).
    """
    __tablename__ = "history_requests"

    id = Column(Integer, primary_key=True, index=True)
    code = Column(String, unique=True, index=True, nullable=False)
    user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False,
        index=True)
    sid = Column(String, nullable=False)          # the asking device's session
    seal_pub = Column(String, nullable=False)     # its one-time public key
    state = Column(String, default="wait", nullable=False)  # wait|none|ready
    package = deferred(Column(Text, nullable=True))
    expires_at = Column(DateTime(timezone=True), nullable=False)
    created_at = Column(DateTime(timezone=True), server_default=func.now())


class UserContactBook(Base):
    """The user's own phone-book name map (number-key → saved name), uploaded by
    their phone so the desktop app can personalise friends' names. Private to the
    user; one row per user, stored as a JSON string."""
    __tablename__ = "user_contact_books"

    user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"), primary_key=True
    )
    data = Column(Text, nullable=False, default="{}")
    updated_at = Column(
        DateTime(timezone=True), server_default=func.now(), onupdate=func.now()
    )

    user = relationship("User", foreign_keys=[user_id], passive_deletes=True)


class UserTrackOverrides(Base):
    """The user's edited song details (custom title/artist/album/genre/year),
    keyed by track path, backed up to their account so they survive an app
    reinstall / update or a move to a new device on the same account. Private to
    the user; one row per user, stored as a JSON string (same shape the client
    keeps in local prefs)."""
    __tablename__ = "user_track_overrides"

    user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"), primary_key=True
    )
    data = Column(Text, nullable=False, default="{}")
    updated_at = Column(
        DateTime(timezone=True), server_default=func.now(), onupdate=func.now()
    )

    user = relationship("User", foreign_keys=[user_id], passive_deletes=True)


class DeviceSession(Base):
    """A revocable session for a device linked via QR (WhatsApp "linked devices").

    Tokens minted for a QR link carry this session's `sid`; every authenticated
    request checks the session still exists and isn't revoked, so the user can
    sign a linked computer out remotely from their phone.
    """
    __tablename__ = "device_sessions"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"),
        index=True, nullable=False,
    )
    sid = Column(String, unique=True, index=True, nullable=False)
    label = Column(String, nullable=True)
    platform = Column(String, nullable=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now())
    last_seen_at = Column(DateTime(timezone=True), server_default=func.now())
    revoked = Column(Boolean, default=False, nullable=False)

    user = relationship("User", foreign_keys=[user_id], passive_deletes=True)

    def __repr__(self):
        return f"<DeviceSession(user_id={self.user_id}, label='{self.label}', revoked={self.revoked})>"


class Story(Base):
    """An ephemeral 24-hour "Story": a photo, a short video clip, or a
    "now playing" music moment posted by a user and shown to their friends.

    Media (photo/video) bytes live in a MediaAsset (uploaded via /upload/media
    with ephemeral=true); `media_asset_id` references it and the stories router
    serves those bytes friend-scoped at /stories/media/<asset_id>. A "music"
    story carries no uploaded media — just the track fields below.

    There is no scheduler: a story is "active" while `expires_at > now`, and
    expired rows are swept opportunistically on write (see routers/stories.py),
    mirroring the ephemeral-media purge pattern.
    """
    __tablename__ = "stories"

    id = Column(String, primary_key=True, index=True)   # uuid hex
    author_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"),
        index=True, nullable=False,
    )
    # "photo" | "video" | "music"
    kind = Column(String, nullable=False, default="photo")
    # For photo/video: the MediaAsset holding the bytes. Null for music stories.
    media_asset_id = Column(String, nullable=True)
    media_mime = Column(String, nullable=True)
    # Optional caption overlaid on the story.
    caption = Column(Text, nullable=True)
    # "Now playing" fields (music stories, or a caption's track badge).
    music_title = Column(String, nullable=True)
    music_artist = Column(String, nullable=True)
    music_art_url = Column(String, nullable=True)
    # Background colour (hex like "#RRGGBB" or "#AARRGGBB") for a text-only
    # story (kind == "text"); the caption holds the text.
    background = Column(String, nullable=True)
    # Tiny JPEG preview (data URI, ≤ ~30 KB) for a VIDEO status, so the
    # status list can show what it is before it's opened (photos use the
    # photo itself).
    thumb = Column(Text, nullable=True)
    # A song moment under a photo / text status: the clip (its own story
    # asset, ephemeral like the photo), its title, and where to start (ms).
    song_asset_id = Column(String, nullable=True)
    song_title = Column(String, nullable=True)
    song_start_ms = Column(Integer, nullable=True)
    # 🔒 A sealed status (e2ee_scope.py "s:<author>"): its words are sealed
    # strings, its photo / video / song locked on the phone — these carry
    # their keys, sealed for the author's audience.
    media_key = Column(Text, nullable=True)
    song_key = Column(Text, nullable=True)
    # A duo status: posted by one partner WITH the other — it shows in both
    # people's status lists as one post.
    co_author_id = Column(Integer, nullable=True)
    # 🔒 A sealed duo, as its co-author's audience opens it (their Stories
    # key): the caption and the photo's key. Served to whoever sees the duo
    # under the co-author.
    caption_co = Column(Text, nullable=True)
    media_key_co = Column(Text, nullable=True)

    created_at = Column(DateTime(timezone=True), server_default=func.now())
    expires_at = Column(DateTime(timezone=True), index=True, nullable=False)

    author = relationship("User", foreign_keys=[author_id], passive_deletes=True)

    def __repr__(self):
        return f"<Story(id={self.id}, author_id={self.author_id}, kind='{self.kind}')>"


class StoryReaction(Base):
    """A viewer's quick reaction to a story (the ❤️ 😂 🔥 row) — one per
    viewer, the latest wins — so the author's "Viewed by" list can show
    feelings, not just names. The reaction ALSO goes to their DM as a
    message. Cascades away with the story. Auto-created by create_all."""
    __tablename__ = "story_reactions"

    id = Column(Integer, primary_key=True, index=True)
    story_id = Column(
        String, ForeignKey("stories.id", ondelete="CASCADE"),
        index=True, nullable=False,
    )
    user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"),
        index=True, nullable=False,
    )
    emoji = Column(String, nullable=False)
    created_at = Column(DateTime(timezone=True), server_default=func.now())

    __table_args__ = (
        UniqueConstraint('story_id', 'user_id', name='_story_reaction_uc'),
    )


class StoryView(Base):
    """One "seen" record: `viewer_id` watched `story_id`. Unique per pair so a
    repeat view is idempotent; drives the author's "who viewed" list and the
    unseen-ring state on each viewer's tray."""
    __tablename__ = "story_views"

    id = Column(Integer, primary_key=True, index=True)
    story_id = Column(
        String, ForeignKey("stories.id", ondelete="CASCADE"),
        index=True, nullable=False,
    )
    viewer_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"),
        index=True, nullable=False,
    )
    viewed_at = Column(DateTime(timezone=True), server_default=func.now())

    __table_args__ = (
        UniqueConstraint('story_id', 'viewer_id', name='_story_viewer_uc'),
    )

    def __repr__(self):
        return f"<StoryView(story_id={self.story_id}, viewer_id={self.viewer_id})>"


# ─────────────────────────── "Our Space" ────────────────────────────────────
# A bond rendered as a *place* (a relationship profile), not a chat thread. It
# is a deliberate pin ("this connection matters"), kept intentionally scarce —
# the free tier allows one; the Together plan unlocks several (cap enforced in
# routers/spaces.py, not the schema, so it stays tunable). Owner-scoped for now:
# the creator pins and manages it, and members are carried as a set so a future
# "shared / mutual-visibility" mode can layer on without a migration (the §9
# open decision is parked, not foreclosed). Distinct from the plain `friends`
# circle, which stays exactly as-is.
class RelationshipSpace(Base):
    __tablename__ = "relationship_spaces"

    id = Column(Integer, primary_key=True, index=True)
    # The user who pinned the bond and can edit / unpin it.
    owner_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True
    )
    # Display name, e.g. "You & Belyner". Nullable → the client derives one from
    # the members when unset, so a Space is never nameless.
    name = Column(String, nullable=True)
    # Preset theme key (e.g. 'coral'); reuses the Now-Playing palette vocabulary
    # rather than a raw colour — presets only, never a free-for-all.
    theme = Column(String, nullable=True)
    # A user's optional custom PHOTO background for their Our Space view (a
    # /attachments/<id> URL). Per-row (each partner customises their own view);
    # None = the default motif theme. The device caches the image for offline.
    background_url = Column(String, nullable=True)
    # 🔒 A sealed background photo: its address with the key, sealed.
    background_key = Column(Text, nullable=True)
    # With no photo: the pattern behind the page — None = the romantic
    # motif (what a Space starts with), 'default' = the chat's music doodle,
    # 'watermark' = the Aluta mark lattice. A photo wins.
    background_style = Column(String, nullable=True)
    # The single hero card at the top of the friend list. Exactly one primary
    # per owner (enforced in the router on create / set-primary).
    is_primary = Column(Boolean, default=False, nullable=False)
    # 'free' | 'together'. The floor for gating multiple Spaces / forever-history
    # / custom themes; upgrading deepens closeness, never gates basic use.
    plan_tier = Column(String, default="free", nullable=False, server_default="free")
    # "Close since" — the moment the bond was pinned.
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )

    owner = relationship("User", foreign_keys=[owner_id], passive_deletes=True)
    members = relationship(
        "SpaceMember",
        back_populates="space",
        cascade="all, delete-orphan",
        passive_deletes=True,
    )
    moments = relationship(
        "PinnedMoment",
        back_populates="space",
        cascade="all, delete-orphan",
        passive_deletes=True,
    )

    def __repr__(self):
        return f"<RelationshipSpace(id={self.id}, owner_id={self.owner_id})>"


class SpaceMember(Base):
    __tablename__ = "space_members"

    id = Column(Integer, primary_key=True, index=True)
    space_id = Column(
        Integer, ForeignKey("relationship_spaces.id", ondelete="CASCADE"),
        nullable=False, index=True,
    )
    user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True
    )

    space = relationship("RelationshipSpace", back_populates="members")
    user = relationship("User", foreign_keys=[user_id], passive_deletes=True)

    __table_args__ = (
        UniqueConstraint('space_id', 'user_id', name='_space_member_uc'),
    )


class PinnedMoment(Base):
    """A saved memory inside a Space — a dedication, a voice note, a photo, the
    "first song", a note. The relationship's history, curated by hand."""
    __tablename__ = "pinned_moments"

    id = Column(Integer, primary_key=True, index=True)
    space_id = Column(
        Integer, ForeignKey("relationship_spaces.id", ondelete="CASCADE"),
        nullable=False, index=True,
    )
    author_id = Column(
        Integer, ForeignKey("users.id", ondelete="SET NULL"), nullable=True
    )
    # dedication | voice | photo | song | note
    kind = Column(String, nullable=False)
    # The payload: a media URL, a track JSON blob, or free text — kind decides.
    ref = Column(Text, nullable=True)
    # 🔒 A photo / video / voice / song kept sealed: its bytes are locked on
    # the phone; the address WITH its key is sealed here for the Space's
    # members ("🔒s1.…") — `ref` keeps the bare address.
    ref_key = Column(Text, nullable=True)
    caption = Column(String, nullable=True)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )

    space = relationship("RelationshipSpace", back_populates="moments")
    author = relationship("User", foreign_keys=[author_id], passive_deletes=True)


class MomentReaction(Base):
    """A partner's reaction to a pinned moment — makes moments a two-way keepsake
    instead of a one-sided pin. One heart per person per moment (they can change
    which). The optional `reply` column is reserved for short text replies so the
    table needs no later migration to gain them."""
    __tablename__ = "moment_reactions"

    id = Column(Integer, primary_key=True, index=True)
    moment_id = Column(
        Integer, ForeignKey("pinned_moments.id", ondelete="CASCADE"),
        nullable=False, index=True,
    )
    user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True
    )
    emoji = Column(String, nullable=True)   # a reaction (e.g. ❤️)
    reply = Column(String, nullable=True)   # reserved for short replies (future)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )

    __table_args__ = (
        UniqueConstraint('moment_id', 'user_id', 'emoji',
                         name='_moment_react_emoji_uc'),
    )


class MomentComment(Base):
    """A comment under a pinned moment — the growing conversation about a kept
    moment, mirroring Our Diary's threads. Shared across the bond; oldest-first.
    Auto-created; no ALTER."""
    __tablename__ = "moment_comments"

    id = Column(Integer, primary_key=True, index=True)
    moment_id = Column(
        Integer, ForeignKey("pinned_moments.id", ondelete="CASCADE"),
        nullable=False, index=True,
    )
    author_id = Column(
        Integer, ForeignKey("users.id", ondelete="SET NULL"), nullable=True,
    )
    body = Column(Text, nullable=False)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )

    author = relationship("User", foreign_keys=[author_id], passive_deletes=True)


class SharedListenDay(Base):
    """One row per (bond-pair, calendar day) the two listened together — the
    substrate for 'days in a song', the listen streak, and 'your song'. Keyed by
    pair_key='loId:hiId' (sorted) so a bond has a single series no matter who
    hosted. Written best-effort when a Listen Together session forms."""
    __tablename__ = "shared_listen_days"

    id = Column(Integer, primary_key=True, index=True)
    pair_key = Column(String, nullable=False, index=True)
    day = Column(Date, nullable=False)
    # What they were on that day (best-effort) → powers "your song".
    song_title = Column(String, nullable=True)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )

    __table_args__ = (
        UniqueConstraint('pair_key', 'day', name='_shared_listen_uc'),
    )


class PlaylistTrack(Base):
    """"Our Playlist" — a shared crate two partners build together. A song each
    of them can add; both see one list no matter who pinned it. Keyed by
    pair_key='loId:hiId' (sorted) so, like the streak series, it belongs to the
    BOND rather than to either owner-scoped Space — no migration needed to make
    it two-way. `ref` keeps the adder's local file path (best-effort) so they can
    tap to play it in sync; the partner may not have that exact file, so the
    crate stays meaningful as a curated list even when a track isn't playable
    on the other device."""
    __tablename__ = "playlist_tracks"

    id = Column(Integer, primary_key=True, index=True)
    pair_key = Column(String, nullable=False, index=True)
    added_by = Column(
        Integer, ForeignKey("users.id", ondelete="SET NULL"), nullable=True,
        index=True,
    )
    title = Column(String, nullable=False)
    artist = Column(String, nullable=True)
    # The adder's local path / URL for the track (best-effort; may not resolve
    # on the partner's device). Reserved-roomy so no later migration is needed.
    ref = Column(String, nullable=True)
    # Durable/ephemeral audio for cross-device play: when the adder uploads the
    # song bytes, this holds the /attachments/<id> URL both partners cache so
    # either can start a Listen Together from a local copy. NULL = title-only.
    audio_url = Column(String, nullable=True)
    # 🔒 A sealed song copy: its address WITH its key, sealed for the pair.
    audio_url_key = Column(Text, nullable=True)
    # How this track entered the soundtrack: manual | share | listen_together |
    # question | dedication. Drives the little source chip in the UI.
    source = Column(String, nullable=False, default="manual",
                    server_default="manual")
    # An optional one-line memory the couple attaches ("playing the night we…").
    memo = Column(Text, nullable=True)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )


class BondRequest(Base):
    """A pending "pin a bond" handshake. A Space is created for BOTH partners
    only once the recipient accepts — so an Our Space is mutual by construction
    rather than a unilateral pin. Kept in its own table (auto-created; no
    migration) so bond status can be derived at read time without altering
    RelationshipSpace. `status`: pending | accepted | declined | cancelled."""
    __tablename__ = "bond_requests"

    id = Column(Integer, primary_key=True, index=True)
    from_user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False, index=True,
    )
    to_user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False, index=True,
    )
    status = Column(
        String, nullable=False, default="pending", server_default="pending",
    )
    # An optional name the requester suggested for the Space.
    name = Column(String, nullable=True)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )
    responded_at = Column(DateTime(timezone=True), nullable=True)


class DiaryEntry(Base):
    """"Our Diary" — a shared romantic notebook for the two partners in a Space.
    Either partner writes; BOTH see every entry (the diary belongs to the bond,
    not to one person), so it strengthens the bond rather than being a private
    journal. Keyed by pair_key='loId:hiId' (sorted) exactly like the playlist and
    streak series, so it survives no matter which owner-scoped Space is read and
    needs no migration to be two-way.

    `kind`: 'memory' (something already shared, past) | 'plan' (something ahead).
    A 'plan' may carry `plan_date` (when it's meant to happen) and be `pinned` to
    request a reminder — the client schedules the actual device notification and
    also surfaces pinned upcoming plans in-app. Auto-created table; no ALTER."""
    __tablename__ = "diary_entries"

    id = Column(Integer, primary_key=True, index=True)
    pair_key = Column(String, nullable=False, index=True)
    author_id = Column(
        Integer, ForeignKey("users.id", ondelete="SET NULL"), nullable=True,
        index=True,
    )
    # 'memory' (past shared moment) | 'plan' (future plan involving both)
    kind = Column(String, nullable=False, default="memory",
                  server_default="memory")
    title = Column(String, nullable=True)
    body = Column(Text, nullable=False)
    # Only meaningful for a 'plan': the day it's meant to happen (drives the
    # reminder + the upcoming-plans ordering). Null for a 'memory'.
    plan_date = Column(Date, nullable=True, index=True)
    # A 'plan' the couple pinned for a reminder notification.
    pinned = Column(Boolean, nullable=False, default=False,
                    server_default="false")
    # The author's chosen typeface for THIS memory — a client font key
    # ('serif' | 'typewriter' | 'handwriting' | null=default). Each author's
    # memories carry their own 'hand', which both partners see, so the shared
    # notebook keeps each person's unique touch. Auto-created column; no ALTER.
    font = Column(String, nullable=True)
    # When this memory grew out of a kept Pinned Moment ("Write about this in
    # Our Diary"), link back to it: the source moment's id (for tap-to-navigate
    # back to the moments wall) and a durable thumbnail ref (the moment's media),
    # so the diary page shows the moment at its top. Null for a plain entry.
    source_moment_id = Column(
        Integer, ForeignKey("pinned_moments.id", ondelete="SET NULL"),
        nullable=True, index=True)
    source_thumb = Column(Text, nullable=True)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )
    updated_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )

    author = relationship("User", foreign_keys=[author_id], passive_deletes=True)


class DiaryReaction(Base):
    """A partner's emoji reaction on a diary entry. Slack-style: a person may add
    several DISTINCT emojis to one entry (one row each), and toggling the same
    emoji off removes it — so counts per emoji reflect who felt what. Either
    partner can react to any entry, author or not. Auto-created; no ALTER."""
    __tablename__ = "diary_reactions"

    id = Column(Integer, primary_key=True, index=True)
    entry_id = Column(
        Integer, ForeignKey("diary_entries.id", ondelete="CASCADE"),
        nullable=False, index=True,
    )
    user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False, index=True,
    )
    emoji = Column(String, nullable=False)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )

    __table_args__ = (
        UniqueConstraint('entry_id', 'user_id', 'emoji', name='_diary_react_uc'),
    )


class DiaryComment(Base):
    """A comment under a diary entry — the growing conversation about a memory or
    plan. Each entry has its own thread; comments are shared across the bond
    (both partners see them) and ordered oldest-first. Auto-created; no ALTER."""
    __tablename__ = "diary_comments"

    id = Column(Integer, primary_key=True, index=True)
    entry_id = Column(
        Integer, ForeignKey("diary_entries.id", ondelete="CASCADE"),
        nullable=False, index=True,
    )
    author_id = Column(
        Integer, ForeignKey("users.id", ondelete="SET NULL"), nullable=True,
    )
    body = Column(Text, nullable=False)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )

    author = relationship("User", foreign_keys=[author_id], passive_deletes=True)


class DailyPrompt(Base):
    """The one 'Us' question for a given calendar day — the same prompt for every
    couple that day, chosen deterministically from a curated list on first
    access and then fixed so the archive stays stable.
    kind: 'text' | 'music' | 'mood'. Auto-created; no ALTER."""
    __tablename__ = "daily_prompts"

    id = Column(Integer, primary_key=True, index=True)
    day = Column(Date, nullable=False, unique=True, index=True)
    kind = Column(String, nullable=False, default="text")
    body = Column(Text, nullable=False)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )


class DailyPromptAnswer(Base):
    """A partner's answer to a day's prompt. Keyed by pair_key so the bond owns
    one pair of answers per day; answers reveal to both only once BOTH have
    answered (simultaneous reveal). A music answer carries the track; its pick
    also flows into the soundtrack. One answer per partner per day.
    (mood column added via ADD COLUMN IF NOT EXISTS.)"""
    __tablename__ = "daily_prompt_answers"

    id = Column(Integer, primary_key=True, index=True)
    pair_key = Column(String, nullable=False, index=True)
    day = Column(Date, nullable=False, index=True)
    user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False, index=True,
    )
    answer_text = Column(Text, nullable=True)
    track_title = Column(String, nullable=True)
    track_artist = Column(String, nullable=True)
    track_ref = Column(String, nullable=True)
    # A 'mood'-kind prompt's answer: an emoji + label (e.g. "🥰 loved"). Added
    # via ADD COLUMN IF NOT EXISTS in main.py (see ensure_media_schema).
    mood = Column(String, nullable=True)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )

    __table_args__ = (
        UniqueConstraint('pair_key', 'day', 'user_id', name='_daily_answer_uc'),
    )


class Dedication(Base):
    """A song sent as a feeling — 'send a song' upgraded into an event. Carries
    an optional mood, a short line, and (optionally) a voice note, delivered to
    the partner with a single nudge. Opening it plays the song + note; it also
    auto-lands in the soundtrack. Keyed by pair_key so it belongs to the bond.
    Auto-created; no ALTER."""
    __tablename__ = "dedications"

    id = Column(Integer, primary_key=True, index=True)
    pair_key = Column(String, nullable=False, index=True)
    from_user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False, index=True,
    )
    track_title = Column(String, nullable=False)
    track_artist = Column(String, nullable=True)
    track_ref = Column(String, nullable=True)
    mood = Column(String, nullable=True)
    note = Column(Text, nullable=True)
    voice_note_url = Column(String, nullable=True)
    # 🔒 A sealed voice note: its address WITH its key, sealed for the two
    # of them (the app puts the key back on voice_note_url when it opens).
    voice_note_url_key = Column(Text, nullable=True)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )
    opened_at = Column(DateTime(timezone=True), nullable=True)

    sender = relationship("User", foreign_keys=[from_user_id],
                          passive_deletes=True)


class LoveCapsule(Base):
    """A song + message locked until a chosen time — the long-distance power
    move (§5.5). Both partners see a countdown; at unlock_at it opens, and a
    'sync_listen' capsule invites a 'press play together'. Keyed by pair_key so
    the bond owns it regardless of who created it. Auto-created; no ALTER."""
    __tablename__ = "love_capsules"

    id = Column(Integer, primary_key=True, index=True)
    pair_key = Column(String, nullable=False, index=True)
    created_by = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False, index=True,
    )
    track_title = Column(String, nullable=True)
    track_artist = Column(String, nullable=True)
    track_ref = Column(String, nullable=True)
    message = Column(Text, nullable=True)
    media_url = Column(String, nullable=True)
    unlock_at = Column(DateTime(timezone=True), nullable=False, index=True)
    # 'message' (a letter + song) | 'sync_listen' (press play together at unlock)
    mode = Column(String, nullable=False, default="message",
                  server_default="message")
    opened_at = Column(DateTime(timezone=True), nullable=True)
    # When the server fired the one-time unlock ping to both partners (so the
    # background notifier never double-notifies). Null until it unlocks.
    notified_at = Column(DateTime(timezone=True), nullable=True)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )

    creator = relationship("User", foreign_keys=[created_by],
                           passive_deletes=True)


class CoupleStreak(Base):
    """The bond's "In tune" streak (§5.7) — consecutive days with a meaningful
    act between the two (answered the daily question, listened together, wrote
    in the diary, sent a dedication, kept a moment). Keyed by pair_key='lo:hi'.
    Computed from those source tables and cached here so the hub paints fast.
    Auto-created; no ALTER."""
    __tablename__ = "couple_streaks"

    pair_key = Column(String, primary_key=True)
    current_days = Column(Integer, nullable=False, default=0, server_default="0")
    longest_days = Column(Integer, nullable=False, default=0, server_default="0")
    last_active_date = Column(Date, nullable=True)
    updated_at = Column(
        DateTime(timezone=True), server_default=func.now(), onupdate=func.now()
    )


class CoupleUnlock(Base):
    """A cosmetic reward a bond has earned via its streak (§5.7) — e.g. a shared
    theme or the 'anniversary vinyl' disc skin. One row per (pair_key, kind);
    the uniqueness makes the milestone grant idempotent (and the one-time
    'you unlocked …' nudge fire exactly once). Auto-created; no ALTER."""
    __tablename__ = "couple_unlocks"

    id = Column(Integer, primary_key=True, index=True)
    pair_key = Column(String, nullable=False, index=True)
    kind = Column(String, nullable=False)
    unlocked_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )

    __table_args__ = (
        UniqueConstraint('pair_key', 'kind', name='_couple_unlock_uc'),
    )


class OzkeyTrustedDevice(Base):
    """A device the user chose to trust for 30 days, so two-step sign-in is
    skipped on it. Only a hash of the opaque trust token is stored. Auto-created
    by create_all; no ALTER."""
    __tablename__ = "ozkey_trusted_devices"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, index=True, nullable=False)
    token_hash = Column(String, unique=True, index=True, nullable=False)
    label = Column(String, nullable=True)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False)
    expires_at = Column(DateTime(timezone=True), nullable=False)


class OnlineWatch(Base):
    """"Tell me when they're online": {watcher_id} gets ONE heads-up the next
    time {target_id} comes online, then the row is deleted. Stale rows (7 days)
    are ignored. Auto-created by create_all; no ALTER."""
    __tablename__ = "online_watches"
    __table_args__ = (
        UniqueConstraint("watcher_id", "target_id", name="uq_online_watch"),
    )

    id = Column(Integer, primary_key=True, index=True)
    watcher_id = Column(Integer, index=True, nullable=False)
    target_id = Column(Integer, index=True, nullable=False)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False)


class QuickStatus(Base):
    """A short, self-expiring status ("Free to talk", "Busy", "Driving",
    "Sleeping"). One row per user; expired rows are simply ignored.
    Auto-created by create_all; no ALTER."""
    __tablename__ = "quick_statuses"

    user_id = Column(Integer, primary_key=True)
    status = Column(String, nullable=False)
    expires_at = Column(DateTime(timezone=True), nullable=False)


class UserClock(Base):
    """The user's UTC offset in minutes (sent with the presence heartbeat), so
    'deliver at their morning' knows when their morning is. Auto-created."""
    __tablename__ = "user_clocks"

    user_id = Column(Integer, primary_key=True)
    tz_offset_min = Column(Integer, nullable=False, default=180)
    updated_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False)


class HeldMessage(Base):
    """A DM written at night and held for the friend's morning: released (as a
    normal message) when they first open Aluta after `deliver_after` (their
    local 05:00), or at the latest a few hours later. Auto-created."""
    __tablename__ = "held_messages"

    id = Column(Integer, primary_key=True, index=True)
    sender_id = Column(Integer, index=True, nullable=False)
    receiver_id = Column(Integer, index=True, nullable=False)
    content = Column(Text, nullable=False)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False)
    deliver_after = Column(DateTime(timezone=True), index=True, nullable=False)
    # Encrypted hold: content "" and the sealed copies (e2ee_msgs.py).
    e2ee = Column(Integer, nullable=True)
    envelopes = Column(Text, nullable=True)


class UserSetting(Base):
    """Small per-user settings blobs that should follow the account across a
    reinstall / new device (e.g. key 'chat_wallpaper'). `data` is the client's
    JSON as-is; `rev` is the client's change time (ms) — newest wins.
    Auto-created by create_all; no ALTER."""
    __tablename__ = "user_settings"
    __table_args__ = (UniqueConstraint("user_id", "key", name="uq_user_setting"),)

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, index=True, nullable=False)
    key = Column(String, nullable=False)
    data = Column(Text, nullable=False, default="{}")
    rev = Column(String, nullable=False, default="0")
    updated_at = Column(
        DateTime(timezone=True), server_default=func.now(), onupdate=func.now())


class ListenIntent(Base):
    """'Notify me when she's online — to listen together': rides alongside an
    OnlineWatch so the heads-up (WS + push, on any of the watcher's devices)
    says "ready to listen together?" and offers it. Cleared when it fires or
    the watch is dropped. Auto-created by create_all; no ALTER."""
    __tablename__ = "listen_intents"
    __table_args__ = (
        UniqueConstraint("watcher_id", "target_id", name="uq_listen_intent"),
    )

    id = Column(Integer, primary_key=True, index=True)
    watcher_id = Column(Integer, index=True, nullable=False)
    target_id = Column(Integer, index=True, nullable=False)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False)


class PlayWatch(Base):
    """"Tell me when they play music": {watcher_id} gets ONE heads-up (WS +
    push, offering Tune in) the next time {target_id} starts a song the
    watcher is allowed to see, then the row is deleted. Stale after 7 days.
    Auto-created by create_all; no ALTER."""
    __tablename__ = "play_watches"
    __table_args__ = (
        UniqueConstraint("watcher_id", "target_id", name="uq_play_watch"),
    )

    id = Column(Integer, primary_key=True, index=True)
    watcher_id = Column(Integer, index=True, nullable=False)
    target_id = Column(Integer, index=True, nullable=False)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False)


class UserDevice(Base):
    """What each install of Aluta runs on — reported by the app on start-up
    (POST /devices/report). Powers the admin panel's device split (Android /
    Windows / Web on iPhone / …) and app-version spread. One row per install;
    `last_seen` moves on every report. Auto-created by create_all; no ALTER."""
    __tablename__ = "user_devices"
    __table_args__ = (
        UniqueConstraint("user_id", "install_id", name="uq_user_device"),
    )

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, index=True, nullable=False)
    install_id = Column(String, nullable=False)
    # android | windows | ios | macos | linux | web-ios | web-android | web-desktop
    platform = Column(String, nullable=False, index=True)
    os_version = Column(String, nullable=True)
    app_version = Column(String, nullable=True)
    user_agent = Column(String, nullable=True)
    first_seen = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False)
    last_seen = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False,
        index=True)


# ── Aluta Admin (backoffice) — see admin_panel.py ───────────────────────────
# Admin access = owner password + an APPROVED device. Each admin browser holds a
# non-extractable ECDSA P-256 key; the server keeps only the public half and
# every admin request is signed with it. All tables auto-created; no ALTER.

class AdminDevice(Base):
    __tablename__ = "admin_devices"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, index=True, nullable=False)
    key_id = Column(String, unique=True, index=True, nullable=False)  # sha256(spki)
    public_key = Column(Text, nullable=False)        # base64 SPKI (DER)
    name = Column(String, nullable=True)
    user_agent = Column(String, nullable=True)
    # pending | recovering | trusted | denied | revoked
    status = Column(String, nullable=False, default="pending")
    probation_until = Column(DateTime(timezone=True), nullable=True)
    activate_at = Column(DateTime(timezone=True), nullable=True)   # recovery delay
    approved_by = Column(Integer, nullable=True)     # admin_devices.id
    approved_at = Column(DateTime(timezone=True), nullable=True)
    pair_code_hash = Column(String, nullable=True)
    pair_expires_at = Column(DateTime(timezone=True), nullable=True)
    pair_attempts = Column(Integer, nullable=False, default=0)
    request_ip = Column(String, nullable=True)
    last_ip = Column(String, nullable=True)
    last_used_at = Column(DateTime(timezone=True), nullable=True)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False)


class AdminSession(Base):
    __tablename__ = "admin_sessions"

    id = Column(Integer, primary_key=True, index=True)
    token_hash = Column(String, unique=True, index=True, nullable=False)
    user_id = Column(Integer, index=True, nullable=False)
    device_id = Column(Integer, index=True, nullable=False)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False)
    last_used_at = Column(DateTime(timezone=True), nullable=False)
    expires_at = Column(DateTime(timezone=True), nullable=False)
    revoked = Column(Boolean, nullable=False, default=False)


class AdminRecoveryCode(Base):
    __tablename__ = "admin_recovery_codes"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, index=True, nullable=False)
    code_hash = Column(String, nullable=False)
    used_at = Column(DateTime(timezone=True), nullable=True)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False)


class AdminState(Base):
    """Per-owner admin security state: bootstrap burn, wrong-password lockout,
    and the 'Not me — lock admin' freeze (lifted only by a NEW Aluta password,
    signed in from a trusted device)."""
    __tablename__ = "admin_state"

    user_id = Column(Integer, primary_key=True)
    bootstrap_used = Column(Boolean, nullable=False, default=False)
    fail_count = Column(Integer, nullable=False, default=0)
    fail_window_start = Column(DateTime(timezone=True), nullable=True)
    locked_until = Column(DateTime(timezone=True), nullable=True)
    lockouts = Column(Integer, nullable=False, default=0)
    lockout_window_start = Column(DateTime(timezone=True), nullable=True)
    frozen_at = Column(DateTime(timezone=True), nullable=True)
    frozen_pw_fp = Column(String, nullable=True)


class AdminAuditLog(Base):
    __tablename__ = "admin_audit_log"

    id = Column(Integer, primary_key=True, index=True)
    at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False,
        index=True)
    user_id = Column(Integer, nullable=True)
    device_id = Column(Integer, nullable=True)
    action = Column(String, nullable=False)
    target = Column(String, nullable=True)
    detail = Column(Text, nullable=True)
    ip = Column(String, nullable=True)
    ok = Column(Boolean, nullable=False, default=True)


class Feedback(Base):
    """What people think of Aluta — ideas, problems, praise — sent from the
    app's "Send feedback" page and worked through in the admin panel.
    Auto-created by create_all; no ALTER."""
    __tablename__ = "feedback"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, index=True, nullable=False)
    kind = Column(String, nullable=False, default="idea")   # idea|problem|praise|other
    area = Column(String, nullable=True)       # chat|music|spaces|calls|stories|other
    rating = Column(Integer, nullable=True)    # 1..5, optional
    message = Column(Text, nullable=False)
    platform = Column(String, nullable=True)
    app_version = Column(String, nullable=True)
    # Where in the app it was sent from, e.g. "group wallet #12 · entry #88"
    # (Wallet Diary's "Report a problem") — never amounts or notes.
    context = Column(String, nullable=True)
    # new | seen | planned | done | wontfix
    status = Column(String, nullable=False, default="new", index=True)
    admin_note = Column(Text, nullable=True)   # shown to the person as "Our reply"
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False,
        index=True)
    updated_at = Column(DateTime(timezone=True), nullable=True)


class RelayStatus(Base):
    """Latest health report pushed by a TURN relay box (turn.ozilane.com) every
    minute — signed with TURN_SHARED_SECRET — shown on the admin Overview.
    One row per relay name. Auto-created by create_all; no ALTER."""
    __tablename__ = "relay_status"

    name = Column(String, primary_key=True)
    reported_at = Column(DateTime(timezone=True), nullable=False)
    payload = Column(Text, nullable=False, default="{}")


class AppInstall(Base):
    """Which Aluta build each person is running — reported by the app on
    every socket connect. Only used to let a BONDED partner (accepted,
    mutual) see "they're on an older Aluta" and invite them along; nobody
    else ever sees it. Auto-created by create_all; no ALTER."""
    __tablename__ = "app_installs"

    user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"), primary_key=True)
    version = Column(String, nullable=True)   # "1.0.7"
    build = Column(Integer, nullable=True)    # as the app counts it
    slot = Column(String, nullable=True)      # android | android-universal | windows | web
    updated_at = Column(DateTime(timezone=True), nullable=True)


class UpdateNudge(Base):
    """"Bring them along" — one invite per new version per pair. When the
    invited partner shows up on that version (or newer), `arrived_at` is set
    and the inviter hears "they're here ✨". Auto-created; no ALTER."""
    __tablename__ = "update_nudges"
    __table_args__ = (
        UniqueConstraint("from_user_id", "to_user_id", "version",
                         name="_update_nudge_uc"),
    )

    id = Column(Integer, primary_key=True, index=True)
    from_user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False, index=True)
    to_user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False, index=True)
    version = Column(String, nullable=False)
    created_at = Column(
        DateTime(timezone=True), server_default=func.now(), nullable=False)
    arrived_at = Column(DateTime(timezone=True), nullable=True)


class AccountControl(Base):
    """Admin controls on one account (Admin Phase 2). Absent row = a normal
    account. `disabled` pauses it (no sign-in, every token refused);
    `delete_after` = full delete requested — the account is frozen (paused)
    until then, restorable, then hard-deleted by the server's hourly job;
    `signed_out_at` = "sign out everywhere": tokens issued before it stop
    working. Auto-created by create_all; no ALTER."""
    __tablename__ = "account_controls"

    user_id = Column(
        Integer, ForeignKey("users.id", ondelete="CASCADE"), primary_key=True)
    disabled = Column(Boolean, default=False, nullable=False)
    reason = Column(String, nullable=True)
    disabled_at = Column(DateTime(timezone=True), nullable=True)
    delete_after = Column(DateTime(timezone=True), nullable=True)
    signed_out_at = Column(DateTime(timezone=True), nullable=True)


# ── Subscriptions (Admin Phase 4) ───────────────────────────────────────────
# Plans are sold per PERSON (Together) or per PAIR (Bigger Our Space, keyed by
# the bond's pair_key "lo:hi"). A paid month is an Entitlement row with a
# start and an end; renewing adds a row that starts where the last one ends.
# A lapse never deletes anything — the gates just fall back to the free rules
# (read-only beyond them) until renewed. Auto-created by create_all; no ALTER.
class BillingPlan(Base):
    __tablename__ = "billing_plans"

    code = Column(String, primary_key=True)          # 'together' | 'space_plus'
    name = Column(String, nullable=False)
    scope = Column(String, nullable=False)           # 'person' | 'pair'
    price_tzs = Column(Integer, nullable=False, default=0)   # per month
    # 12 months cost this many months' price (e.g. 10 → two months free).
    year_months = Column(Integer, nullable=False, default=10)
    space_mb = Column(Integer, nullable=True)        # space_plus: the pair's cap
    active = Column(Boolean, nullable=False, default=True)
    sort = Column(Integer, nullable=False, default=0)
    updated_at = Column(DateTime(timezone=True), server_default=func.now(),
                        onupdate=func.now())


class Entitlement(Base):
    __tablename__ = "entitlements"

    id = Column(Integer, primary_key=True, index=True)
    plan_code = Column(String, nullable=False, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"),
                     nullable=True, index=True)      # person plans
    pair_key = Column(String, nullable=True, index=True)  # pair plans
    starts_at = Column(DateTime(timezone=True), nullable=False)
    ends_at = Column(DateTime(timezone=True), nullable=True)  # null = no end
    source = Column(String, nullable=False, default="admin")  # payment|admin|legacy
    payment_id = Column(Integer, nullable=True)
    granted_by = Column(Integer, nullable=True)
    note = Column(String, nullable=True)
    revoked_at = Column(DateTime(timezone=True), nullable=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now(),
                        nullable=False)


class Payment(Base):
    """A mobile-money payment the person reported (their transaction code),
    waiting for the owner to check it and confirm."""
    __tablename__ = "payments"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"),
                     nullable=False, index=True)
    plan_code = Column(String, nullable=False)
    months = Column(Integer, nullable=False, default=1)
    amount_tzs = Column(Integer, nullable=False, default=0)
    network = Column(String, nullable=False, default="M-Pesa")
    txn_code = Column(String, nullable=False, unique=True, index=True)
    payer_phone = Column(String, nullable=True)
    pair_key = Column(String, nullable=True)
    partner_id = Column(Integer, nullable=True)
    status = Column(String, nullable=False, default="pending", index=True)
    # Made while billing was in test mode (no real money) — kept out of
    # revenue.
    sandbox = Column(Boolean, nullable=False, default=False)
    note = Column(String, nullable=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now(),
                        nullable=False)
    decided_at = Column(DateTime(timezone=True), nullable=True)
    decided_by = Column(Integer, nullable=True)


class BillingSettings(Base):
    """Where people send money (one row, id=1), set in the admin panel."""
    __tablename__ = "billing_settings"

    id = Column(Integer, primary_key=True)
    pay_network = Column(String, nullable=True)   # e.g. 'M-Pesa'
    pay_number = Column(String, nullable=True)    # e.g. a Lipa number / phone
    pay_name = Column(String, nullable=True)      # the name the payer sees
    instructions = Column(Text, nullable=True)
    # Test mode: no real money (until an official M-Pesa API / Lipa number).
    # The app says so on the pay screen; any code works; revenue skips them.
    sandbox = Column(Boolean, nullable=False, default=True)


class PlanLimit(Base):
    """How much of each metered thing a plan level gives (Admin Phase 4.1).
    plan_code 'free' is everyone's light free amount; -1 = unlimited.
    Edited in the admin panel; billing.DEFAULT_LIMITS fills gaps."""
    __tablename__ = "plan_limits"

    plan_code = Column(String, primary_key=True)
    meter = Column(String, primary_key=True)
    value = Column(Integer, nullable=False)


class UsageCounter(Base):
    """Per-person daily use of a metered thing (e.g. song recognitions)."""
    __tablename__ = "usage_counters"

    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"),
                     primary_key=True)
    meter = Column(String, primary_key=True)
    day = Column(Date, primary_key=True)
    count = Column(Integer, nullable=False, default=0)

class UserWake(Base):
    """When someone first came online each day (two weeks kept) — their usual
    wake time lets a sealed heart open "when she wakes up" (rhythms.py)."""
    __tablename__ = "user_wake"

    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"),
                     primary_key=True)
    day = Column(Date, primary_key=True)
    first_at = Column(DateTime(timezone=True), nullable=False)


# ── End-to-end encryption (Aluta Seal) ───────────────────────────────────────
# Only PUBLIC keys live here. Each signed-in app install is one device with its
# own identity; friends' phones fetch a bundle per device to start a session.
class E2eeDevice(Base):
    __tablename__ = "e2ee_devices"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"),
                     index=True, nullable=False)
    device_id = Column(String(64), nullable=False)   # random, made by the app
    ik_sig = Column(String, nullable=False)          # Ed25519 identity (b64)
    ik_dh = Column(String, nullable=False)           # X25519 identity (b64)
    ik_dh_sig = Column(String, nullable=False)
    spk_id = Column(Integer, nullable=False)
    spk = Column(String, nullable=False)
    spk_sig = Column(String, nullable=False)
    label = Column(String, nullable=True)
    platform = Column(String, nullable=True)
    # What this app can open beyond sealed text ("m1" = sealed media v1),
    # comma separated — a friend only seals media when every device can.
    caps = Column(String(80), nullable=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now())
    updated_at = Column(DateTime(timezone=True), server_default=func.now())
    last_seen_at = Column(DateTime(timezone=True), server_default=func.now())
    # Set when a device_id comes back with a different identity (reinstall),
    # so friends can be told "security code changed".
    identity_changed_at = Column(DateTime(timezone=True), nullable=True)
    # The linked-computer session (DeviceSession.sid) this install signed in
    # with, so signing that computer out from the phone takes its keys too.
    sid = Column(String, nullable=True, index=True)

    __table_args__ = (UniqueConstraint("user_id", "device_id",
                                       name="_e2ee_user_device_uc"),)


class SealScopeKey(Base):
    """🔒 Our Space key (e2ee_scope.py): one row per (scope, epoch) wrapped
    for ONE device. The scope is the sorted member ids ("3,7"); the key itself
    never reaches the server — only copies wrapped to each device's identity
    and signed by the member device that wrapped them."""
    __tablename__ = "seal_scope_keys"

    id = Column(Integer, primary_key=True)
    scope = Column(String(400), nullable=False, index=True)
    epoch = Column(Integer, nullable=False)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"),
                     nullable=False, index=True)
    device_id = Column(String(64), nullable=False)
    wrapped = Column(Text, nullable=False)
    from_user = Column(Integer, nullable=False)
    from_device = Column(String(64), nullable=False)
    created_at = Column(DateTime(timezone=True), server_default=func.now())

    __table_args__ = (UniqueConstraint("scope", "epoch", "user_id", "device_id",
                                       name="_scope_key_device_uc"),)


class SealScope(Base):
    """Which epoch of a scope's key is current (the first device to create it
    wins; everyone else uses that one)."""
    __tablename__ = "seal_scopes"

    scope = Column(String(400), primary_key=True)
    epoch = Column(Integer, nullable=False, default=1)
    created_by = Column(Integer, nullable=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now())


class Invite(Base):
    """💌 A member's personal invitation to Aluta (invites.py): a short code
    their friend joins with — "Asha brought you here" for both of them."""
    __tablename__ = "invites"

    id = Column(Integer, primary_key=True)
    code = Column(String(24), unique=True, index=True, nullable=False)
    inviter_id = Column(Integer, nullable=False, index=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now())
    used_by = Column(Integer, nullable=True)
    used_at = Column(DateTime(timezone=True), nullable=True)


class WaitlistEntry(Base):
    """🕰️ Someone waiting to join Aluta without an inviter yet (invites.py)."""
    __tablename__ = "waitlist"

    id = Column(Integer, primary_key=True)
    contact = Column(String(160), unique=True, index=True, nullable=False)
    name = Column(String(80), nullable=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now())
    invited_at = Column(DateTime(timezone=True), nullable=True)


class SealScopeEpoch(Base):
    """🔒 Who a NAMED scope's key was made for (e2ee_scope.py): a big group
    chat ("g:<conversation id>") or a person's Stories ("s:<user id>") has
    one key per membership — this row is that epoch's member list, so the
    server knows when the members changed and the next key is due."""
    __tablename__ = "seal_scope_epochs"

    id = Column(Integer, primary_key=True)
    scope = Column(String(400), nullable=False, index=True)
    epoch = Column(Integer, nullable=False)
    members = Column(Text, nullable=False)  # sorted ids, comma-separated
    created_at = Column(DateTime(timezone=True), server_default=func.now())

    __table_args__ = (UniqueConstraint("scope", "epoch",
                                       name="_scope_epoch_uc"),)


class CloudBackup(Base):
    """🔒 A person's encrypted backup (e2ee_backup.py): locked on their phone
    with a key from their own recovery key — the server can't open it."""
    __tablename__ = "cloud_backups"

    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"),
                     primary_key=True)
    blob = Column(LargeBinary, nullable=False)
    size = Column(Integer, nullable=False, default=0)
    updated_at = Column(DateTime(timezone=True), server_default=func.now())
    # Which recovery key locked it: a scrambled mark the phone makes (it can't
    # be turned back into the key). Null: from an app before marks.
    kid = Column(String(16), nullable=True)


class BackupFile(Base):
    """🔒 One locked voice note / video / song / file of a person's memory
    backup, in the bucket (backup_media.py). [fid] is an id their phone made
    up; the server knows neither the file nor its name."""
    __tablename__ = "backup_files"
    __table_args__ = (UniqueConstraint("user_id", "fid", name="uq_backup_file"),)

    id = Column(Integer, primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"),
                     index=True, nullable=False)
    fid = Column(String(64), nullable=False)
    kind = Column(String(10), nullable=False)
    size = Column(BigInteger, nullable=False)
    obj = Column(String(80), nullable=False)      # its name in the bucket
    started_at = Column(DateTime(timezone=True), nullable=False)
    stored_at = Column(DateTime(timezone=True), nullable=True)  # null: on its way


class BucketOwner(Base):
    """One row: this database's own mark, also kept in the bucket — so a copy of
    the database (a test server, a laptop) never tidies the real one's files."""
    __tablename__ = "bucket_owner"

    id = Column(Integer, primary_key=True)
    token = Column(String(40), nullable=False)


class BucketTrash(Base):
    """Bucket objects to delete (the hourly sweep). Kept apart from people, so
    an account that's gone leaves no file behind."""
    __tablename__ = "bucket_trash"

    id = Column(Integer, primary_key=True)
    obj = Column(String(80), nullable=False)
    due_at = Column(DateTime(timezone=True), index=True, nullable=False)


class SealScopeGrant(Base):
    """🔒 A group's earlier messages handed to a member who joined later
    (the group lets new members read earlier messages): a member's device
    wrapped that older scope's keys for the newcomer's devices. Lets the
    newcomer read their own copies of that scope's keys — nothing more."""
    __tablename__ = "seal_scope_grants"

    id = Column(Integer, primary_key=True)
    scope = Column(String(400), nullable=False, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"),
                     nullable=False, index=True)
    conversation_id = Column(Integer, nullable=False)
    granted_by = Column(Integer, nullable=False)
    created_at = Column(DateTime(timezone=True), server_default=func.now())

    __table_args__ = (UniqueConstraint("scope", "user_id",
                                       name="_scope_grant_uc"),)


class E2eePreKey(Base):
    """One-time prekeys: each is handed out once, then deleted."""
    __tablename__ = "e2ee_prekeys"

    id = Column(Integer, primary_key=True)
    device_pk = Column(Integer, ForeignKey("e2ee_devices.id",
                                           ondelete="CASCADE"),
                       index=True, nullable=False)
    key_id = Column(Integer, nullable=False)
    pub = Column(String, nullable=False)

    __table_args__ = (UniqueConstraint("device_pk", "key_id",
                                       name="_e2ee_prekey_uc"),)


# ── Receipt times ────────────────────────────────────────────────────────────
# Every path that flips `delivered` / `is_read` on a loaded Message gets its
# time stamped here, so the book ticks can say "Delivered 6:09 · Opened 6:12"
# (bulk query.update() callers set the columns themselves).
from sqlalchemy import event as _sa_event  # noqa: E402


@_sa_event.listens_for(Message.delivered, "set")
def _stamp_delivered(target, value, oldvalue, initiator):
    if value and oldvalue is not True and target.delivered_at is None:
        target.delivered_at = datetime.now(timezone.utc)


@_sa_event.listens_for(Message.is_read, "set")
def _stamp_read(target, value, oldvalue, initiator):
    if value and oldvalue is not True:
        now = datetime.now(timezone.utc)
        if target.read_at is None:
            target.read_at = now
        if target.delivered_at is None:
            target.delivered_at = now
        if not target.delivered:
            target.delivered = True


class PochiWalletName(Base):
    """A wallet name a My Wallet Diary user added (a SACCOS, VICOBA, PayPal…) that
    other users can pick too. Public by design: only the name, its type and
    colour — never balances, numbers or who added it. `hidden` lets the
    owner take a bad name down from the admin side. Auto-created by
    create_all; no ALTER."""
    __tablename__ = "pochi_wallet_names"

    id = Column(Integer, primary_key=True, index=True)
    key = Column(String, unique=True, index=True, nullable=False)  # slug of the name
    name = Column(String, nullable=False)       # as the first user typed it
    kind = Column(String, nullable=False, default="other")  # bank|mobile|other
    color = Column(Integer, nullable=False)     # ARGB, from the first user
    users = Column(Integer, nullable=False, default=0)
    hidden = Column(Boolean, nullable=False, default=False)
    created_at = Column(DateTime(timezone=True), server_default=func.now(), nullable=False)


class PochiWalletNameUse(Base):
    """Who counts toward a name's `users`, kept only as a keyed hash so the
    table can't tell which person uses which bank. Auto-created by
    create_all; no ALTER."""
    __tablename__ = "pochi_wallet_name_uses"
    __table_args__ = (UniqueConstraint("key", "user_hash", name="uq_pochi_name_use"),)

    id = Column(Integer, primary_key=True)
    key = Column(String, index=True, nullable=False)
    user_hash = Column(String, nullable=False)
    created_at = Column(DateTime(timezone=True), server_default=func.now(), nullable=False)


class PhoneBinding(Base):
    """A phone number and the email it belongs to (phone_binding.py), kept as
    keyed hashes only. A number once used with one email can't go onto an
    account with another — unless it was left behind (changed away, cleared,
    or its account deleted) at least HOLD_DAYS ago, or the team released it.
    `user_id`: the account holding it now (null: left behind).
    Auto-created by create_all; no ALTER."""
    __tablename__ = "phone_bindings"

    id = Column(Integer, primary_key=True)
    phone_key = Column(String, unique=True, index=True, nullable=False)
    email_key = Column(String, index=True, nullable=False)
    user_id = Column(Integer, index=True, nullable=True)
    released_at = Column(DateTime(timezone=True), nullable=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now(), nullable=False)


class PhoneChange(Base):
    """When an account changed its number (at most a few a month)."""
    __tablename__ = "phone_changes"

    id = Column(Integer, primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), index=True, nullable=False)
    created_at = Column(DateTime(timezone=True), server_default=func.now(), nullable=False)


class PhoneClaim(Base):
    """"This is my number now": someone whose new SIM carries a number another
    account still holds asks the team to move it (phone_binding.py). The
    holder is told and can say it's still theirs. Kept 90 days after it's
    decided. status: open | disputed | approved | rejected."""
    __tablename__ = "phone_claims"

    id = Column(Integer, primary_key=True)
    phone = Column(String, nullable=False)
    email = Column(String, nullable=False)
    name = Column(String, nullable=True)
    note = Column(Text, nullable=True)
    holder_id = Column(Integer, index=True, nullable=True)
    status = Column(String(10), nullable=False, default="open")
    holder_note = Column(Text, nullable=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now(), nullable=False)
    decided_at = Column(DateTime(timezone=True), nullable=True)


class ActiveDay(Base):
    """A day an account opened the app (trust.py): how established it is.
    One row per account per day; older than 120 days are dropped."""
    __tablename__ = "active_days"
    __table_args__ = (UniqueConstraint("user_id", "day", name="uq_active_day"),)

    id = Column(Integer, primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), index=True, nullable=False)
    day = Column(Date, nullable=False)


class UserInstall(Base):
    """Which app installs an account was used from, as a keyed hash of a
    random id each install makes for itself (trust.py) — so accounts made on
    one phone count as one person when people agree on something."""
    __tablename__ = "user_installs"
    __table_args__ = (UniqueConstraint("user_id", "install_key", name="uq_user_install"),)

    id = Column(Integer, primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), index=True, nullable=False)
    install_key = Column(String, index=True, nullable=False)
    last_seen = Column(DateTime(timezone=True), server_default=func.now(), nullable=False)


class PochiCategoryName(Base):
    """A category name My Wallet Diary users added (spending or income), shared
    with everyone once THRESHOLD different people added the same name on their
    own (routers/pochi_categories.py). Only the names, icon and colour — never
    who added it or anyone's money. status: pending (too few yet) | held (agreed
    in a burst: the team looks first) | live | hidden (reported, or by the
    team) | banned (never shown, not counted).
    `reviewed`: the team kept it, so reports don't hide it again.
    Auto-created by create_all; no ALTER."""
    __tablename__ = "pochi_category_names"
    __table_args__ = (UniqueConstraint("side", "key", name="uq_pochi_cat_name"),)

    id = Column(Integer, primary_key=True, index=True)
    side = Column(String(3), nullable=False)          # out | in
    key = Column(String, index=True, nullable=False)  # slug of the Swahili name
    sw = Column(String, nullable=False)
    en = Column(String, nullable=False)
    icon = Column(String, nullable=False, default="other")
    color = Column(Integer, nullable=False)
    users = Column(Integer, nullable=False, default=0)
    reports = Column(Integer, nullable=False, default=0)
    status = Column(String(8), nullable=False, default="pending")
    reviewed = Column(Boolean, nullable=False, default=False)
    created_at = Column(DateTime(timezone=True), server_default=func.now(), nullable=False)
    live_at = Column(DateTime(timezone=True), nullable=True)


class PochiCategoryUse(Base):
    """Who counts toward a category name, kept only as a keyed hash."""
    __tablename__ = "pochi_category_uses"
    __table_args__ = (UniqueConstraint("cat_id", "user_hash", name="uq_pochi_cat_use"),)

    id = Column(Integer, primary_key=True)
    cat_id = Column(Integer, ForeignKey("pochi_category_names.id", ondelete="CASCADE"),
                    index=True, nullable=False)
    user_hash = Column(String, index=True, nullable=False)
    created_at = Column(DateTime(timezone=True), server_default=func.now(), nullable=False)


class PochiCategoryWord(Base):
    """A keyword people gave a shared category; offered with it once
    THRESHOLD people gave that same word. `banned` by the team: never."""
    __tablename__ = "pochi_category_words"
    __table_args__ = (UniqueConstraint("cat_id", "word", name="uq_pochi_cat_word"),)

    id = Column(Integer, primary_key=True)
    cat_id = Column(Integer, ForeignKey("pochi_category_names.id", ondelete="CASCADE"),
                    index=True, nullable=False)
    word = Column(String, nullable=False)
    users = Column(Integer, nullable=False, default=0)
    banned = Column(Boolean, nullable=False, default=False)


class PochiCategoryWordUse(Base):
    __tablename__ = "pochi_category_word_uses"
    __table_args__ = (UniqueConstraint("word_id", "user_hash", name="uq_pochi_cat_word_use"),)

    id = Column(Integer, primary_key=True)
    word_id = Column(Integer, ForeignKey("pochi_category_words.id", ondelete="CASCADE"),
                     index=True, nullable=False)
    user_hash = Column(String, nullable=False)
    created_at = Column(DateTime(timezone=True), server_default=func.now(), nullable=False)


class PochiCategoryUseKey(Base):
    """The person behind a use, as every hashed key known for them (account,
    number, install — trust.py): one person counts once however many
    accounts, numbers or installs."""
    __tablename__ = "pochi_category_use_keys"
    __table_args__ = (UniqueConstraint("cat_id", "key", name="uq_pochi_cat_use_key"),)

    id = Column(Integer, primary_key=True)
    cat_id = Column(Integer, ForeignKey("pochi_category_names.id", ondelete="CASCADE"),
                    index=True, nullable=False)
    key = Column(String, nullable=False)


class PochiCategoryWordKey(Base):
    __tablename__ = "pochi_category_word_keys"
    __table_args__ = (UniqueConstraint("word_id", "key", name="uq_pochi_cat_word_key"),)

    id = Column(Integer, primary_key=True)
    word_id = Column(Integer, ForeignKey("pochi_category_words.id", ondelete="CASCADE"),
                     index=True, nullable=False)
    key = Column(String, nullable=False)


class PochiCategoryReport(Base):
    """Someone reported a shared category name (offensive, personal)."""
    __tablename__ = "pochi_category_reports"
    __table_args__ = (UniqueConstraint("cat_id", "user_hash", name="uq_pochi_cat_report"),)

    id = Column(Integer, primary_key=True)
    cat_id = Column(Integer, ForeignKey("pochi_category_names.id", ondelete="CASCADE"),
                    index=True, nullable=False)
    user_hash = Column(String, nullable=False)
    created_at = Column(DateTime(timezone=True), server_default=func.now(), nullable=False)


class PochiBlockedWord(Base):
    """A word the team blocks in shared category names and keywords (on top
    of the built-in list in routers/pochi_categories.py)."""
    __tablename__ = "pochi_blocked_words"

    id = Column(Integer, primary_key=True)
    word = Column(String, unique=True, nullable=False)
    created_at = Column(DateTime(timezone=True), server_default=func.now(), nullable=False)


class WalletSyncEvent(Base):
    """One sealed change of an account's My Wallet Diary, for its other
    devices (routers/wallet_sync.py). The blob is AES-GCM sealed on the
    device with a key derived from the account's backup recovery key, which
    the server never has: it holds only the sealed bytes, which device sent
    them and when. Kept briefly (the newest ones), deleted with the account.
    Auto-created by create_all; no ALTER."""
    __tablename__ = "wallet_sync_events"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"),
                     index=True, nullable=False)
    device = Column(String(64), nullable=False)
    full = Column(Boolean, nullable=False, default=False)
    blob = Column(Text, nullable=False)          # base64 of the sealed bytes
    created_at = Column(DateTime(timezone=True), server_default=func.now(), nullable=False)


class WalletVaultKey(Base):
    """The key that locks an account's My Wallet Diary on a phone while
    that account is signed out (GET /pochi/vault-key). The locked money
    stays on the phone and never comes here; this key alone opens nothing.
    Deleted with the account. Auto-created by create_all; no ALTER."""
    __tablename__ = "wallet_vault_keys"

    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"),
                     primary_key=True)
    key = Column(String, nullable=False)        # base64, 32 random bytes
    created_at = Column(DateTime(timezone=True), server_default=func.now(), nullable=False)


# ── Our Wallet Diary (shared money record of a group or an Our Space bond) ──
# Kept apart from chat: entries never become messages. Amounts and notes
# travel sealed (the app seals the entry; the server stores the text it gets
# and can't read a sealed one). See our_wallet.py. Auto-created by
# create_all; no ALTER.

class OurWallet(Base):
    """One Our Wallet Diary: a group's (kind 'group', ref = conversation id)
    or an Our Space bond's (kind 'space', ref = the pair key 'lo:hi', so both
    partners' mirror Spaces share one wallet). A group's is off until an
    admin turns it on; a bond's is always on."""
    __tablename__ = "our_wallets"
    __table_args__ = (UniqueConstraint("kind", "ref", name="uq_our_wallet"),)

    id = Column(Integer, primary_key=True, index=True)
    kind = Column(String, nullable=False)          # group | space
    ref = Column(String, nullable=False, index=True)
    enabled = Column(Boolean, nullable=False, default=False)
    enabled_by = Column(Integer, nullable=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now(), nullable=False)
    updated_at = Column(DateTime(timezone=True), nullable=True)


class OurWalletMember(Base):
    """Who is in an Our Wallet Diary. 'in' members see it, post to it and
    are notified; 'out' (left or removed) see its menu item greyed out and
    must ask to rejoin. A group member with no row (joined the group after
    the wallet was turned on) is out too."""
    __tablename__ = "our_wallet_members"
    __table_args__ = (UniqueConstraint("wallet_id", "user_id", name="uq_our_wallet_member"),)

    id = Column(Integer, primary_key=True)
    wallet_id = Column(Integer, ForeignKey("our_wallets.id", ondelete="CASCADE"),
                       index=True, nullable=False)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"),
                     index=True, nullable=False)
    status = Column(String, nullable=False, default="in")   # in | out
    changed_by = Column(Integer, nullable=True)
    changed_at = Column(DateTime(timezone=True), server_default=func.now(), nullable=False)


class OurWalletEntry(Base):
    """One money entry. `payload` is what the app sent: sealed ("🔒s1.…")
    in a sealed group or bond. Never deleted — a mistake is fixed by a new
    entry that `corrects` it. An entry that puts a debt on another member
    names them (`tagged_user_id`) and waits for their ✓ (`confirm`)."""
    __tablename__ = "our_wallet_entries"

    id = Column(Integer, primary_key=True, index=True)
    wallet_id = Column(Integer, ForeignKey("our_wallets.id", ondelete="CASCADE"),
                       index=True, nullable=False)
    author_id = Column(Integer, ForeignKey("users.id", ondelete="SET NULL"), nullable=True)
    payload = Column(Text, nullable=False)
    sealed = Column(Boolean, nullable=False, default=False)
    corrects = Column(Integer, nullable=True)
    tagged_user_id = Column(Integer, nullable=True)
    confirm = Column(String, nullable=False, default="none")  # none | waiting | ok | no
    confirm_at = Column(DateTime(timezone=True), nullable=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now(), nullable=False)


class OurWalletJoinRequest(Base):
    """A request to (re)join a group's Our Wallet Diary. Accepted only when
    EVERY member who is in says yes; any no declines it; unanswered after
    14 days it expires (never auto-approved). Who decides is whoever is in
    at the time (our_wallet.tally); `voters` only records who was in when
    it was made."""
    __tablename__ = "our_wallet_join_requests"

    id = Column(Integer, primary_key=True, index=True)
    wallet_id = Column(Integer, ForeignKey("our_wallets.id", ondelete="CASCADE"),
                       index=True, nullable=False)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False)
    state = Column(String, nullable=False, default="open")  # open|accepted|declined|expired|withdrawn
    voters = Column(Text, nullable=False, default="[]")     # JSON [user ids]
    votes = Column(Text, nullable=False, default="{}")      # JSON {"uid": true|false}
    created_at = Column(DateTime(timezone=True), server_default=func.now(), nullable=False)
    expires_at = Column(DateTime(timezone=True), nullable=False)
    decided_at = Column(DateTime(timezone=True), nullable=True)
    # When the requester and the members were told how it ended (accepted,
    # declined, expired). Null on a decided request = still to announce.
    told_at = Column(DateTime(timezone=True), nullable=True)


class WalletFormatVote(Base):
    """One person's lesson about a Wallet Diary format (routers/
    wallet_formats.py): the format's shape — words and tags, never values —
    and which tag was the amount, fee, balance… One per person per format;
    forgotten after 30 days. Auto-created by create_all; no ALTER."""
    __tablename__ = "wallet_format_votes"
    __table_args__ = (UniqueConstraint("fp", "user_id", name="uq_wallet_format_vote"),)

    id = Column(Integer, primary_key=True, index=True)
    fp = Column(String, index=True, nullable=False)
    user_id = Column(Integer, index=True, nullable=False)
    shape = Column(Text, nullable=False)
    roles = Column(Text, nullable=False)          # JSON {"amount": 1, ...}
    kind = Column(String, nullable=False)
    provider = Column(String, nullable=True)
    source = Column(String, nullable=False, default="sms")
    currency = Column(String, nullable=False, default="TZS")
    variant = Column(String, nullable=False)      # what agreeing is compared on
    created_at = Column(DateTime(timezone=True), server_default=func.now(),
                        nullable=False, index=True)


class WalletFormat(Base):
    """A Wallet Diary format everyone's app reads: 5 people taught the same
    lesson within 30 days and no one a different one (or the team promoted
    it). Revoked ones are left out of the pack. Auto-created by create_all."""
    __tablename__ = "wallet_formats"

    id = Column(Integer, primary_key=True, index=True)
    fp = Column(String, unique=True, index=True, nullable=False)
    shape = Column(Text, nullable=True)
    roles = Column(Text, nullable=True)
    kind = Column(String, nullable=True)
    provider = Column(String, nullable=True)
    source = Column(String, nullable=True)
    currency = Column(String, nullable=True)
    status = Column(String, nullable=False, default="learned")  # learned | revoked
    updated_at = Column(DateTime(timezone=True), server_default=func.now(), nullable=True)
