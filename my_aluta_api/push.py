"""Firebase Cloud Messaging (HTTP v1) push helper.

Best-effort push to a user's registered devices so new messages / incoming
calls wake the phone when the app is backgrounded or closed (the WebSocket is
dead then). Everything here is guarded — if Firebase isn't configured or a send
fails, the app keeps working over the WebSocket and nothing raises.

Configure via env (see config.py):
  FIREBASE_PROJECT_ID              - the Firebase project id
  FIREBASE_SERVICE_ACCOUNT_JSON    - the service account JSON (raw string), OR
  FIREBASE_SERVICE_ACCOUNT_FILE    - a path to the service account JSON file
"""
import json
import threading
from typing import Optional

import requests

from database import SessionLocal
from models import DeviceToken
import config

_FCM_SCOPE = "https://www.googleapis.com/auth/firebase.messaging"
_lock = threading.Lock()
_credentials = None  # cached google.oauth2.service_account.Credentials


def _load_credentials():
    """Build + cache service-account credentials from env. None if Firebase
    isn't configured or google-auth isn't installed."""
    global _credentials
    if _credentials is not None:
        return _credentials
    with _lock:
        if _credentials is not None:
            return _credentials
        try:
            from google.oauth2 import service_account
        except Exception as e:  # noqa: BLE001
            print(f"⚠️ push: google-auth not installed: {e}")
            return None
        info = None
        if config.FIREBASE_SERVICE_ACCOUNT_JSON:
            try:
                info = json.loads(config.FIREBASE_SERVICE_ACCOUNT_JSON)
            except Exception as e:  # noqa: BLE001
                print(f"⚠️ push: FIREBASE_SERVICE_ACCOUNT_JSON invalid: {e}")
                return None
        elif config.FIREBASE_SERVICE_ACCOUNT_FILE:
            try:
                with open(config.FIREBASE_SERVICE_ACCOUNT_FILE) as f:
                    info = json.load(f)
            except Exception as e:  # noqa: BLE001
                print(f"⚠️ push: cannot read service account file: {e}")
                return None
        if not info:
            return None
        # A very common Railway paste bug: the private_key's newlines arrive as
        # the literal two characters backslash-n instead of real newlines, which
        # makes the RSA key unparseable and every send fails auth. Repair it.
        pk = info.get("private_key")
        if isinstance(pk, str) and "\\n" in pk and "\n" not in pk:
            info["private_key"] = pk.replace("\\n", "\n")
            print("⚠️ push: repaired escaped newlines in private_key")
        try:
            _credentials = service_account.Credentials.from_service_account_info(
                info, scopes=[_FCM_SCOPE])
            print(
                "[push] service account loaded for project "
                f"{getattr(_credentials, 'project_id', '?')}"
            )
            return _credentials
        except Exception as e:  # noqa: BLE001
            print(f"⚠️ push: bad service account: {e}")
            return None


def _access_token() -> Optional[str]:
    creds = _load_credentials()
    if creds is None:
        return None
    try:
        from google.auth.transport.requests import Request as GoogleRequest
        if not creds.valid:
            creds.refresh(GoogleRequest())
        return creds.token
    except Exception as e:  # noqa: BLE001
        print(f"⚠️ push: token refresh failed: {e}")
        return None


def _project_id() -> Optional[str]:
    if config.FIREBASE_PROJECT_ID:
        return config.FIREBASE_PROJECT_ID
    creds = _load_credentials()
    return getattr(creds, "project_id", None) if creds else None


def push_available() -> bool:
    return _load_credentials() is not None and _project_id() is not None


def _tokens_for(user_id: int, platform: Optional[str] = None) -> list[str]:
    return [t for t, _ in _tokens_with_device(user_id, platform)]


def _tokens_with_device(user_id: int, platform: Optional[str] = None):
    """[(token, its end-to-end device id or None)]."""
    db = SessionLocal()
    try:
        q = db.query(DeviceToken).filter(DeviceToken.user_id == user_id)
        if platform:
            q = q.filter(DeviceToken.platform == platform)
        rows = q.all()
        return [(r.token, getattr(r, "seal_device", None)) for r in rows]
    except Exception:  # noqa: BLE001
        return []
    finally:
        db.close()


def _delete_token(token: str) -> None:
    db = SessionLocal()
    try:
        db.query(DeviceToken).filter(DeviceToken.token == token).delete(
            synchronize_session=False)
        db.commit()
    except Exception:  # noqa: BLE001
        db.rollback()
    finally:
        db.close()


# Keys a push may use to say WHO did the thing it announces.
_ACTOR_KEYS = ("sender_id", "from_id", "caller_id", "host_id", "by_id")


