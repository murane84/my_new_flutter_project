from fastapi import APIRouter, BackgroundTasks, Depends, Header, HTTPException, Query, Request, status
from sqlalchemy import func
from sqlalchemy.orm import Session
from fastapi.security import OAuth2PasswordBearer
from passlib.context import CryptContext
from jose import JWTError, jwt
import pyotp
import secrets
import hmac
import hashlib
from datetime import datetime, timedelta, timezone
from typing import Optional
from pydantic import BaseModel, EmailStr
from models import User, PasswordResetCode, LoginLink, DeviceSession
from database import get_db
from mailer import send_password_reset_code
import tries
from config import SECRET_KEY, ALGORITHM, ACCESS_TOKEN_EXPIRE_MINUTES, INACTIVITY_TIMEOUT_MINUTES

router = APIRouter()
oauth2_scheme = OAuth2PasswordBearer(tokenUrl="/auth/login")
# Same scheme but non-fatal when the header is absent — used by the flexible
# media auth, which falls back to a `?token=` query param.
oauth2_scheme_optional = OAuth2PasswordBearer(
    tokenUrl="/auth/login", auto_error=False)
pwd_context = CryptContext(schemes=["bcrypt"], deprecated="auto")

# Label shown for the account inside the authenticator app (e.g. "Aluta").
TOTP_ISSUER = "Ozily"

def _digits_only(code: str | None) -> str:
    """Strip spaces/dashes users often paste, keep just the digits."""
    return "".join(ch for ch in (code or "") if ch.isdigit())

# Email-code recovery tuning.
RESET_CODE_TTL_MINUTES = 15
RESET_CODE_MAX_ATTEMPTS = 5

# How often a secret may be guessed (tries.py): (tries, seconds).
# Sign-in: 5 wrong passwords per account from one address; and 50 an hour per
# account from everywhere, so a guesser can't just switch addresses. (Not
# lower: anyone could then keep the real owner out by typing wrong ones.)
LOGIN_TRIES = (5, 600)
LOGIN_TRIES_ALL = (50, 3600)
# Reset codes: 5 in 10 minutes and 20 a day per account.
RESET_TRIES = ((5, 600), (20, 86400))
# Reset emails per account: each new one brings 5 fresh guesses.
RESET_MAILS = ((3, 900), (10, 86400))

def _hash_code(code: str) -> str:
    """HMAC-SHA256 the reset code with the app secret so the DB never holds the
    plaintext (and a leaked DB can't be reversed to a code)."""
    return hmac.new(
        SECRET_KEY.encode(), _digits_only(code).encode(), hashlib.sha256
    ).hexdigest()

# ------------------------------
# Pydantic Schemas
# ------------------------------

class UserCreate(BaseModel):
    username: str
    email: EmailStr
    password: str
    # Phone is now MANDATORY (like email) and expected in E.164 form
    # (+<country code><number>), so contacts can be matched across countries.
    phone: str
    invite: Optional[str] = None   # a friend's invite code (invites.py)

class UserLogin(BaseModel):
    email: EmailStr
    password: str
    # Optional device-trust token from a prior two-step sign-in (skips 2FA).
    trust_token: str | None = None

class TokenResponse(BaseModel):
    access_token: str
    refresh_token: str
    token_type: str = "bearer"
    email: EmailStr
    username: str
    last_login: datetime

# --- Two-factor / password-recovery (TOTP) ---

class TwoFASetupResponse(BaseModel):
    secret: str          # base32 shared secret (also encoded in the QR)
    otpauth_uri: str     # otpauth://... — render as a QR for Google Authenticator

class TwoFAStatus(BaseModel):
    enabled: bool

class TwoFAVerify(BaseModel):
    code: str

class TwoFADisable(BaseModel):
    # Disabling requires proof of ownership: EITHER a current authenticator
    # code OR the account password.
    code: str | None = None
    password: str | None = None

class PasswordReset(BaseModel):
    # Reset a forgotten password by proving a current authenticator code.
    email: EmailStr
    code: str
    new_password: str

# --- Email-code password recovery ---

class EmailOnly(BaseModel):
    email: EmailStr

class EmailCodeReset(BaseModel):
    email: EmailStr
    code: str
    new_password: str

# ------------------------------
# Helper Functions
# ------------------------------

# ------------------------------
# Password Hashing
# ------------------------------

def get_password_hash(password: str) -> str:
    """
    Hashes a password using bcrypt (Passlib) while respecting the 72-byte limit.
    """
    # Encode -> truncate 72 bytes -> decode back to string safely
    truncated = password.encode("utf-8")[:72].decode("utf-8", "ignore")
    return pwd_context.hash(truncated)

