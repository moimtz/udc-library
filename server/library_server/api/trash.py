"""Trash: move items there, list, restore and delete for good."""
import shutil

from fastapi import APIRouter, Depends, HTTPException

from library_server import config
from library_server.library import items as lib
from library_server import security
from library_server.db import get_conn, now
from library_server.library.trash import purge_item
from library_server.api.common import _item_row

router = APIRouter(prefix="/api")


@router.delete("/items/{item_id}")
def trash_item(item_id: int, user=Depends(security.require_editor), conn=Depends(get_conn)):
    _item_row(conn, item_id)
    for att in conn.execute("SELECT * FROM attachments WHERE item_id=? AND deleted_at IS NULL", (item_id,)).fetchall():
        src = config.LIBRARY_DIR / att["filename"]
        if src.exists():
            shutil.move(str(src), config.TRASH_DIR / att["filename"])
    conn.execute("UPDATE items SET deleted_at=? WHERE id=?", (now(), item_id))
    conn.commit()
    return {"ok": True}


@router.get("/trash")
def list_trash(user=Depends(security.require_editor), conn=Depends(get_conn)):
    ids = [r[0] for r in conn.execute("SELECT id FROM items WHERE deleted_at IS NOT NULL ORDER BY deleted_at DESC")]
    return {"items": lib.load_items(conn, ids, light=True)}


@router.post("/trash/{item_id}/restore")
def restore_item(item_id: int, user=Depends(security.require_editor), conn=Depends(get_conn)):
    row = _item_row(conn, item_id, include_deleted=True)
    if not row["deleted_at"]:
        return {"ok": True}
    for att in conn.execute("SELECT * FROM attachments WHERE item_id=? AND deleted_at IS NULL", (item_id,)).fetchall():
        src = config.TRASH_DIR / att["filename"]
        if src.exists():
            shutil.move(str(src), config.LIBRARY_DIR / att["filename"])
    conn.execute("UPDATE items SET deleted_at=NULL WHERE id=?", (item_id,))
    conn.commit()
    return {"ok": True}


@router.delete("/trash/{item_id}")
def delete_forever(item_id: int, user=Depends(security.require_editor), conn=Depends(get_conn)):
    row = _item_row(conn, item_id, include_deleted=True)
    if not row["deleted_at"]:
        raise HTTPException(409, "Move the item to the trash first.")
    purge_item(conn, row)
    conn.commit()
    return {"ok": True}
