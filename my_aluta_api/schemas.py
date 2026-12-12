from pydantic import BaseModel, EmailStr, ConfigDict, Field
from datetime import datetime
from typing import Optional, List

# What a message's text may hold, plain or sealed — the size of one sealed
# 1:1 copy (e2ee_msgs.MAX_ENVELOPE): far above anything typed or pasted.
MAX_MESSAGE_TEXT = 96 * 1024

# ---------------------- USER SCHEMAS ----------------------

class UserCreate(BaseModel):
    username: str
    email: EmailStr
    password: str
    phone: Optional[str] = None


class UserLogin(BaseModel):
    email: EmailStr
    password: str


class UserUpdate(BaseModel):
    # Email is intentionally immutable and not accepted here.
    username: Optional[str] = None
    phone: Optional[str] = None
    avatar_url: Optional[str] = None
    current_password: Optional[str] = None
    new_password: Optional[str] = None


class UserOut(BaseModel):
    id: int
    username: str
    email: EmailStr
    is_online: Optional[bool] = False
    phone: Optional[str] = None
    avatar_url: Optional[str] = None
    must_change_password: Optional[bool] = False

    model_config = ConfigDict(from_attributes=True)


class PublicUser(BaseModel):
    """Another person as shown to OTHERS (message senders, chat peers): never
    their email, account flags or online state — presence is for mutual
    friends only and comes from the friends list / status check."""
    id: int
    username: str
    phone: Optional[str] = None
    avatar_url: Optional[str] = None

    model_config = ConfigDict(from_attributes=True)


class UserStatus(BaseModel):
    user_id: int
    is_online: bool


class FriendAdd(BaseModel):
    # Add a friend by their user id (resolved first via /users/lookup). Adding is
    # instant and mutual — both parties can then chat.
    user_id: int


# ---------------------- MESSAGE SCHEMAS ----------------------

class MessageCreate(BaseModel):
    receiver_id: int
    content: Optional[str] = Field("", max_length=MAX_MESSAGE_TEXT)
    # Attachment fields — omitted for plain text messages.
    message_type: Optional[str] = "text"   # text | image | file | audio
    media_url: Optional[str] = None
    media_name: Optional[str] = None
    media_mime: Optional[str] = None
    media_size: Optional[int] = None
    media_duration: Optional[int] = None
    # Secret hearts: optional mood + timed unsealing (hearts.py).
    heart_mood: Optional[str] = None
    unlock_at: Optional[datetime] = None
    heart_save: Optional[bool] = None   # let the receiver save its media
    # Song bed / lullaby (message_meta.py): {"bed": {...}}.
    meta: Optional[str] = None
    # End-to-end encrypted text (e2ee_msgs.py): content "" + sealed copies.
    e2ee: Optional[int] = None
    envelopes: Optional[str] = None


class MessageEdit(BaseModel):
    content: Optional[str] = Field("", max_length=MAX_MESSAGE_TEXT)
    envelopes: Optional[str] = None     # an encrypted message's new copies


class Message(BaseModel):
    id: int
    sender_id: int
    receiver_id: Optional[int] = None
    conversation_id: Optional[int] = None
    content: Optional[str] = ""
    timestamp: datetime
    is_read: bool
    delivered: bool
    message_type: Optional[str] = "text"
    media_url: Optional[str] = None
    media_name: Optional[str] = None
    media_mime: Optional[str] = None
    media_size: Optional[int] = None
    media_duration: Optional[int] = None
    reactions: Optional[str] = None
    edited: Optional[bool] = False
    is_deleted: Optional[bool] = False
    purged: Optional[bool] = False
    pinned_until: Optional[datetime] = None
    heart_mood: Optional[str] = None
    unlock_at: Optional[datetime] = None
    opened_at: Optional[datetime] = None
    heart_opens: Optional[str] = None   # JSON {uid: iso} — who opened it
    heart_for: Optional[int] = None     # group heart meant for one member
    heart_locked: Optional[bool] = None # True: this copy was withheld from you
    heart_save: Optional[bool] = False  # sender allows saving its media
    poll: Optional[str] = None          # JSON poll state (polls.py)
    meta: Optional[str] = None          # JSON extras (message_meta.py)
    e2ee: Optional[int] = None          # sealed text (e2ee_msgs.py)
    e2ee_rev: Optional[int] = None
    envelopes: Optional[str] = None

    model_config = ConfigDict(from_attributes=True)


