"""Uploaded files are boxed in, tokens keep to their job, one email = one account.

Run from my_aluta_api:  python -m pytest tests/test_hardening.py -q
"""
import os
import sys

import pytest
from fastapi import HTTPException
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import auth  # noqa: E402
from file_headers import upload_headers  # noqa: E402
from models import Base, User  # noqa: E402


@pytest.fixture
def db():
    engine = create_engine("sqlite://")
    Base.metadata.create_all(engine)
    s = sessionmaker(bind=engine)()
    yield s
    s.close()


def _add(db, i, email):
    db.add(User(id=i, username=f"u{i}", email=email, hashed_password="x"))
    db.commit()


@pytest.mark.parametrize("mime", ["text/html", "image/svg+xml", "TEXT/HTML; x",
                                  "application/xhtml+xml", "text/xml"])
def test_a_page_never_opens_as_part_of_the_app(mime):
    h = upload_headers("a", mime)
    assert h["Content-Disposition"].startswith("attachment")
    assert h["Content-Security-Policy"] == "sandbox"


def test_photos_and_pdfs_still_show():
    assert upload_headers("p.jpg", "image/jpeg")["Content-Disposition"].startswith("inline")
    assert "Content-Security-Policy" not in upload_headers("d.pdf", "application/pdf")


def test_any_name_can_be_sent():
    for name in ("Risiti – 12.pdf", "😀.pdf", 'a"b.pdf', "a\r\nX: 1.pdf", "", None):
        v = upload_headers(name, "application/pdf")["Content-Disposition"]
        v.encode("latin-1")
        assert "\n" not in v and "\r" not in v and v.count('"') == 2


def test_an_access_token_cant_renew_itself(db):
    _add(db, 1, "a@x.co")
    access, refresh = auth.create_tokens("a@x.co")
    db.query(User).update({"refresh_token": refresh})
    db.commit()
    with pytest.raises(HTTPException):
        auth.refresh_access_token(token=access, db=db)
    assert auth.refresh_access_token(token=refresh, db=db)["access_token"]


def test_email_letters_big_or_small(db):
    _add(db, 1, "Juma@x.co")
    assert auth.get_user_by_email(db, "juma@x.co").id == 1
    assert auth.email_taken(db, "JUMA@x.co")
    _add(db, 2, "juma@x.co")
    assert auth.get_user_by_email(db, "juma@x.co").id == 2
    assert auth.get_user_by_email(db, "JUMA@x.co") is None  # which one? neither
