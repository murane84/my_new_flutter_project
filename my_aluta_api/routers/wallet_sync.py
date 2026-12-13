"""My Wallet Diary kept the same on an account's devices.

Each device sends what changed in its diary as one sealed blob: AES-GCM on
the device, with a key derived from the account's backup recovery key —
which never comes here. This server only keeps the sealed bytes, which of
the account's devices sent them and when, and hands them to the account's
other devices. It cannot read a single amount.

POST /pochi/sync            {device, full, blob}  → {seq}
                            (and a socket note {type: wallet_sync, device,
                            seq} to the account, so its other devices pull)
GET  /pochi/sync?after=N&device=D
                            the account's changes after N from its other
                            devices (oldest first, a page at a time)
                            → {events: [{seq, device, full, blob}], last, more}

Kept short: the newest KEEP changes per account, MAX_TOTAL bytes at most,
PER_HOUR new ones an hour. A device now and then sends
a full copy (full=true), so one joining later still finds everything within
what's kept. Deleted with the account (routers/users.py).
"""
from datetime import datetime, timedelta, timezone

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel
from sqlalchemy import func
from sqlalchemy.orm import Session

from auth import get_current_user
from database import get_db
from models import User, WalletSyncEvent
from websocket_manager import safe_notify_user

router = APIRouter(prefix="/pochi", tags=["My Wallet Diary"])

MAX_BLOB = 6 * 1024 * 1024   # base64 chars: a full copy of a big diary
MAX_TOTAL = 40 * 1024 * 1024 # all of an account's kept changes together
KEEP = 600                   # changes kept per account
PAGE = 50
PER_HOUR = 600               # a device sends one change per edit, 8 s apart
                             # (counted among those kept: keep it <= KEEP)


class SyncIn(BaseModel):
    device: str
    full: bool = False
    blob: str


def _device(d: str) -> str:
    d = (d or "").strip()
    if not d or len(d) > 64 or not all(c.isalnum() or c in "-_" for c in d):
        raise HTTPException(400, "Unknown device")
    return d


@router.post("/sync")
def push(payload: SyncIn, db: Session = Depends(get_db),
         current_user: User = Depends(get_current_user)):
    device = _device(payload.device)
    blob = (payload.blob or "").strip()
    if not blob:
        raise HTTPException(400, "Nothing to keep")
    if len(blob) > MAX_BLOB:
        raise HTTPException(413, "Too large")
    since = datetime.now(timezone.utc) - timedelta(hours=1)
    recent = (db.query(func.count(WalletSyncEvent.id))
              .filter(WalletSyncEvent.user_id == current_user.id,
                      WalletSyncEvent.created_at >= since).scalar() or 0)
    if recent >= PER_HOUR:
        raise HTTPException(429, "Too many changes — try again later")
    row = WalletSyncEvent(user_id=current_user.id, device=device,
                          full=bool(payload.full), blob=blob)
    db.add(row)
    db.flush()
    # The newest KEEP only: older ones go.
    old = (db.query(WalletSyncEvent.id)
           .filter(WalletSyncEvent.user_id == current_user.id)
           .order_by(WalletSyncEvent.id.desc())
           .offset(KEEP).first())
    if old is not None:
        db.query(WalletSyncEvent).filter(
            WalletSyncEvent.user_id == current_user.id,
            WalletSyncEvent.id <= old[0]).delete(synchronize_session=False)
    # …and no more than MAX_TOTAL together (the newest always stays).
    total, cut = 0, None
    for rid, size in (db.query(WalletSyncEvent.id, func.length(WalletSyncEvent.blob))
                      .filter(WalletSyncEvent.user_id == current_user.id)
                      .order_by(WalletSyncEvent.id.desc())):
        total += size or 0
        if total > MAX_TOTAL and rid != row.id:
            cut = rid
            break
    if cut is not None:
        db.query(WalletSyncEvent).filter(
            WalletSyncEvent.user_id == current_user.id,
            WalletSyncEvent.id <= cut).delete(synchronize_session=False)
    db.commit()
    # The account's OTHER devices open right now take it in at once (the
    # sending device knows itself by [device]; nothing of the diary is in
    # this note — only that something changed).
    try:
        safe_notify_user(current_user.id, {"type": "wallet_sync",
                                           "device": device, "seq": row.id})
    except Exception:
        pass
    return {"seq": row.id}


@router.get("/sync")
def pull(after: int = Query(0, ge=0), device: str = Query(...),
         db: Session = Depends(get_db),
         current_user: User = Depends(get_current_user)):
    device = _device(device)
    q = (db.query(WalletSyncEvent)
         .filter(WalletSyncEvent.user_id == current_user.id,
                 WalletSyncEvent.id > after)
         .order_by(WalletSyncEvent.id.asc()))
    rows = q.limit(PAGE + 1).all()
    more = len(rows) > PAGE
    rows = rows[:PAGE]
    last = rows[-1].id if rows else after
    return {
        # Its own changes are skipped (it has them), but still move the cursor.
        "events": [
            {"seq": r.id, "device": r.device, "full": bool(r.full), "blob": r.blob}
            for r in rows if r.device != device
        ],
        "last": last,
        "more": more,
    }
