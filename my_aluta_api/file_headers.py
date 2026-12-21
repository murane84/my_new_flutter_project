"""Headers for a file someone uploaded, sent back to a browser.

These files come from the same address as the Ozily web app. A "photo" that is
really a web page would run there as if it were Ozily itself — able to read the
sign-in of whoever opened its link. So every uploaded file is boxed in: a page
or drawing with a script in it can show, but not run or reach anything.
"""
from urllib.parse import quote

# A browser would run these if opened; they're offered as a download instead.
_ACTIVE = ("html", "xml", "javascript", "ecmascript", "x-shockwave", "xslt")


def upload_headers(name, mime) -> dict:
    kind = (mime or "").split(";")[0].strip().lower()
    active = any(a in kind for a in _ACTIVE)
    # The plain name for old browsers, the real one (any language, emoji) beside
    # it: a name with a letter outside Latin-1 used to make the download fail.
    full = "".join(c for c in str(name or "file") if c.isprintable())[:200] or "file"
    plain = "".join(c if 32 <= ord(c) < 127 and c not in '"\\' else "_"
                    for c in full)
    show = "attachment" if active else "inline"
    out = {
        "Content-Disposition":
            f"{show}; filename=\"{plain}\"; filename*=UTF-8''{quote(full, safe='')}",
        "X-Content-Type-Options": "nosniff",
    }
    if kind != "application/pdf":  # (browsers can't show a boxed-in PDF)
        out["Content-Security-Policy"] = "sandbox"
    return out