def verify_password(plain_password: str, hashed_password: str) -> bool:
    """
    Verifies a password against a hashed value, truncating if needed.
    """
    truncated = plain_password.encode("utf-8")[:72].decode("utf-8", "ignore")
    return pwd_context.verify(truncated, hashed_password)

def create_token(data: dict, expires_delta: timedelta) -> str:
    to_encode = data.copy()
    now = datetime.now(timezone.utc)
    expire = now + expires_delta
    # iat: lets an admin "sign out everywhere" (tokens issued before it die).
    to_encode.update({"exp": expire, "iat": int(now.timestamp())})
    return jwt.encode(to_encode, SECRET_KEY, algorithm=ALGORITHM)

def create_tokens(email: str, sid: str | None = None):
    # `sid` ties a token to a revocable DeviceSession (QR-linked devices); phone
    # password logins omit it and use the user's stored refresh_token instead.
    claims = {"sub": email}
    if sid:
        claims["sid"] = sid
    # `typ`: a short-lived access token can't be traded in for new ones
    # (see /refresh) — one that leaks is over in minutes, not forever.
    access_token = create_token(
        {**claims, "typ": "access"},
        timedelta(minutes=ACCESS_TOKEN_EXPIRE_MINUTES)
    )
    refresh_token = create_token(
        {**claims, "typ": "refresh"},
        # Long-lived so a user who leaves the app idle/backgrounded for weeks is
        # never forced to re-enter credentials — the app silently refreshes.
        timedelta(days=365)
    )
    return access_token, refresh_token

def update_last_seen(user_id: int, db: Session):
    user = db.query(User).filter(User.id == user_id).first()
    if user:
        user.last_seen = datetime.now(timezone.utc)
        user.is_online = True  # ← ensure online when activity is detected
        db.commit()

def get_user_by_email(db: Session, email: str) -> User:
    user = db.query(User).filter(User.email == email).first()
    if user is not None or not email:
        return user
    # "Juma@x.co" and "juma@x.co" are one address. (Two older accounts that
    # differ only so: each keeps its own exact spelling.)
    same = db.query(User).filter(
        func.lower(User.email) == email.lower()).limit(2).all()
    return same[0] if len(same) == 1 else None


def email_taken(db: Session, email: str) -> bool:
    return db.query(User.id).filter(
        func.lower(User.email) == (email or "").lower()).first() is not None


# The least the server accepts, as for a reset (the app asks for more).
MIN_PASSWORD = 6


def check_new_password(pw: str | None) -> None:
    if len(pw or "") < MIN_PASSWORD:
        raise HTTPException(
            status_code=400,
            detail=f"Password must be at least {MIN_PASSWORD} characters.")

def check_inactivity(last_seen: datetime) -> bool:
    # Ensure last_seen is timezone-aware
    if last_seen.tzinfo is None or last_seen.tzinfo.utcoffset(last_seen) is None:
        last_seen = last_seen.replace(tzinfo=timezone.utc)

    inactivity_period = datetime.now(timezone.utc) - last_seen
    return inactivity_period.total_seconds() > 600  # 10 minutes

def set_user_status_based_on_inactivity(user: User, db: Session):
    """Updates the user's is_online status based on inactivity."""
    if check_inactivity(user.last_seen):
        user.is_online = False  # Set to offline if inactivity exceeds timeout
        user.last_seen = datetime.now(timezone.utc)  # ✅ Update last_seen
    else:
        user.is_online = True  # Set to online if still within inactivity window
    db.commit()

# ------------------------------
# Token Dependencies
# ------------------------------

def _resolve_user_from_token(token: str, db: Session) -> User:
    """Shared token → User resolution (decode, load, session-revocation check,
    activity bump). Used by both the header-only and flexible dependencies."""
    credentials_exception = HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Invalid credentials",
        headers={"WWW-Authenticate": "Bearer"},
    )

    try:
        payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
    except JWTError:
        raise credentials_exception

    email = payload.get("sub")
    if not isinstance(email, str):
        raise credentials_exception

    user = get_user_by_email(db, email)
    if not user:
        raise credentials_exception

    # Paused / being deleted / signed out everywhere by an admin.
    import account_control
    why = account_control.check(user.id, payload.get("iat"))
    if why:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED,
                            detail=why, headers={"WWW-Authenticate": "Bearer"})

    # QR-linked devices carry a session id. If it's been revoked (or deleted)
    # from the user's phone, the token is dead immediately — every request checks.
    sid = payload.get("sid")
    if sid:
        sess = (
            db.query(DeviceSession).filter(DeviceSession.sid == sid).first()
        )
        if not sess or sess.revoked:
            raise credentials_exception
        sess.last_seen_at = datetime.now(timezone.utc)
        db.commit()

    # A valid token means a valid session. This is a chat app, not a bank —
    # users stay signed in like WhatsApp and are never logged out for being
    # idle. Every authenticated request counts as activity, keeping the user
    # online and reachable in the background so messages still deliver.
    update_last_seen(user.id, db)

    return user