class MessageWithSender(BaseModel):
    id: int
    sender_id: int
    # The sender as others see them (no email) — this goes to every reader,
    # including group members who aren't their friends.
    sender: PublicUser
    receiver_id: Optional[int] = None
    conversation_id: Optional[int] = None
    content: Optional[str] = ""
    timestamp: datetime
    is_read: bool
    delivered: bool
    message_type: Optional[str] = "text"
    media_url: Optional[str] = None
    media_name: Optional[str] = None
    media_mime: Optional[str] = None
    media_size: Optional[int] = None
    media_duration: Optional[int] = None
    reactions: Optional[str] = None
    edited: Optional[bool] = False
    is_deleted: Optional[bool] = False
    purged: Optional[bool] = False
    pinned_until: Optional[datetime] = None
    heart_mood: Optional[str] = None
    unlock_at: Optional[datetime] = None
    opened_at: Optional[datetime] = None
    heart_opens: Optional[str] = None   # JSON {uid: iso} — who opened it
    heart_for: Optional[int] = None     # group heart meant for one member
    heart_locked: Optional[bool] = None # True: this copy was withheld from you
    heart_save: Optional[bool] = False  # sender allows saving its media
    poll: Optional[str] = None          # JSON poll state (polls.py)
    meta: Optional[str] = None          # JSON extras (message_meta.py)
    e2ee: Optional[int] = None          # sealed text (e2ee_msgs.py)
    e2ee_rev: Optional[int] = None
    envelopes: Optional[str] = None

    model_config = ConfigDict(from_attributes=True)

class FriendWithUnread(BaseModel):
    id: int
    username: str
    is_online: bool
    last_timestamp: Optional[str] = None
    last_message: Optional[str] = None
    # The last message's id: an encrypted one previews from the device's own
    # unlocked copy (the server only says "🔒 Message").
    last_message_id: Optional[int] = None
    # 🔒 The last message's sealed copies for MY devices (JSON), so the list
    # can show its words at once instead of "🔒 Message" until the chat loads.
    last_sealed: Optional[str] = None
    unread_count: int
    last_sender_id: Optional[int] = None             # ✅ Add this
    last_message_delivered: Optional[bool] = None    # ✅ Add this
    last_message_read: Optional[bool] = None         # ✅ Add this
    phone: Optional[str] = None                      # for direct call
    avatar_url: Optional[str] = None                 # profile picture
    # Their last Listen Together network check (good/fair/weak), when online.
    net_grade: Optional[str] = None
    # When they were last active (ISO) — the chat header's "Last seen" can
    # show the right time the moment a DM opens, not the last message's time.
    last_seen: Optional[str] = None
    # One-sided vs mutual: I added them / they added me. Both → friends
    # (statuses, presence…); one side only → we can just message.
    added_by_me: bool = True
    added_me: bool = True

    model_config = ConfigDict(from_attributes=True)  # For Pydantic v2

class FriendLastSeen(BaseModel):
    id: int
    username: str
    last_seen: Optional[datetime]

    model_config = ConfigDict(from_attributes=True)


# ---------------------- CONVERSATION (DM + GROUP) SCHEMAS ----------------------

class GroupCreate(BaseModel):
    title: str
    member_ids: list[int] = []
    avatar_url: Optional[str] = None


class GroupMessageCreate(BaseModel):
    # Like MessageCreate but WITHOUT receiver_id — the conversation determines
    # the recipients (its members).
    content: Optional[str] = Field("", max_length=MAX_MESSAGE_TEXT)
    message_type: Optional[str] = "text"
    media_url: Optional[str] = None
    media_name: Optional[str] = None
    media_mime: Optional[str] = None
    media_size: Optional[int] = None
    media_duration: Optional[int] = None
    # @-mentions: the tagged members' user ids (resolved client-side from the
    # "@" picker). mention_all means the whole group was tagged ("@all").
    mentions: Optional[List[int]] = None
    mention_all: Optional[bool] = False
    # Secret hearts: optional mood + timed unsealing (hearts.py).
    heart_mood: Optional[str] = None
    unlock_at: Optional[datetime] = None
    heart_save: Optional[bool] = None   # let the receiver save its media
    # Group hearts: the ONE member who may open it (None = whole group).
    heart_for: Optional[int] = None
    # Polls (message_type 'poll'): JSON {"q", "options": [..], "multi"}.
    poll: Optional[str] = None
    # Song bed / lullaby (message_meta.py): {"bed": {...}}.
    meta: Optional[str] = None


class AddMembers(BaseModel):
    user_ids: list[int]


class RenameGroup(BaseModel):
    # Group settings update — any subset. (Kept the name for compatibility.)
    title: Optional[str] = None
    avatar_url: Optional[str] = None
    # 🔒 The attachment behind a sealed photo address (members may fetch it).
    avatar_asset: Optional[str] = None
    admins_only: Optional[bool] = None
    share_history: Optional[bool] = None


class RoleUpdate(BaseModel):
    role: str  # "admin" | "member"


