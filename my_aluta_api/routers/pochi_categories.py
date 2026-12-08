"""Category names shared between My Wallet Diary users — by agreement.

When someone adds a category (spending or income) the built-in list doesn't
have, the app offers its names, icon, colour and keywords here. Nothing is
shown to anyone until THRESHOLD different people have added the same name on
their own — established accounts only, one person however many accounts,
numbers or installs (trust.py) — and a name agreed in a rush (BURST within
an hour) waits for the team; a keyword travels with it once THRESHOLD people gave that same
word. So a name only one family uses ("Ada ya Juma") never goes public, and
payer names drop out on their own (they don't repeat across people).

Checks before anything counts: no digits, emails or links; words of a block
list (built in below, plus the team's in admin) are refused — and checked
again when listing, so a word blocked later takes a name down at once.
Anyone can report a shared name; REPORTS_TO_HIDE reports hide it until the
team looks (admin: show, hide, ban; ban a keyword; edit the block list).

GET  /pochi/categories          the shared ones, with their agreed keywords
POST /pochi/categories          {sw, en, income, icon, color, words} — count me in
POST /pochi/categories/report   {id} — this one is offensive or personal

Who added or reported what is kept only as an HMAC of their id.
"""
import hashlib
import hmac
import re
from datetime import datetime, timedelta, timezone
from typing import List

from fastapi import APIRouter, Depends, HTTPException, Request
from pydantic import BaseModel
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from auth import get_current_user
from config import SECRET_KEY
from database import get_db
import trust
from models import (PochiBlockedWord, PochiCategoryName, PochiCategoryReport,
                    PochiCategoryUse, PochiCategoryUseKey, PochiCategoryWord,
                    PochiCategoryWordKey, PochiCategoryWordUse, User)

router = APIRouter(prefix="/pochi", tags=["My Wallet Diary"])

THRESHOLD = 5          # different people, each on their own (trust.py)
BURST = 5              # that many within an hour: held for the team
REPORTS_TO_HIDE = 3
DAILY_LIMIT = 30       # category names counted per person per day
MAX_WORDS = 20         # keywords taken from one offer
MAX_NAME = 40
LIST_LIMIT = 400

_DIGIT_OR_LINK = re.compile(r"\d|@|https?:|www\.", re.IGNORECASE)
_NAME_OK = re.compile(r"^[^\W\d_][\w &'().,+\-/]*$", re.UNICODE)
_WORD_OK = re.compile(r"^[^\W\d_]+(?:[ '\-][^\W\d_]+)*$", re.UNICODE)
_TOKENS = re.compile(r"[^\W\d_]+", re.UNICODE)

# Built in: common offensive words in English and Swahili. The team adds
# more in admin (PochiBlockedWord).
DEFAULT_BLOCKED = {
    "fuck", "fucking", "shit", "bitch", "bastard", "asshole", "dick", "cock",
    "pussy", "cunt", "whore", "slut", "porn", "nigger", "nigga", "faggot",
    "kuma", "mboo", "msenge", "shoga", "malaya", "kahaba", "matako", "mkundu",
    "kumamako", "kumanyoko", "fala", "mjinga", "mshenzi", "pumbavu", "bwege",
}

ICON_KEY = re.compile(r"^[a-z_]{1,24}$")


class CategoryIn(BaseModel):
    sw: str
    en: str = ""
    income: bool = False
    icon: str = "other"
    color: int = 0xFF64748B
    words: List[str] = []


class ReportIn(BaseModel):
    id: int


def _key(name: str) -> str:
    return re.sub(r"^-+|-+$", "", re.sub(r"[^\w]+", "-", name.strip().lower(), flags=re.UNICODE)).strip("_")


def _who(user_id: int) -> str:
    return hmac.new(SECRET_KEY.encode(), f"pochi-category:{user_id}".encode(),
                    hashlib.sha256).hexdigest()


def blocked_words(db: Session) -> set:
    return DEFAULT_BLOCKED | {w for (w,) in db.query(PochiBlockedWord.word).all()}


def is_blocked(text: str, block: set) -> bool:
    low = text.lower()
    for t in _TOKENS.findall(low):
        if t in block:
            return True
    # A blocked phrase of several words.
    return any(" " in b and b in low for b in block)


def _clean_name(text: str) -> str:
    return " ".join((text or "").split())


def _name_ok(name: str, block: set) -> bool:
    return (bool(name) and len(name) <= MAX_NAME and _NAME_OK.match(name) is not None
            and not _DIGIT_OR_LINK.search(name) and not is_blocked(name, block))


def _word_ok(word: str, block: set) -> bool:
    return (2 <= len(word) <= 24 and _WORD_OK.match(word) is not None
            and not is_blocked(word, block))


def out(c: PochiCategoryName, words: List[str]) -> dict:
    return {"id": c.id, "sw": c.sw, "en": c.en, "income": c.side == "in",
            "icon": c.icon, "color": c.color, "users": c.users or 0,
            "words": words}


@router.get("/categories")
def list_categories(db: Session = Depends(get_db),
                    user: User = Depends(get_current_user)):
    block = blocked_words(db)
    rows = (db.query(PochiCategoryName)
            .filter(PochiCategoryName.status == "live")
            .order_by(PochiCategoryName.users.desc(), PochiCategoryName.sw)
            .limit(LIST_LIMIT).all())
    rows = [c for c in rows if not is_blocked(f"{c.sw} {c.en}", block)]
    words = {}
    if rows:
        for w in (db.query(PochiCategoryWord)
                  .filter(PochiCategoryWord.cat_id.in_([c.id for c in rows]),
                          PochiCategoryWord.users >= THRESHOLD,
                          PochiCategoryWord.banned.is_(False))
                  .order_by(PochiCategoryWord.users.desc())):
            if not is_blocked(w.word, block):
                words.setdefault(w.cat_id, []).append(w.word)
    return {"categories": [out(c, words.get(c.id, [])[:40]) for c in rows]}