def get_current_user(
    db: Session = Depends(get_db),
    token: str = Depends(oauth2_scheme),
) -> User:
    return _resolve_user_from_token(token, db)


def get_current_user_flexible(
    db: Session = Depends(get_db),
    header_token: Optional[str] = Depends(oauth2_scheme_optional),
    token: Optional[str] = Query(default=None),
) -> User:
    """Like get_current_user but ALSO accepts the JWT as a `?token=` query
    param. A browser can't attach an Authorization header to an <img>/media
    load, so the web client puts the token in the media URL instead. The header
    wins when both are present."""
    tok = header_token or token
    if not tok:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid credentials",
            headers={"WWW-Authenticate": "Bearer"},
        )
    return _resolve_user_from_token(tok, db)


def get_active_user(current_user: User = Depends(get_current_user)):
    if not current_user.is_online:
        raise HTTPException(status_code=403, detail="User is not active")
    return current_user

# ------------------------------
# Routes
# ------------------------------

@router.post("/register/")
def register_user(user: UserCreate, db: Session = Depends(get_db)):
    if email_taken(db, user.email):
        raise HTTPException(status_code=400, detail="Email already registered")
    check_new_password(user.password)
    name = (user.username or "").strip()
    if not name or len(name) > 60:
        raise HTTPException(status_code=400,
                            detail="Enter a username (up to 60 characters).")
    if db.query(User.id).filter(User.username == name).first():
        raise HTTPException(status_code=400, detail="Username already taken")

    # Phone is mandatory and must be a valid E.164 number (+<cc><number>,
    # 8–15 digits) so it can be matched against contacts across countries.
    phone = (user.phone or "").strip()
    import re as _re
    if not _re.fullmatch(r"\+\d{8,15}", phone):
        raise HTTPException(
            status_code=400,
            detail="Enter a valid phone number with country code (e.g. +255…).",
        )
    # Block a second account on the same number (numbers are the discovery
    # key) — and a number once used with another email (phone_binding.py).
    import phone_binding
    phone_binding.check_free(db, phone, user.email)

    # 💌 Joined with a friend's invitation (invites.py). While Aluta opens
    # in waves (ALUTA_INVITE_ONLY), an invitation is the way in.
    import invites
    invite = invites.find_open_invite(db, user.invite)
    if invite is None and invites.invite_only():
        raise HTTPException(
            status_code=403,
            detail="Ozily is opening in waves — join with a friend's invite, "
                   "or join the waiting list at aluta.ozilane.com")

    hashed_password = get_password_hash(user.password)
    new_user = User(
        username=name,
        email=user.email,
        hashed_password=hashed_password,
        phone=phone,
        is_online=False
    )
    db.add(new_user)
    db.flush()
    phone_binding.bind(db, new_user, phone)
    db.commit()
    db.refresh(new_user)
    if invite is not None:
        invites.use_invite(db, invite, new_user)
        db.commit()
    # Off the waiting list once they've joined (as the Privacy Policy says).
    invites.leave_waitlist(db, new_user.email, phone)
    # Their member number: the next in the order of joining.
    try:
        invites.number_members(db)
    except Exception:  # noqa: BLE001
        db.rollback()

    return {
        "message": "User registered successfully",
        "user_id": new_user.id,
        "email": new_user.email
    }

@router.post("/login")
def login_user(user: UserLogin, request: Request, db: Session = Depends(get_db)):
    mail = user.email.lower()
    here, everywhere = f"login:{mail}:{tries.client_ip(request)}", f"login:{mail}"
    if not tries.take(here, LOGIN_TRIES) or not tries.take(everywhere, LOGIN_TRIES_ALL):
        raise tries.too_many()
    db_user = get_user_by_email(db, user.email)
    if not db_user or not verify_password(user.password, db_user.hashed_password):
        raise HTTPException(status_code=401, detail="Invalid credentials")
    tries.clear(here, everywhere)
    import account_control
    why = account_control.check(db_user.id, datetime.now(timezone.utc).timestamp())
    if why:
        raise HTTPException(status_code=403, detail=why)

    # Two-step sign-in (Ozilane Key): with it on + a phone linked, and this
    # device not trusted, the linked phone must approve AFTER the right
    # password. Returns a challenge instead of tokens; the app finishes via
    # /auth/ozilane/signin/complete. Falls through to a normal sign-in when
    # two-step is off, no phone is linked, the device is trusted, or the service
    # is unreachable/unconfigured — so nobody is ever locked out.
    from ozkey_identity import maybe_two_step
    ctx: dict = {"place": "Ozily · sign in"}
    if request.client:
        ctx["ip"] = request.client.host
    ua = request.headers.get("user-agent")
    if ua:
        ctx["userAgent"] = ua[:200]
    step = maybe_two_step(db, db_user, ctx, user.trust_token)
    if step:
        return {"two_step_required": True, "email": db_user.email, **step}

    # Normal completion: this device gets its own session (device_sessions.py) —
    # signing in here never signs another device out.
    db_user.is_online = True
    db_user.last_login = datetime.now(timezone.utc)
    update_last_seen(db_user.id, db)
    import device_sessions as sessions
    s = sessions.start(db, db_user, request)
    return {
        "access_token": s["access_token"],
        "refresh_token": s["refresh_token"],
        **({"signed_out_device": s["signed_out_device"]}
           if s.get("signed_out_device") else {}),
        "token_type": "bearer",
        "email": db_user.email,
        "username": db_user.username,
        "last_login": db_user.last_login.isoformat(),
        "must_change_password": bool(db_user.must_change_password),
    }