class PollVote(BaseModel):
    # Option indexes; [] retracts my vote.
    options: List[int] = []


class PollCountdown(BaseModel):
    # Minutes from now until voting closes (1–60).
    minutes: int = 2


class ReadUpTo(BaseModel):
    # Mark read up to a message id; omit to mark the whole conversation read.
    message_id: Optional[int] = None


class ConversationMemberOut(BaseModel):
    user_id: int
    username: str
    avatar_url: Optional[str] = None
    phone: Optional[str] = None
    is_online: Optional[bool] = False
    # Listen-Together readiness (good/fair/weak) — only for my mutual
    # friends who are online, exactly like the friend list.
    net_grade: Optional[str] = None
    role: str = "member"
    # Book ticks in groups: how far this member has received / read.
    delivered_up_to: Optional[int] = None
    read_up_to: Optional[int] = None

    model_config = ConfigDict(from_attributes=True)


class ConversationOut(BaseModel):
    id: int
    is_group: bool
    title: Optional[str] = None       # group name; for DMs the client shows the other user
    avatar_url: Optional[str] = None
    created_by: Optional[int] = None
    updated_at: Optional[datetime] = None
    # When the group began — its anniversary shows in the chat bar.
    created_at: Optional[datetime] = None
    members: list[ConversationMemberOut] = []
    # Convenience fields the chat list needs.
    other_user: Optional[PublicUser] = None   # for DMs: the OTHER member (not me)
    last_message: Optional[str] = None
    last_message_id: Optional[int] = None
    last_sealed: Optional[str] = None   # see FriendWithUnread.last_sealed
    last_timestamp: Optional[datetime] = None
    last_sender_id: Optional[int] = None
    unread_count: int = 0
    my_role: Optional[str] = None
    admins_only: bool = False
    share_history: bool = False

    model_config = ConfigDict(from_attributes=True)


class SeenByEntry(BaseModel):
    user_id: int
    username: str
    avatar_url: Optional[str] = None
    read_at: Optional[datetime] = None


class MessageInfoMember(BaseModel):
    user_id: int
    username: str
    avatar_url: Optional[str] = None
    phone: Optional[str] = None
    # When they read (read list) or received (delivered list) the message.
    timestamp: Optional[datetime] = None
    # 1:1 read entries: when it reached them, for "Delivered · Opened".
    delivered_at: Optional[datetime] = None


class MessageInfoOut(BaseModel):
    # WhatsApp-style "Message info": every OTHER group member bucketed into
    # exactly one of the three states for this message.
    read: list[MessageInfoMember] = []
    delivered: list[MessageInfoMember] = []
    sent: list[MessageInfoMember] = []
    # Secret hearts only: members who OPENED it (null for other messages).
    opened: Optional[list[MessageInfoMember]] = None


# ---------------------- CONTACTS SYNC ----------------------

class ContactsSync(BaseModel):
    # Phone numbers read from the device address book (any format — the server
    # normalises them before matching against registered users' phone numbers).
    phones: list[str] = []


class ContactNamesUpload(BaseModel):
    # Number-key → saved contact name, uploaded by the phone so the desktop app
    # can personalise friends' names. Keys are already normalised on the client.
    names: dict[str, str] = {}


class ContactNamesOut(BaseModel):
    names: dict[str, str] = {}


class TrackOverridesUpload(BaseModel):
    # Track path → edited details ({t,a,al,g,y}), backed up so the user's song
    # title/artist edits survive a reinstall or new device on the same account.
    # Values are opaque to the server (stored verbatim as JSON).
    overrides: dict[str, dict] = {}


class TrackOverridesOut(BaseModel):
    overrides: dict[str, dict] = {}


# ---------------------- PUSH / DEVICE SCHEMAS ----------------------

class DeviceTokenIn(BaseModel):
    token: str
    platform: Optional[str] = None  # "android" | "ios" | "web"
    seal_device: Optional[str] = None  # its end-to-end device id (if any)


# ---------------------- STORIES SCHEMAS ----------------------

class StoryCreate(BaseModel):
    # "photo" | "video" | "music" | "text"
    kind: str = "photo"
    # For photo/video: the asset id returned by /upload/media (the trailing
    # segment of its "/attachments/<id>" url). Null/omitted for music/text.
    media_asset_id: Optional[str] = None
    media_mime: Optional[str] = None
    caption: Optional[str] = None
    music_title: Optional[str] = None
    music_artist: Optional[str] = None
    music_art_url: Optional[str] = None
    # Text-only story: background colour hex ("#RRGGBB" / "#AARRGGBB").
    background: Optional[str] = None
    # Video story: a tiny JPEG preview as a data URI (stories list).
    thumb: Optional[str] = None
    # A song moment under a photo / text status (an uploaded clip).
    song_asset_id: Optional[str] = None
    song_title: Optional[str] = None
    song_start_ms: Optional[int] = None
    # Duo status: my bonded partner, posting it with me.
    co_author_id: Optional[int] = None
    # 🔒 A sealed status: its media's / song's key, sealed ("🔒s1.s:<me>.…").
    media_url_key: Optional[str] = None
    song_url_key: Optional[str] = None
    # 🔒 A duo, for its co-author's audience: the same caption and media
    # key sealed with THEIR Stories key ("🔒s1.s:<co>.…") — the poster holds
    # it as one of their viewers.
    caption_co: Optional[str] = None
    media_url_key_co: Optional[str] = None


