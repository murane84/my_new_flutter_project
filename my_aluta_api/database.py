from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from config import DATABASE_URL

# SQLite (local fallback) needs check_same_thread=False for FastAPI's
# threaded request handling. Postgres benefits from pool_pre_ping so
# stale/recycled connections (common on managed hosts) don't error.
if DATABASE_URL.startswith("sqlite"):
    engine = create_engine(
        DATABASE_URL,
        connect_args={"check_same_thread": False},
    )
else:
    # 10 kept + 20 extra: a busy moment (the admin's first load, a group
    # filling up) has room; Railway's Postgres allows 100 connections.
    # A request that can't get one gives up after 15 s, not 30.
    engine = create_engine(
        DATABASE_URL,
        pool_pre_ping=True,
        pool_size=10,
        max_overflow=20,
        pool_timeout=15,
        pool_recycle=1800,
    )

SessionLocal = sessionmaker(autocommit=False, autoflush=False, bind=engine)


def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()
