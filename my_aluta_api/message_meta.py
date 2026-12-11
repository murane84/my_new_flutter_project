"""Small, validated extras a message can carry (JSON in messages.meta).

  bed   — a song from the pair's Our Playlist that plays softly under a
          voice note / a message, or as a lullaby when a good-night heart
          opens: {"title": str, "url": "/attachments/<id>", "clip": secs}
  date  — a planned meeting day "YYYY-MM-DD" (the chat counts down to it)
  quiet — sent while they sleep: the push arrives without sound
  duo   — a photo sent as half of a duo status ("add your half")
  album — photos sent together, shown as one grid: {"id": str, "i": n, "n": n}
  resent_of — a text sent again for a phone set up after the original
Anything else is dropped, and the whole thing stays tiny.
"""
from __future__ import annotations

import json
import re
from typing import Optional

_URL = re.compile(r"^/attachments/[A-Za-z0-9_-]{1,64}$")
_DAY = re.compile(r"^\d{4}-\d{2}-\d{2}$")
_ALBUM_ID = re.compile(r"^[A-Za-z0-9_-]{6,32}$")


def clean_meta(raw) -> Optional[str]:
    if raw in (None, ""):
        return None
    try:
        data = json.loads(raw) if isinstance(raw, str) else dict(raw)
    except Exception:
        return None
    if not isinstance(data, dict):
        return None
    out: dict = {}
    bed = data.get("bed")
    if isinstance(bed, dict):
        title = str(bed.get("title") or "").strip()[:160]
        if title:
            b: dict = {"title": title}
            url = str(bed.get("url") or "").strip()
            if _URL.match(url):
                b["url"] = url
            try:
                clip = int(bed.get("clip") or 0)
            except (TypeError, ValueError):
                clip = 0
            if 0 < clip <= 60:
                b["clip"] = clip
            # Where in the song it starts (seconds) — "start at the chorus".
            try:
                start = int(bed.get("start") or 0)
            except (TypeError, ValueError):
                start = 0
            if 0 < start <= 900:
                b["start"] = start
            out["bed"] = b
    day = str(data.get("date") or "").strip()
    if _DAY.match(day):
        out["date"] = day
    if data.get("quiet") in (True, 1, "1"):
        out["quiet"] = 1
    # A sealed heart that opens the next time we're both online (rhythms.py).
    if data.get("open_when") == "together":
        out["open_when"] = "together"
    # A duo status invite: "add your half" to this photo.
    if data.get("duo") in (True, 1, "1"):
        out["duo"] = 1
    # Photos picked and sent together: the app shows them as one grid.
    alb = data.get("album")
    if isinstance(alb, dict) and _ALBUM_ID.match(str(alb.get("id") or "")):
        a: dict = {"id": str(alb["id"])}
        for k, lo, hi in (("i", 0, 99), ("n", 2, 100)):
            try:
                v = int(alb.get(k))
            except (TypeError, ValueError):
                continue
            if lo <= v <= hi:
                a[k] = v
        out["album"] = a
    # A message sent again for a phone that couldn't open the original (it
    # was set up after): the app shows it in the original's place.
    try:
        ro = int(data.get("resent_of"))
        if ro > 0:
            out["resent_of"] = ro
    except (TypeError, ValueError):
        pass
    return json.dumps(out, separators=(",", ":")) if out else None


def album_followup(db, msg) -> bool:
    """True for a photo whose album already reached them (an earlier photo
    of the same album from the same sender): its push comes without sound,
    so five photos ring once, not five times."""
    try:
        data = json.loads(getattr(msg, "meta", None) or "{}")
        aid = str((data.get("album") or {}).get("id") or "")
    except Exception:
        return False
    if not _ALBUM_ID.match(aid):
        return False
    from models import Message  # local: this module stays model-free
    q = db.query(Message.id).filter(
        Message.sender_id == msg.sender_id,
        Message.id != msg.id,
        Message.meta.like(f'%"id":"{aid}"%'),
    )
    if getattr(msg, "conversation_id", None):
        q = q.filter(Message.conversation_id == msg.conversation_id)
    else:
        q = q.filter(Message.receiver_id == msg.receiver_id)
    return q.first() is not None