class StoryOut(BaseModel):
    id: str
    author_id: int
    kind: str
    # Friend-scoped media URL (/stories/media/<asset_id>) for photo/video; null
    # for music stories.
    media_url: Optional[str] = None
    media_mime: Optional[str] = None
    caption: Optional[str] = None
    music_title: Optional[str] = None
    music_artist: Optional[str] = None
    music_art_url: Optional[str] = None
    background: Optional[str] = None
    thumb: Optional[str] = None
    song_url: Optional[str] = None
    song_title: Optional[str] = None
    song_start_ms: Optional[int] = None
    co_author_id: Optional[int] = None
    # 🔒 Keys of a sealed status's media / song (the app puts them back on
    # media_url / song_url once it opens them).
    media_url_key: Optional[str] = None
    song_url_key: Optional[str] = None
    created_at: datetime
    expires_at: datetime
    # Has the requesting user already viewed this story?
    viewed: bool = False
    # How many people viewed it (only populated for the author's own stories).
    view_count: int = 0


class StoryGroupOut(BaseModel):
    # One author's active stories, newest last (viewer plays oldest→newest).
    author_id: int
    username: str
    avatar_url: Optional[str] = None
    phone: Optional[str] = None
    is_me: bool = False
    # True if the requester hasn't seen every story in this group yet.
    has_unseen: bool = False
    stories: list[StoryOut] = []


class StoryFeedOut(BaseModel):
    groups: list[StoryGroupOut] = []


class StoryViewerOut(BaseModel):
    user_id: int
    username: str
    avatar_url: Optional[str] = None
    phone: Optional[str] = None
    viewed_at: Optional[datetime] = None
    # Their quick reaction to this story, if any (❤️ 😂 🔥 …).
    reaction: Optional[str] = None


class StoryReactIn(BaseModel):
    emoji: str


# ---------------------- LEGAL CONSENT SCHEMAS ----------------------

class PolicyAccept(BaseModel):
    # The version the client is acknowledging. The server records its own
    # CURRENT_POLICY_VERSION regardless, so a stale or forged value can never
    # skip a newer prompt — this is advisory only.
    version: Optional[int] = None


class PolicyStatusOut(BaseModel):
    current_version: int
    accepted_version: int
    needs_acceptance: bool
    is_update: bool           # true when re-consent (already accepted an older one)
    effective_date: str
    privacy_url: str
    terms_url: str
    summary: str = ""


# ---------------------- "OUR SPACE" SCHEMAS ----------------------

class SpaceCreate(BaseModel):
    # The friend(s) to pin with — each must already be a mutual friend. A pair
    # is the common case; a small circle is allowed.
    member_ids: List[int]
    name: Optional[str] = None      # unset → derived from members client-side
    theme: Optional[str] = None     # preset key (e.g. 'coral')


class SpaceUpdate(BaseModel):
    name: Optional[str] = None
    theme: Optional[str] = None
    is_primary: Optional[bool] = None
    # Set the Space background to a preset wallpaper ("/wallpapers/<id>") or
    # clear it back to the default motif (""). Uploaded photo backgrounds still
    # go through POST /{id}/background; this field only accepts presets or a
    # clear, so a client can't point a Space at an arbitrary attachment URL.
    background_url: Optional[str] = None
    # Without a photo: "motif" (or "") for the romantic pattern a Space starts
    # with, "default" for the chat's music doodle, "watermark" for the Aluta
    # mark. Older apps don't send it (and ignore it in replies:
    # they show the motif).
    background_style: Optional[str] = None


class BondRequestCreate(BaseModel):
    # The friend to invite into an Our Space; a mutual friend, 1:1.
    member_id: int
    name: Optional[str] = None


class MomentCreate(BaseModel):
    kind: str                       # dedication | voice | photo | song | note
    ref: Optional[str] = None       # media URL / track JSON / text — kind decides
    # 🔒 The sealed address-with-key of a sealed photo / voice / song.
    ref_key: Optional[str] = None
    caption: Optional[str] = None