@router.post("/categories")
def offer_category(body: CategoryIn, request: Request, db: Session = Depends(get_db),
                   user: User = Depends(get_current_user)):
    block = blocked_words(db)
    sw = _clean_name(body.sw) or _clean_name(body.en)
    en = _clean_name(body.en) or sw
    if not _name_ok(sw, block) or not _name_ok(en, block):
        raise HTTPException(400, "Use a plain category name.")
    key = _key(sw)
    if not key:
        raise HTTPException(400, "Use a plain category name.")
    # Only established accounts count (trust.py); the app offers again later.
    if not trust.established(db, user):
        return {"ok": True, "counted": False}
    side = "in" if body.income else "out"
    who = _who(user.id)
    keys = trust.keys_of(db, user, request)  # this person, however many accounts

    row = (db.query(PochiCategoryName)
           .filter(PochiCategoryName.side == side, PochiCategoryName.key == key).first())
    if row is None:
        row = PochiCategoryName(
            side=side, key=key, sw=sw, en=en,
            icon=body.icon if ICON_KEY.match(body.icon or "") else "other",
            color=(int(body.color) & 0xFFFFFF) | 0xFF000000,
            users=0, reports=0, status="pending")
        sp = db.begin_nested()
        db.add(row)
        try:
            sp.commit()
        except IntegrityError:   # someone offered it at the same moment
            sp.rollback()
            row = (db.query(PochiCategoryName)
                   .filter(PochiCategoryName.side == side,
                           PochiCategoryName.key == key).first())
    if row.status == "banned":
        return {"ok": True}      # never counted, never shown
    # A translation offered later, where the first one gave none.
    if row.en == row.sw and en != sw:
        row.en = en

    known = {k for (k,) in db.query(PochiCategoryUseKey.key).filter(
        PochiCategoryUseKey.cat_id == row.id, PochiCategoryUseKey.key.in_(keys))}
    if not known:
        since = datetime.now(timezone.utc) - timedelta(days=1)
        today = (db.query(PochiCategoryUse)
                 .filter(PochiCategoryUse.user_hash == who,
                         PochiCategoryUse.created_at >= since).count())
        if today >= DAILY_LIMIT:
            db.rollback()
            raise HTTPException(429, "Too many categories today.")
        db.add(PochiCategoryUse(cat_id=row.id, user_hash=who))
        row.users = (row.users or 0) + 1
        if row.status == "pending" and row.users >= THRESHOLD:
            db.flush()
            hour = datetime.now(timezone.utc) - timedelta(hours=1)
            burst = (db.query(PochiCategoryUse)
                     .filter(PochiCategoryUse.cat_id == row.id,
                             PochiCategoryUse.created_at >= hour).count())
            # Agreed in a rush: the team looks first.
            row.status = "held" if burst >= BURST else "live"
            if row.status == "live":
                row.live_at = datetime.now(timezone.utc)
    # Every key of this person, so another account of theirs is them too.
    for k in keys - known:
        db.add(PochiCategoryUseKey(cat_id=row.id, key=k))

    name_tokens = {key.replace("-", " "), sw.lower(), en.lower()}
    taken = 0
    for raw in body.words or []:
        if taken >= MAX_WORDS:
            break
        word = " ".join(str(raw).lower().split())
        if word in name_tokens or not _word_ok(word, block):
            continue
        taken += 1
        w = (db.query(PochiCategoryWord)
             .filter(PochiCategoryWord.cat_id == row.id,
                     PochiCategoryWord.word == word).first())
        if w is None:
            w = PochiCategoryWord(cat_id=row.id, word=word, users=0)
            sp = db.begin_nested()
            db.add(w)
            try:
                sp.commit()
            except IntegrityError:   # the same word at the same moment
                sp.rollback()
                w = (db.query(PochiCategoryWord)
                     .filter(PochiCategoryWord.cat_id == row.id,
                             PochiCategoryWord.word == word).first())
                if w is None:
                    continue
        wknown = {k for (k,) in db.query(PochiCategoryWordKey.key).filter(
            PochiCategoryWordKey.word_id == w.id, PochiCategoryWordKey.key.in_(keys))}
        if not wknown:
            db.add(PochiCategoryWordUse(word_id=w.id, user_hash=who))
            w.users = (w.users or 0) + 1
        for k in keys - wknown:
            db.add(PochiCategoryWordKey(word_id=w.id, key=k))
    db.commit()
    return {"ok": True}


@router.post("/categories/report")
def report_category(body: ReportIn, db: Session = Depends(get_db),
                    user: User = Depends(get_current_user)):
    row = db.get(PochiCategoryName, body.id)
    if row is None or row.status != "live":
        return {"ok": True}
    who = _who(user.id)
    seen = (db.query(PochiCategoryReport)
            .filter(PochiCategoryReport.cat_id == row.id,
                    PochiCategoryReport.user_hash == who).first())
    if seen is None:
        db.add(PochiCategoryReport(cat_id=row.id, user_hash=who))
        row.reports = (row.reports or 0) + 1
        # Hidden for everyone until the team looks — unless the team already
        # kept it after earlier reports.
        if row.reports >= REPORTS_TO_HIDE and not row.reviewed:
            row.status = "hidden"
    db.commit()
    return {"ok": True}