@router.post("/refresh")
def refresh_access_token(
    token: str = Depends(oauth2_scheme),
    db: Session = Depends(get_db)
):
    try:
        payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
    except JWTError:
        raise HTTPException(status_code=401, detail="Invalid token")
    # (Tokens from before `typ` carry none: they go on as they were.)
    if payload.get("typ") == "access":
        raise HTTPException(status_code=401, detail="Invalid token")

    email = payload.get("sub")
    if not isinstance(email, str):
        raise HTTPException(status_code=401, detail="Invalid token")

    user = get_user_by_email(db, email)
    if not user:
        raise HTTPException(status_code=403, detail="Invalid refresh token")
    import account_control
    why = account_control.check(user.id, payload.get("iat"))
    if why:
        raise HTTPException(status_code=403, detail=why)

    sid = payload.get("sid")
    if sid:
        # QR-linked device: validate the session (not the single user token, so
        # multiple devices coexist) and keep the sid on the refreshed token.
        sess = db.query(DeviceSession).filter(DeviceSession.sid == sid).first()
        if not sess or sess.revoked:
            raise HTTPException(status_code=403, detail="Session revoked")
        new_access_token = create_token(
            {"sub": user.email, "sid": sid, "typ": "access"},
            timedelta(minutes=ACCESS_TOKEN_EXPIRE_MINUTES),
        )
        return {"access_token": new_access_token, "token_type": "bearer"}

    if user.refresh_token != token:
        raise HTTPException(status_code=403, detail="Invalid refresh token")
    new_access_token, _ = create_tokens(user.email)
    return {"access_token": new_access_token, "token_type": "bearer"}

@router.post("/logout")
def logout_user(db: Session = Depends(get_db),
                token: str = Depends(oauth2_scheme),
                current_user: User = Depends(get_current_user)):
    """Sign THIS device out: its session ends (others stay signed in). A
    token from before sessions (no sid) ends the account's old shared
    refresh token, as before."""
    current_user.is_online = False
    current_user.last_seen = datetime.now(timezone.utc)
    try:
        sid = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM]).get("sid")
    except JWTError:
        sid = None
    if sid:
        import device_sessions as sessions
        s = db.query(DeviceSession).filter(
            DeviceSession.sid == sid,
            DeviceSession.user_id == current_user.id).first()
        if s and not s.revoked:
            sessions.revoke(db, s)
    else:
        current_user.refresh_token = None
    db.commit()
    return {"message": f"{current_user.username} logged out successfully."}


@router.get("/users/{friend_id}/status")
def get_user_status(friend_id: int, db: Session = Depends(get_db), current_user: User = Depends(get_active_user)):
    friend = db.query(User).filter(User.id == friend_id).first()
    if not friend:
        raise HTTPException(status_code=404, detail="User not found")

    # Same rule as /users/{id}/status: last seen only when both people's
    # privacy choice allows it (privacy.py), else null.
    import privacy
    seen = privacy.last_seen_visible(db, friend.id, current_user.id)
    import crud as _crud
    return {
        "user_id": friend.id,
        # Presence: mutual friends (no block) only.
        "is_online": bool(_crud.looks_online(friend)
                          and _crud.are_mutual(db, friend.id, current_user.id)),
        "last_seen": (str(friend.last_seen)
                      if (seen and friend.last_seen) else None)
    }

@router.get("/users/me")
def get_me(current_user: User = Depends(get_active_user)):
    return {
        "id": current_user.id,
        "username": current_user.username,
        "email": current_user.email,
        "is_online": current_user.is_online
    }


