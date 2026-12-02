"""Schema of the item types (Zotero) and library statistics."""
from fastapi import APIRouter, Depends

from library_server import catalog
from library_server import config
from library_server import security
from library_server.db import SOURCES, get_conn
from library_server.api.common import _used_bytes

router = APIRouter(prefix="/api")


@router.get("/schema")
def schema(lang: str = catalog.DEFAULT_LANG, user=Depends(security.current_user), conn=Depends(get_conn)):
    """Item types (enabled = can be chosen for new items) with their fields in Zotero's order and their
    creator roles, labelled in `lang` (any of the 48 Zotero locales; en-US if missing)."""
    out = catalog.get(conn).payload(lang)
    out["sources"] = sorted(SOURCES)
    out["zotero_schema_version"] = (conn.execute(
        "SELECT value FROM meta WHERE key='zotero_schema_version'").fetchone() or [None])[0]
    return out


@router.get("/stats")
def stats(user=Depends(security.current_user), conn=Depends(get_conn)):
    return {"used_bytes": _used_bytes(conn), "max_bytes": config.MAX_BYTES,
            "items": conn.execute("SELECT COUNT(*) FROM items WHERE deleted_at IS NULL").fetchone()[0],
            "trash_items": conn.execute("SELECT COUNT(*) FROM items WHERE deleted_at IS NOT NULL").fetchone()[0],
            "trash_days": config.TRASH_DAYS,
            "udc_source": (conn.execute("SELECT value FROM meta WHERE key='udc_source'").fetchone() or [None])[0]}
