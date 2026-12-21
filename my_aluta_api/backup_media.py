"""🔒 Memory backup: voice notes (everyone); photos, videos, songs and files
(paid).

The phone locks each file with a key made from the person's recovery key and
sends it straight to the bucket (bucket_store.py). This server never sees the
file or its name: only an id the phone made up, its kind and its size, to
count the person's backup space (the plan's "backup_mb").

    GET    /backup/media/space    how much is used, and what my plan gives
    GET    /backup/media          what's kept: [{fid, kind, size}], in pages
    POST   /backup/media/start    {fid, kind, size} → an address to send it to
    POST   /backup/media/done     {fid} → it's there: counted as kept
    POST   /backup/media/fetch    {fids} → addresses to get them back from
    POST   /backup/media/forget   {fids} → these go (their messages did)
    DELETE /backup/media          all of them

A plan that ends never deletes: what's kept stays and can be fetched; only new
files wait.
"""
import re
import uuid
from datetime import datetime, timedelta, timezone

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel
from sqlalchemy import func
from sqlalchemy.orm import Session

import billing
import bucket_store
import tries
from auth import get_current_user
from database import get_db
from models import BackupFile, BucketTrash, User

router = APIRouter(prefix="/backup/media", tags=["E2EE"])

KINDS = ("voice", "photo", "video", "song", "file")
FREE_KINDS = ("voice",)
MB = 1024 * 1024
PREFIX = "m/"
MAX_FILE = (billing.HARD_FILE_MB + 2) * MB  # + the lock's own bytes
MAX_FILES = 50_000  # per person: space alone wouldn't stop endless tiny ones
_FID = re.compile(r"[0-9a-f]{32,64}")
# An upload that never finished: its place is given back after this (longer
# than its address works, so nothing can still land there).
PENDING = timedelta(seconds=bucket_store.URL_SECONDS * 2)


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _need_store() -> None:
    if not bucket_store.on():
        raise HTTPException(503, "Media backup isn't available yet")


def used_bytes(db: Session, user_id: int) -> int:
    """Kept, plus what's on its way (so many at once can't slip past)."""
    return int(db.query(func.coalesce(func.sum(BackupFile.size), 0))
               .filter(BackupFile.user_id == user_id).scalar() or 0)


def _limit_bytes(db: Session, user: User) -> int:
    v = billing.limit(db, user, "backup_mb")
    return -1 if v < 0 else v * MB


def _kinds(db: Session, user: User) -> list:
    return list(KINDS if billing.limit(db, user, "backup_all") else FREE_KINDS)


def _row(db: Session, user_id: int, fid: str):
    return db.query(BackupFile).filter(
        BackupFile.user_id == user_id, BackupFile.fid == fid).first()


def _to_trash(db: Session, rows: list) -> None:
    """Forget these files; the bucket's copies go with the next sweep. (An
    unfinished upload's address may still work: that one waits it out.)"""
    for r in rows:
        db.add(BucketTrash(obj=r.obj, due_at=_now() if r.stored_at
                           else _now() + PENDING))
        db.delete(r)
    db.flush()


def forget_all(db: Session, user_id: int) -> int:
    """Backup turned off, or the account is going. The caller commits."""
    rows = db.query(BackupFile).filter(BackupFile.user_id == user_id).all()
    _to_trash(db, rows)
    return len(rows)


class StartIn(BaseModel):
    fid: str
    kind: str
    size: int


class FidIn(BaseModel):
    fid: str


class FetchIn(BaseModel):
    fids: list[str]


def _offer(db: Session, me: User):
    """What the next plan would keep, or None when mine keeps the most."""
    table = billing.limits_table(db)
    lv = billing.level_of(me, db)
    mine = table.get(lv, {})
    after = billing.LEVELS[billing.LEVELS.index(lv) + 1:]
    for code in after:
        t = table.get(code, {})
        mb, now_mb = t.get("backup_mb", 0), mine.get("backup_mb", 0)
        more = now_mb >= 0 and (mb < 0 or mb > now_mb)
        p = billing.plan(db, code)
        if p is None or not p.active:
            continue
        if more or (t.get("backup_all") and not mine.get("backup_all")):
            return {"code": code, "name": p.name, "mb": mb,
                    "all": bool(t.get("backup_all")),
                    "price_tzs": int(p.price_tzs)}
    return None


@router.get("/space")
def space(db: Session = Depends(get_db), me: User = Depends(get_current_user)):
    return {
        # Offered to me: new files are taken. (What's kept can be fetched and
        # deleted either way.)
        "on": billing.backup_media_live(me),
        "used": used_bytes(db, me.id),
        "limit": _limit_bytes(db, me),   # bytes; -1 = unlimited
        "files": db.query(BackupFile.id).filter(
            BackupFile.user_id == me.id,
            BackupFile.stored_at.isnot(None)).count(),
        "kinds": _kinds(db, me),
        "offer": _offer(db, me),
    }


@router.get("")
def listing(after: int = Query(0, ge=0), limit: int = Query(500, ge=1, le=1000),
            db: Session = Depends(get_db), me: User = Depends(get_current_user)):
    rows = (db.query(BackupFile)
            .filter(BackupFile.user_id == me.id, BackupFile.id > after,
                    BackupFile.stored_at.isnot(None))
            .order_by(BackupFile.id).limit(limit).all())
    return {"files": [{"fid": r.fid, "kind": r.kind, "size": int(r.size)}
                      for r in rows],
            "next": rows[-1].id if len(rows) == limit else None}


