"""Where a chat file's bytes are: in the database, or — big ones, once
CHAT_MEDIA_BUCKET=1 — in the bucket (bucket_store.py), a tenth of the price.

Nothing else changes: the same addresses, the same checks on who may open a
file, the same life (purged once delivered). Every app version keeps working,
because files still come through /attachments/<id>. Switching it off only stops
new files going there; the ones in the bucket are still served from it.

A row that lets go of its file (purged, deleted with its message or account)
only clears `obj`; the hourly sweep deletes what no row points to any more.
"""
import os
import tempfile
import uuid
from datetime import datetime, timedelta, timezone

from fastapi import HTTPException
from sqlalchemy import text

import backup_media
import bucket_store
from models import BackupFile, BucketOwner, BucketTrash, MediaAsset

PREFIX = "c/"
OWNER = "owner"  # the bucket's copy of the mark (models.BucketOwner)
# Small ones (voice notes, profile pictures) stay: quicker from the database.
MIN_BYTES = 256 * 1024
# How much one hourly pass moves out of the database.
MOVE_BYTES = 1024 * 1024 * 1024
PIECE = 4 * 1024 * 1024
# An object this new may belong to an upload whose row isn't written yet.
SWEEP_AGE = timedelta(hours=2)


def on() -> bool:
    return os.getenv("CHAT_MEDIA_BUCKET") == "1" and bucket_store.on()


def is_live(asset: MediaAsset) -> bool:
    """Its bytes are still on the server."""
    return asset.obj is not None or asset.data is not None


def put(asset_id: str, file, size: int):
    """The name it's kept under in the bucket, or None: keep it in the
    database."""
    if size < MIN_BYTES or not on():
        return None
    key = PREFIX + asset_id
    try:
        bucket_store.put(key, file, size)
        return key
    except Exception as e:  # noqa: BLE001
        print(f"⚠️ chat media: bucket refused, kept in the database: {e}")
        return None


def stream(obj: str, start: int, end: int, total: int):
    """A part of a file from the bucket. Asked for right here, so a bucket that
    doesn't answer is an error, not a file cut short."""
    if total <= 0:
        return iter(())
    parts = bucket_store.read(obj, start, end)
    try:
        first = next(parts, b"")
    except Exception as e:  # noqa: BLE001
        print(f"⚠️ chat media: bucket read failed: {e}")
        raise HTTPException(503, "Try again in a moment")

    def go():
        try:
            yield first
            yield from parts
        finally:
            parts.close()
    return go()


def body(asset: MediaAsset) -> bytes:
    """The whole file in memory (stories, a video's first frame)."""
    if asset.obj is None:
        return asset.data
    total = int(asset.size or 0)
    return b"".join(stream(asset.obj, 0, total - 1, total))


def _copy_out(db, aid: str, f) -> int:
    """A file's bytes from the database into [f], a few MB at a time: a 200 MB
    video never sits in this server's memory. Returns how many."""
    at = 0
    while True:
        part = db.execute(
            text("SELECT substr(data, :a, :n) FROM media_assets WHERE id = :i"),
            {"a": at + 1, "n": PIECE, "i": aid}).scalar()
        db.commit()  # no transaction held while it's on its way
        if part is None:
            return 0
        f.write(part)
        at += len(part)
        if len(part) < PIECE:
            return at


def _move(db) -> int:
    """Files already in the database, one by one, newest last."""
    ids = db.execute(text(
        "SELECT id, size FROM media_assets WHERE data IS NOT NULL "
        "AND obj IS NULL AND size >= :min ORDER BY created_at LIMIT 2000"),
        {"min": MIN_BYTES}).fetchall()
    db.commit()
    moved = done = 0
    for aid, size in ids:
        if done >= MOVE_BYTES:
            break
        key = PREFIX + aid
        with tempfile.TemporaryFile() as f:
            n = _copy_out(db, aid, f)
            if not n:
                continue  # purged meanwhile
            f.seek(0)
            bucket_store.put(key, f, n)
        if bucket_store.size_of(key) != n:
            raise RuntimeError(f"{key} didn't arrive whole")
        # Only now does the database let go (unless it was purged meanwhile:
        # the sweep then takes the copy).
        db.execute(text("UPDATE media_assets SET obj = :k, size = :n, data = NULL "
                        "WHERE id = :i AND data IS NOT NULL"),
                   {"k": key, "n": n, "i": aid})
        db.commit()
        moved += 1
        done += n
    return moved


def _ours(db, names: list, backups: list) -> bool:
    """Is this bucket this database's? Anyone else pointing at it (a laptop with
    the same variables) would see every file as pointed to by no row."""
    row = db.get(BucketOwner, 1)
    if row is None:
        row = BucketOwner(id=1, token=uuid.uuid4().hex)
        db.add(row)
        db.commit()
    token = row.token
    db.commit()
    if bucket_store.size_of(OWNER) is not None:
        return b"".join(bucket_store.read(OWNER, 0, 63)).decode() == token
    # Not marked yet: mine if it's empty, or holds something of mine.
    mine = (not names and not backups) or any(
        db.query(col).filter(col.in_(some[-500:])).first() is not None
        for col, some in ((MediaAsset.obj, names), (BackupFile.obj, backups)))
    db.commit()
    if mine:
        bucket_store.put(OWNER, token.encode(), len(token))
    return mine


def _sweep(db) -> int:
    """Delete the bucket's copies no row points to any more: chat files, and
    memory backup files whose upload outlived its place (backup_media.py)."""
    before = datetime.now(timezone.utc) - SWEEP_AGE
    every = list(bucket_store.listing(PREFIX))
    kept = list(bucket_store.listing(backup_media.PREFIX))
    if not _ours(db, [k for k, _ in every], [k for k, _ in kept]):
        print("⚠️ chat media: this bucket belongs to another database — "
              "nothing tidied")
        return 0
    gone = 0
    for names, known in ((every, (MediaAsset.obj,)),
                         (kept, (BackupFile.obj, BucketTrash.obj))):
        old = [k for k, at in names if at < before]
        for i in range(0, len(old), 500):
            part = old[i:i + 500]
            have = {k for col in known
                    for (k,) in db.query(col).filter(col.in_(part)).all()}
            db.commit()
            for k in part:
                if k not in have:
                    bucket_store.delete(k)
                    gone += 1
    return gone


def housekeeping_once() -> None:
    if not bucket_store.on():
        return
    from database import SessionLocal
    db = SessionLocal()
    try:
        moved = _move(db) if on() else 0
        gone = _sweep(db)
        if moved or gone:
            print(f"🪣 chat media: {moved} moved to the bucket, {gone} deleted there")
    except Exception as e:  # noqa: BLE001
        db.rollback()
        print(f"⚠️ chat media housekeeping: {e}")
    finally:
        db.close()