# ---------------------------------------------------------------------------
# Two-factor authentication + password recovery (TOTP / Google Authenticator)
# ---------------------------------------------------------------------------
# Enrolling an authenticator lets a user recover a FORGOTTEN password without
# email: they prove ownership of the account by entering a current 6-digit code
# from their authenticator app. Enrollment is a two-step handshake — /setup
# hands out a secret (shown as a QR), /verify confirms the first code and flips
# the account to enabled. `get_current_user` is used (not `get_active_user`) so
# these work right after login regardless of the online flag.

@router.get("/2fa/status", response_model=TwoFAStatus)
def twofa_status(current_user: User = Depends(get_current_user)):
    return TwoFAStatus(enabled=bool(current_user.totp_enabled))


@router.post("/2fa/setup", response_model=TwoFASetupResponse)
def twofa_setup(
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    # Never re-hand-out a secret for an already-protected account — the user
    # must explicitly disable first. This prevents a hijacked session from
    # silently swapping the authenticator.
    if current_user.totp_enabled and current_user.totp_secret:
        raise HTTPException(
            status_code=400,
            detail="Two-factor is already on. Turn it off first to re-enroll.",
        )
    secret = pyotp.random_base32()
    current_user.totp_secret = secret
    current_user.totp_enabled = False  # not active until a code is verified
    db.commit()
    uri = pyotp.TOTP(secret).provisioning_uri(
        name=current_user.email, issuer_name=TOTP_ISSUER
    )
    return TwoFASetupResponse(secret=secret, otpauth_uri=uri)


@router.post("/2fa/verify")
def twofa_verify(
    payload: TwoFAVerify,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    if not current_user.totp_secret:
        raise HTTPException(status_code=400, detail="Start setup first.")
    # valid_window=1 tolerates a ±30s clock skew between phone and server.
    totp = pyotp.TOTP(current_user.totp_secret)
    if not totp.verify(_digits_only(payload.code), valid_window=1):
        raise HTTPException(status_code=400, detail="Invalid or expired code.")
    current_user.totp_enabled = True
    db.commit()
    return {"message": "Two-factor enabled", "enabled": True}


@router.post("/2fa/disable")
def twofa_disable(
    payload: TwoFADisable,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    ok = False
    if payload.code and current_user.totp_secret:
        ok = pyotp.TOTP(current_user.totp_secret).verify(
            _digits_only(payload.code), valid_window=1
        )
    if not ok and payload.password:
        ok = verify_password(payload.password, current_user.hashed_password)
    if not ok:
        raise HTTPException(
            status_code=400,
            detail="Enter a valid authenticator code or your password to turn off 2FA.",
        )
    current_user.totp_secret = None
    current_user.totp_enabled = False
    db.commit()
    return {"message": "Two-factor disabled", "enabled": False}


class PasswordConfirm(BaseModel):
    password: str


# Wrong tries per account for /confirm-password (in memory, per server):
# 5 in 10 minutes, then a wait — the password can't be guessed through it.
_confirm_fails: dict = {}


@router.post("/confirm-password")
def confirm_password(
    payload: PasswordConfirm,
    current_user: User = Depends(get_current_user),
):
    """Prove it's still you, already signed in: the Wallet Diary lock's
    check when the device has no fingerprint / phone lock in use (and on the
    web app). Nothing changes; it only answers yes or no."""
    import time
    now = time.time()
    fails = [t for t in _confirm_fails.get(current_user.id, []) if now - t < 600]
    if len(fails) >= 5:
        raise HTTPException(status_code=429,
                            detail="Too many tries. Wait a few minutes and try again.")
    if not verify_password((payload.password or "")[:256], current_user.hashed_password):
        fails.append(now)
        _confirm_fails[current_user.id] = fails
        raise HTTPException(status_code=400, detail="That password isn't right.")
    _confirm_fails.pop(current_user.id, None)
    return {"ok": True}


@router.post("/password-reset")
def password_reset(payload: PasswordReset, db: Session = Depends(get_db)):
    """Reset a forgotten password by proving a current authenticator code.

    Only works for accounts that enrolled an authenticator beforehand. Errors
    are deliberately generic so the endpoint doesn't reveal which emails exist
    or which have 2FA turned on.
    """
    generic = HTTPException(
        status_code=400,
        detail="Couldn't reset. Check the email and the authenticator code, "
               "and make sure two-factor was set up on this account.",
    )
    # Counted for any email, known or not, so the limit reveals nothing.
    key = f"reset:{payload.email.lower()}"
    if not tries.take(key, *RESET_TRIES):
        raise tries.too_many()
    user = get_user_by_email(db, payload.email)
    if not user or not user.totp_enabled or not user.totp_secret:
        raise generic
    if not pyotp.TOTP(user.totp_secret).verify(
        _digits_only(payload.code), valid_window=1
    ):
        raise generic
    tries.clear(key)

    new_pw = payload.new_password or ""
    if len(new_pw) < 6:
        raise HTTPException(
            status_code=400,
            detail="New password must be at least 6 characters.",
        )
    user.hashed_password = get_password_hash(new_pw)
    # Invalidate any lingering session so a thief with the old password is out.
    user.refresh_token = None
    import device_sessions as sessions
    sessions.revoke_all(db, user.id)
    db.commit()
    return {"message": "Password updated. Sign in with your new password."}


# ---------------------------------------------------------------------------
# Email-code password recovery (fallback for users without an authenticator)
# ---------------------------------------------------------------------------
# Two steps: /request emails a short-lived 6-digit code; /confirm verifies it
# and sets the new password. Codes are stored HMAC-hashed, single-use, expiring,
# and attempt-limited. Both endpoints stay deliberately vague about whether an
# email exists.

@router.post("/password-reset/request")
def password_reset_request(
    payload: EmailOnly,
    background: BackgroundTasks,
    db: Session = Depends(get_db),
):
    user = get_user_by_email(db, payload.email)
    # Over the limit: the same answer as always, no new mail (the last code
    # sent still works).
    if user and tries.take(f"resetmail:{payload.email.lower()}", *RESET_MAILS):
        # Retire any earlier unused codes so only the newest one works.
        db.query(PasswordResetCode).filter(
            PasswordResetCode.user_id == user.id,
            PasswordResetCode.used == False,  # noqa: E712
        ).update({"used": True})
        code = f"{secrets.randbelow(1_000_000):06d}"
        rec = PasswordResetCode(
            user_id=user.id,
            code_hash=_hash_code(code),
            expires_at=datetime.now(timezone.utc)
            + timedelta(minutes=RESET_CODE_TTL_MINUTES),
            used=False,
            attempts=0,
        )
        db.add(rec)
        db.commit()
        # Send off the request thread so the response isn't blocked on SMTP.
        background.add_task(
            send_password_reset_code, user.email, user.username, code
        )
    # Always the same response, whether or not the email is registered.
    return {
        "message": "If that email is registered, a reset code is on its way. "
                   "It expires in 15 minutes.",
    }


@router.post("/password-reset/confirm")
def password_reset_confirm(payload: EmailCodeReset, db: Session = Depends(get_db)):
    generic = HTTPException(status_code=400, detail="Invalid or expired code.")
    user = get_user_by_email(db, payload.email)
    if not user:
        raise generic

    rec = (
        db.query(PasswordResetCode)
        .filter(
            PasswordResetCode.user_id == user.id,
            PasswordResetCode.used == False,  # noqa: E712
        )
        .order_by(PasswordResetCode.id.desc())
        .first()
    )
    if not rec:
        raise generic

    # Expiry (guard against a naive datetime coming back from some drivers).
    exp = rec.expires_at
    if exp.tzinfo is None:
        exp = exp.replace(tzinfo=timezone.utc)
    if exp < datetime.now(timezone.utc):
        rec.used = True
        db.commit()
        raise generic

    if rec.attempts >= RESET_CODE_MAX_ATTEMPTS:
        rec.used = True
        db.commit()
        raise generic

    if not hmac.compare_digest(rec.code_hash, _hash_code(payload.code)):
        rec.attempts += 1
        db.commit()
        raise generic

    new_pw = payload.new_password or ""
    if len(new_pw) < 6:
        raise HTTPException(
            status_code=400,
            detail="New password must be at least 6 characters.",
        )

    user.hashed_password = get_password_hash(new_pw)
    user.refresh_token = None
    import device_sessions as sessions
    sessions.revoke_all(db, user.id)  # every device, linked ones too
    rec.used = True
    db.commit()
    return {"message": "Password updated. Sign in with your new password."}


# ─────────────────────────────────────────────────────────────────────────────
# QR device linking (log the DESKTOP app in by scanning from the phone)
# ─────────────────────────────────────────────────────────────────────────────

# Links are short-lived; the desktop polls until the phone approves.
LINK_TTL_MINUTES = 3
_PAIR_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"  # no ambiguous 0/O/1/I


class LinkNewRequest(BaseModel):
    # The desktop describes itself so it shows nicely under "Linked devices".
    label: Optional[str] = None
    platform: Optional[str] = None
    # 🔒 Its one-time X25519 key (b64) for the history hand-over.
    seal_pub: Optional[str] = None


class LinkNewResponse(BaseModel):
    code: str
    pair_code: str
    expires_in: int


class LinkApprove(BaseModel):
    code: Optional[str] = None
    pair_code: Optional[str] = None
    # A phone that will send the 🔒 history hand-over says so.
    handover: Optional[bool] = None


class DeviceOut(BaseModel):
    id: int
    label: Optional[str] = None
    platform: Optional[str] = None
    created_at: Optional[datetime] = None
    last_seen_at: Optional[datetime] = None
    current: bool = False


def _gen_pair_code(db: Session) -> str:
    for _ in range(25):
        code = "".join(secrets.choice(_PAIR_ALPHABET) for _ in range(8))
        if not db.query(LoginLink).filter(LoginLink.pair_code == code).first():
            return code
    return secrets.token_hex(4).upper()


@router.post("/link/new", response_model=LinkNewResponse)
def link_new(payload: Optional[LinkNewRequest] = None, db: Session = Depends(get_db)):
    """Desktop starts a login handshake: returns a secret `code` (shown as a QR)
    and a short `pair_code` (typeable on the phone). No auth — the code itself is
    the secret."""
    now = datetime.now(timezone.utc)
    # Opportunistic cleanup of expired/old links.
    db.query(LoginLink).filter(LoginLink.expires_at < now).delete()
    db.commit()
    # 🔒 The code (shown as the QR) carries a fingerprint of the computer's
    # hand-over key, so the phone that scans it can check the key it gets
    # back is the one on this screen (the server can't swap it).
    import e2ee_handover
    pub = e2ee_handover.clean_pub(payload.seal_pub if payload else None)
    code = secrets.token_urlsafe(24)
    if pub:
        code = f"{code}~{e2ee_handover.fingerprint(pub)}"
    link = LoginLink(
        code=code,
        seal_pub=pub,
        pair_code=_gen_pair_code(db),
        status="pending",
        device_label=(payload.label if payload else None),
        device_platform=(payload.platform if payload else None),
        expires_at=now + timedelta(minutes=LINK_TTL_MINUTES),
    )
    db.add(link)
    db.commit()
    return LinkNewResponse(
        code=link.code,
        pair_code=link.pair_code,
        expires_in=LINK_TTL_MINUTES * 60,
    )


@router.post("/link/approve")
def link_approve(
    payload: LinkApprove,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Phone (signed in) authorises a desktop link — by the scanned `code` or the
    typed `pair_code`. Mints tokens for THIS user and stores them on the link."""
    now = datetime.now(timezone.utc)
    base = db.query(LoginLink).filter(
        LoginLink.expires_at >= now, LoginLink.status == "pending"
    )
    link = None
    if payload.code:
        link = base.filter(LoginLink.code == payload.code).first()
    if link is None and payload.pair_code:
        link = base.filter(
            LoginLink.pair_code == payload.pair_code.strip().upper()
        ).first()
    if link is None:
        raise HTTPException(status_code=404, detail="Link not found or expired")

    # Create a revocable session for the linked device and bind the tokens to it.
    # NOTE: we do NOT touch current_user.refresh_token here — that belongs to the
    # phone; the desktop's refresh is validated via its session instead.
    sid = secrets.token_hex(16)
    session = DeviceSession(
        user_id=current_user.id,
        sid=sid,
        label=(link.device_label or "Computer"),
        platform=(link.device_platform or "desktop"),
    )
    # The same limit as every sign-in: past it, the device used least
    # recently is signed out (and named in the answer).
    import device_sessions as sessions
    others = sessions.active(db, current_user.id)
    bumped = None
    if len(others) >= sessions.MAX_SESSIONS:
        oldest = min(others, key=lambda s: s.last_seen_at or s.created_at
                     or now)
        bumped = oldest.label or "A device"
        sessions.revoke(db, oldest)
    db.add(session)
    access_token, refresh_token = create_tokens(current_user.email, sid=sid)
    link.user_id = current_user.id
    link.access_token = access_token
    link.refresh_token = refresh_token
    link.status = "approved"
    link.sid = sid
    # 🔒 History hand-over: only when scanned (the phone checks the key's
    # fingerprint in the QR) by an app that sends one.
    import e2ee_handover
    scanned = bool(payload.code) and link.code == payload.code
    handover = bool(link.seal_pub and scanned and payload.handover)
    link.handover_state = "wait" if handover else "none"
    if handover:
        link.expires_at = now + e2ee_handover.WAIT
    db.commit()
    # Like every sign-in: the account's devices hear of it.
    sessions._announce(current_user.id, sid, session.label, session.platform,
                       True)
    return {"ok": True, "linked_as": current_user.username,
            **({"signed_out_device": bumped} if bumped else {}),
            **({"seal_pub": link.seal_pub} if handover else {})}


@router.get("/devices", response_model=list[DeviceOut])
def list_devices(
    token: str = Depends(oauth2_scheme),
    db: Session = Depends(get_db),
):
    """List the user's active linked-device sessions (for a Linked-devices UI)."""
    try:
        payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
    except JWTError:
        raise HTTPException(status_code=401, detail="Invalid token")
    email = payload.get("sub")
    user = get_user_by_email(db, email) if isinstance(email, str) else None
    if not user:
        raise HTTPException(status_code=401, detail="Invalid token")
    cur_sid = payload.get("sid")
    rows = (
        db.query(DeviceSession)
        .filter(DeviceSession.user_id == user.id, DeviceSession.revoked == False)  # noqa: E712
        .order_by(DeviceSession.last_seen_at.desc())
        .all()
    )
    return [
        DeviceOut(
            id=s.id,
            label=s.label,
            platform=s.platform,
            created_at=s.created_at,
            last_seen_at=s.last_seen_at,
            current=(s.sid == cur_sid),
        )
        for s in rows
    ]


@router.post("/devices/{device_id}/revoke")
def revoke_device(
    device_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Sign a linked device out remotely. Its tokens die on the next request."""
    s = (
        db.query(DeviceSession)
        .filter(
            DeviceSession.id == device_id,
            DeviceSession.user_id == current_user.id,
        )
        .first()
    )
    if not s:
        raise HTTPException(status_code=404, detail="Device not found")
    # Its end-to-end keys go with it (friends stop sealing for a device that
    # can no longer sign in), and if it's connected it leaves at once.
    import device_sessions as sessions
    sessions.revoke(db, s)
    db.commit()
    return {"ok": True}


@router.post("/devices/revoke-others")
def revoke_other_devices(
    token: str = Depends(oauth2_scheme),
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Sign out every device but this one."""
    try:
        sid = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM]).get("sid")
    except JWTError:
        sid = None
    import device_sessions as sessions
    n = sessions.revoke_all(db, current_user.id, keep_sid=sid)
    if not sid:
        # This device is on an older sign-in (no session of its own): the
        # account's shared refresh token stays with it.
        pass
    db.commit()
    return {"ok": True, "signed_out": n}


@router.get("/link/poll")
def link_poll(code: str, db: Session = Depends(get_db)):
    """Desktop polls with its secret `code`. Returns pending until the phone
    approves, then the tokens ONCE (the link is consumed)."""
    now = datetime.now(timezone.utc)
    link = db.query(LoginLink).filter(LoginLink.code == code).first()
    if link is None:
        return {"status": "expired"}
    if link.status == "pending":
        if link.expires_at < now:
            return {"status": "expired"}
        return {"status": "pending"}
    if link.status == "approved":
        user = db.query(User).filter(User.id == link.user_id).first()
        resp = {
            "status": "approved",
            "access_token": link.access_token,
            "refresh_token": link.refresh_token,
            "email": (user.email if user else None),
            "username": (user.username if user else None),
        }
        link.status = "consumed"  # one-time
        db.commit()
        return resp
    return {"status": "consumed"}


# ---------------------------------------------------------------------------
# Mail diagnostics (admin-only) — pinpoint WHY a reset code didn't arrive.
# ---------------------------------------------------------------------------
# Both require the server's SECRET_KEY in an `X-Admin-Secret` header, so they
# never leak configuration or account-existence to the public:
#   GET  /auth/mail/health[?email=...]  → is ZeptoMail wired up on the server?
#                                         (and, if email given, is it a real
#                                         registered account?)
#   POST /auth/mail/test  {email}       → do a REAL send and return ZeptoMail's
#                                         actual response, so an unverified
#                                         sender / bad token shows up plainly.

class MailTest(BaseModel):
    email: EmailStr


def _require_admin(secret: str | None) -> None:
    if not secret or not hmac.compare_digest(secret, SECRET_KEY):
        raise HTTPException(status_code=403, detail="Forbidden")


@router.get("/mail/health")
def mail_health(
    email: str | None = Query(default=None),
    x_admin_secret: str | None = Header(default=None),
    db: Session = Depends(get_db),
):
    _require_admin(x_admin_secret)
    import config as _cfg
    from mailer import mail_available
    out = {
        "mail_configured": mail_available(),
        "token_present": bool(_cfg.ZEPTOMAIL_TOKEN),
        "from_address": _cfg.ZEPTOMAIL_FROM,
        "from_name": _cfg.ZEPTOMAIL_FROM_NAME,
        "api_url": _cfg.ZEPTOMAIL_API_URL,
    }
    if email:
        out["email_registered"] = bool(get_user_by_email(db, email))
    return out


@router.post("/mail/test")
def mail_test(
    payload: MailTest,
    x_admin_secret: str | None = Header(default=None),
):
    _require_admin(x_admin_secret)
    from mailer import send_email_debug
    return send_email_debug(
        payload.email,
        "Ozily mail test",
        "<p>This is a diagnostic test from Ozily. If you received it, "
        "ZeptoMail sending is working.</p>",
        text_body="Ozily mail test — ZeptoMail sending is working.",
    )
