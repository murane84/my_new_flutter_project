"""How often a secret may be guessed: wrong passwords, authenticator codes.

Kept in memory, like /auth/confirm-password's own count: the server runs as
one process, and a restart only starts the count again.

A try is counted BEFORE the secret is checked and taken back when it was
right, so many guesses sent at the same moment can't slip past the limit.
"""
import threading
import time

from fastapi import HTTPException

_lock = threading.Lock()
_tries: dict[str, list[float]] = {}
_KEEP = 24 * 3600.0
_MAX_KEYS = 20000


def client_ip(request) -> str:
    # Railway appends the real client to X-Forwarded-For: take the LAST
    # entry (the first ones can be typed by anyone).
    xff = request.headers.get("x-forwarded-for", "")
    return (xff.split(",")[-1].strip() if xff else
            (request.client.host if request.client else "?"))


def take(key: str, *limits: tuple[int, float], now: float | None = None) -> bool:
    """Count one try for [key]. False (and not counted) when any of [limits]
    — (how many, in how many seconds) — is already used up."""
    now = time.time() if now is None else now
    with _lock:
        if len(_tries) > _MAX_KEYS:
            for k in [k for k, v in _tries.items() if now - v[-1] > 3600]:
                del _tries[k]
        mine = [t for t in _tries.get(key, ()) if now - t < _KEEP]
        for cap, window in limits:
            if sum(1 for t in mine if now - t < window) >= cap:
                _tries[key] = mine
                return False
        mine.append(now)
        _tries[key] = mine
        return True


def clear(*keys: str) -> None:
    """It was them: their count starts again."""
    with _lock:
        for k in keys:
            _tries.pop(k, None)


def too_many() -> HTTPException:
    return HTTPException(
        status_code=429,
        detail="Too many tries. Wait a few minutes and try again.")
