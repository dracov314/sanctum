"""Diagnostics for the service account with AUTOMATION_ACCOUNT_ROLE=dev.

Read-only. Everything else gets a 404 (see auth.require_dev).
"""
import os
import platform
import shutil
import time
from datetime import datetime, timezone

from fastapi import APIRouter, Depends
from sqlalchemy import func, select, text
from sqlalchemy.ext.asyncio import AsyncSession

from ..auth import require_dev
from ..config import settings
from ..database import get_db
from ..models import Base, Book, Session, User
from ..version import APP_VERSION, GIT_SHA

router = APIRouter(prefix="/dev", tags=["dev"], dependencies=[Depends(require_dev)])

_STARTED = datetime.now(timezone.utc)
_SECRET_WORDS = ("secret", "password", "token", "key")


def _has_fuzion() -> bool:
    try:
        from . import fuzion  # noqa: F401
        return True
    except ImportError:
        return False


@router.get("/version")
async def dev_version(db: AsyncSession = Depends(get_db)):
    pg = (await db.execute(text("SHOW server_version"))).scalar()
    tables = sorted(
        (await db.execute(text(
            "SELECT table_name FROM information_schema.tables "
            "WHERE table_schema = 'public' ORDER BY table_name"
        ))).scalars().all()
    )
    expected = sorted(Base.metadata.tables)
    return {
        "version": APP_VERSION,
        "git_sha": GIT_SHA,
        "python": platform.python_version(),
        "postgres": pg,
        "fuzion_module": _has_fuzion(),
        "schema": {
            "tables": len(tables),
            "missing": [t for t in expected if t not in tables],
            "extra": [t for t in tables if t not in expected],
        },
    }


def _path_status(path: str) -> dict:
    out = {"path": path, "exists": os.path.isdir(path)}
    if out["exists"]:
        out["writable"] = os.access(path, os.W_OK)
        du = shutil.disk_usage(path)
        out["free_gb"] = round(du.free / 1e9, 1)
        out["used_pct"] = round(100 * du.used / du.total, 1)
    return out


@router.get("/health")
async def dev_health(db: AsyncSession = Depends(get_db)):
    t0 = time.perf_counter()
    await db.execute(text("SELECT 1"))
    db_ms = round((time.perf_counter() - t0) * 1000, 1)

    async def count(*where):
        return (await db.execute(select(func.count()).select_from(Book).where(*where))).scalar()

    now = datetime.now(timezone.utc)
    return {
        "ok": True,
        "uptime_s": int((now - _STARTED).total_seconds()),
        "db_ms": db_ms,
        "users": (await db.execute(select(func.count()).select_from(User))).scalar(),
        "live_sessions": (await db.execute(
            select(func.count()).select_from(Session).where(Session.expires_at > now)
        )).scalar(),
        "books": {
            "total": await count(),
            "indexed": await count(Book.indexed.is_(True)),
            "index_failed": await count(Book.index_failed.is_(True)),
            "ocr_pending": await count(Book.ocr_pending.is_(True)),
            "missing_file": await count(Book.is_missing.is_(True)),
        },
        "paths": {
            "library": _path_status(settings.library_path),
            "campaign_files": _path_status(settings.campaign_files_path),
            "page_cache": _path_status(settings.page_cache_path),
            "book_thumbnails": _path_status(settings.book_thumbnails_path),
        },
    }


def _redact(name: str, value):
    if any(w in name.lower() for w in _SECRET_WORDS):
        return "set" if value else ""
    return value


@router.get("/config")
async def dev_config():
    """Effective settings with every secret reduced to set / empty."""
    data = settings.model_dump() if hasattr(settings, "model_dump") else settings.dict()
    out = {k: _redact(k, v) for k, v in sorted(data.items())}
    out["automation_account_role"] = settings.automation_account_role_resolved
    return out