def _with_sender_identity(data):
    """Add the actor's phone + registered name to a push (sender_phone /
    actor_name), so the phone can show ITS OWN phone-book name for them ("My
    wife") instead of their registered one — in the title, the body, and any
    line the server already wrote with the registered name in it. Best-effort:
    any failure just returns the push unchanged."""
    try:
        if not isinstance(data, dict) or data.get("sender_phone"):
            return data
        actor = None
        for k in _ACTOR_KEYS:
            v = data.get(k)
            if v in (None, ""):
                continue
            try:
                actor = int(v)
                break
            except (TypeError, ValueError):
                continue
        if actor is None:
            return data
        from models import User
        db = SessionLocal()
        try:
            u = db.query(User).filter(User.id == actor).first()
            if u is None:
                return data
            out = dict(data)
            out["sender_phone"] = u.phone or ""
            out.setdefault("actor_name", u.username or "")
            return out
        finally:
            db.close()
    except Exception:
        return data


def send_push_to_user(
    user_id: int,
    data: dict,
    notification: Optional[dict] = None,
    platform: Optional[str] = None,
    android_notification: Optional[dict] = None,
) -> None:
    """Best-effort FCM data push to every registered device of {user_id}. Never
    raises. Data values are coerced to strings (FCM v1 requirement). Tokens FCM
    reports as unregistered are pruned so we stop pushing to dead devices.

    Every decision point logs a one-line reason so a failed wake-up is fully
    traceable in the Railway deploy logs after a single test call.
    """
    kind = (data or {}).get("type", "push")
    data = _with_sender_identity(data)
    try:
        if not push_available():
            print(
                f"[push] SKIP user={user_id} type={kind}: Firebase not "
                "available (missing/invalid FIREBASE_SERVICE_ACCOUNT_JSON, "
                "missing FIREBASE_PROJECT_ID, or google-auth not installed)."
            )
            return
        # 🔒 Each phone's own sealed copy of a message (e2ee_msgs.push_fields).
        by_device = (data or {}).get("__env_by_device") or {}
        data = {k: v for k, v in (data or {}).items() if k != "__env_by_device"}
        pairs = _tokens_with_device(user_id, platform)
        seal_of = dict(pairs)
        tokens = [t for t, _ in pairs]
        if not tokens:
            print(
                f"[push] SKIP user={user_id} type={kind}: user has 0 "
                "registered device tokens (callee never registered — "
                "notifications denied, app never opened after login, or web-only)."
            )
            return
        access = _access_token()
        pid = _project_id()
        if not access or not pid:
            print(
                f"[push] SKIP user={user_id} type={kind}: no access token / "
                f"project id (access={bool(access)} pid={bool(pid)})."
            )
            return
        print(
            f"[push] SEND user={user_id} type={kind}: {len(tokens)} token(s) "
            f"via project {pid}"
        )
        url = f"https://fcm.googleapis.com/v1/projects/{pid}/messages:send"
        headers = {
            "Authorization": f"Bearer {access}",
            "Content-Type": "application/json; UTF-8",
        }
        str_data = {str(k): str(v) for k, v in (data or {}).items()}
        # FCM rejects the ENTIRE message (HTTP 400) if any data key is a reserved
        # word: "from", "message_type", "notification", or anything starting with
        # "google"/"gcm". Strip them defensively so one stray key can never
        # silently kill a push (this is what broke call_offer: it used "from").
        _reserved = {"from", "message_type", "notification"}
        _bad = [k for k in str_data
                if k in _reserved or k.startswith("google") or k.startswith("gcm")]
        for k in _bad:
            str_data.pop(k, None)
        if _bad:
            print(f"[push] stripped reserved FCM data key(s): {_bad}")
        sent = 0
        for token in tokens:
            tdata = str_data
            own = by_device.get(seal_of.get(token) or "")
            if own:
                tdata = {**str_data,
                         "env": json.dumps({seal_of[token]: own},
                                           separators=(",", ":"))}
            body = {
                "message": {
                    "token": token,
                    "data": tdata,
                    # High priority so a data-only message wakes a dozing app.
                    "android": {"priority": "high"},
                }
            }
            if notification:
                body["message"]["notification"] = notification
            if android_notification:
                # Channel / icon / tag for the notification Android shows by
                # itself (even when a battery saver keeps the app asleep).
                body["message"]["android"]["notification"] = android_notification
            try:
                resp = requests.post(
                    url, headers=headers, data=json.dumps(body), timeout=10)
                if resp.status_code == 200:
                    sent += 1
                    continue
                text = resp.text or ""
                if resp.status_code in (400, 403, 404) and (
                    "UNREGISTERED" in text
                    or "NOT_FOUND" in text
                    or "InvalidRegistration" in text
                    or "registration-token-not-registered" in text
                ):
                    print(
                        f"[push] token pruned (unregistered) for user={user_id}")
                    _delete_token(token)
                else:
                    # SENDER_ID_MISMATCH here means the app's google-services.json
                    # is from a DIFFERENT Firebase project than this service
                    # account — the #1 cause of "token exists but push fails".
                    print(f"⚠️ push: FCM {resp.status_code}: {text[:300]}")
            except Exception as e:  # noqa: BLE001
                print(f"⚠️ push: send failed: {e}")
        print(f"[push] DONE user={user_id} type={kind}: delivered {sent}/{len(tokens)}")
    except Exception as e:  # noqa: BLE001
        print(f"⚠️ push: unexpected: {e}")