@router.post("/start")
def start(body: StartIn, db: Session = Depends(get_db),
          me: User = Depends(get_current_user)):
    """→ {"have": true} | {"url", "size"} | {"why": "plan" | "full" | "big"}"""
    _need_store()
    if not billing.backup_media_live(me):
        raise HTTPException(503, "Media backup isn't available yet")
    if not _FID.fullmatch(body.fid) or body.kind not in KINDS or body.size < 1:
        raise HTTPException(400, "Bad file")
    if body.size > MAX_FILE:
        return {"why": "big"}
    # One at a time per person, so two starts can't both take the last space.
    db.query(User.id).filter(User.id == me.id).with_for_update().first()
    r = _row(db, me.id, body.fid)
    if r is not None and r.stored_at is not None:
        return {"have": True}
    if r is not None and int(r.size) != body.size:
        raise HTTPException(409, "Still sending")  # another size: once it expires
    if r is None:
        if body.kind not in _kinds(db, me):
            return {"why": "plan"}
        cap = _limit_bytes(db, me)
        if cap >= 0 and used_bytes(db, me.id) + body.size > cap:
            return {"why": "full"}
        if (db.query(BackupFile.id).filter(BackupFile.user_id == me.id)
                .count() >= MAX_FILES):
            return {"why": "full"}
        r = BackupFile(user_id=me.id, fid=body.fid, kind=body.kind,
                       size=body.size, obj=f"{PREFIX}{uuid.uuid4().hex}")
        db.add(r)
    r.started_at = _now()
    db.commit()
    return {"url": bucket_store.put_url(r.obj, int(r.size)), "size": int(r.size)}


@router.post("/done")
def done(body: FidIn, db: Session = Depends(get_db),
         me: User = Depends(get_current_user)):
    """The phone says it's sent: the bucket is asked, not taken at its word."""
    _need_store()
    r = _row(db, me.id, body.fid)
    if r is None:
        raise HTTPException(404, "Start it again")
    if r.stored_at is not None:
        return {"ok": True}
    row_id, obj, size = r.id, r.obj, int(r.size)
    db.commit()  # no database connection held while the bucket answers
    try:
        there = bucket_store.size_of(obj)
    except Exception as e:  # noqa: BLE001
        print(f"⚠️ bucket head failed: {e}")
        raise HTTPException(503, "Try again in a moment")
    if there != size:
        raise HTTPException(409, "Not all of it arrived")
    n = db.query(BackupFile).filter(BackupFile.id == row_id).update(
        {BackupFile.stored_at: _now()}, synchronize_session=False)
    db.commit()
    if not n:  # forgotten meanwhile (backup turned off)
        raise HTTPException(404, "Start it again")
    return {"ok": True}


@router.post("/fetch")
def fetch(body: FetchIn, db: Session = Depends(get_db),
          me: User = Depends(get_current_user)):
    """Addresses for up to 100 files. Works whatever the plan is now."""
    _need_store()
    rows = (db.query(BackupFile)
            .filter(BackupFile.user_id == me.id,
                    BackupFile.fid.in_(body.fids[:100]),
                    BackupFile.stored_at.isnot(None)).all())
    return {"urls": {r.fid: bucket_store.get_url(r.obj) for r in rows}}


@router.post("/forget")
def forget(body: FetchIn, db: Session = Depends(get_db),
           me: User = Depends(get_current_user)):
    """Up to 500 files go. (One still on its way too: its address may work a
    little longer, so the bucket's copy waits that out.)"""
    rows = (db.query(BackupFile)
            .filter(BackupFile.user_id == me.id,
                    BackupFile.fid.in_(body.fids[:500])).all())
    _to_trash(db, rows)
    db.commit()
    return {"ok": True, "deleted": len(rows)}


@router.delete("")
def delete_all(db: Session = Depends(get_db),
               me: User = Depends(get_current_user)):
    if not tries.take(f"backup-media-off:{me.id}", (10, 86400)):
        raise HTTPException(429, "Too many times today — try again tomorrow.")
    n = forget_all(db, me.id)
    db.commit()
    return {"ok": True, "deleted": n}


def housekeeping_once() -> int:
    """Hourly: unfinished uploads give their place back, and what was deleted
    leaves the bucket. Returns how many objects went."""
    if not bucket_store.on():
        return 0
    from database import SessionLocal
    db = SessionLocal()
    gone = 0
    try:
        late = db.query(BackupFile).filter(
            BackupFile.stored_at.is_(None),
            BackupFile.started_at < _now() - PENDING).limit(1000).all()
        for r in late:
            db.add(BucketTrash(obj=r.obj, due_at=_now()))
            db.delete(r)
        db.commit()
        for t in (db.query(BucketTrash).filter(BucketTrash.due_at <= _now())
                  .order_by(BucketTrash.id).limit(2000).all()):
            bucket_store.delete(t.obj)  # raises → stays, tried next hour
            db.delete(t)
            db.commit()
            gone += 1
    except Exception as e:  # noqa: BLE001
        db.rollback()
        print(f"⚠️ backup media housekeeping: {e}")
    finally:
        db.close()
    return gone
