"""Supplementary material: extra files of an item (errata, solutions, parts...)."""
import shutil

from fastapi import APIRouter, Depends, HTTPException
from fastapi.responses import FileResponse

from library_server import config
from library_server.library import search
from library_server import security
from library_server.db import get_conn, now
from library_server.api.common import AttachmentIn, AttachmentPatch, OrderIn, SUPP_RE, _att_path, _att_row, _item, _item_row, _read_sidecar, _sidecar, _tmp_pdf

router = APIRouter(prefix="/api")


@router.post("/items/{item_id}/attachments", status_code=201)
def add_attachment(item_id: int, body: AttachmentIn, user=Depends(security.require_editor), conn=Depends(get_conn)):
    """Add an uploaded PDF (POST /uploads first) as supplementary material with a label ('Errata', 'Parts')."""
    row = _item_row(conn, item_id)
    label = " ".join(body.label.split())
    if not label:
        raise HTTPException(422, "Give the file a label (e.g. 'Errata', 'Solutions manual').")
    tmp = _tmp_pdf(body.temp_id)
    side = _read_sidecar(body.temp_id)
    same = conn.execute("SELECT item_id FROM attachments WHERE sha256=?", (side["sha256"],)).fetchone()
    if same:
        raise HTTPException(409, "This file is already in the library." if same[0] != item_id
                            else "This file is already attached to this item.")
    nums = [int(m.group(1)) for (fn,) in conn.execute("SELECT filename FROM attachments WHERE item_id=?", (item_id,))
            if (m := SUPP_RE.search(fn))]
    name = f"{row['citekey']}_s{max(nums, default=0) + 1}.pdf"
    pos = conn.execute("SELECT COALESCE(MAX(position),0)+1 FROM attachments WHERE item_id=? AND role='supplementary'",
                       (item_id,)).fetchone()[0]
    dest = config.LIBRARY_DIR / name
    shutil.move(str(tmp), dest)
    try:
        conn.execute("INSERT INTO attachments(item_id, role, label, position, filename, sha256, size, mime, pages, "
                     "added_at, added_by) VALUES (?,'supplementary',?,?,?,?,?,'application/pdf',?,?,?)",
                     (item_id, label, pos, name, side["sha256"], side["size"], side["pages"], now(), user["id"]))
        conn.execute("UPDATE items SET modified_at=?, modified_by=? WHERE id=?", (now(), user["id"], item_id))
        conn.commit()
    except Exception:
        conn.rollback()
        shutil.move(str(dest), tmp)
        raise
    _sidecar(body.temp_id).unlink(missing_ok=True)
    return _item(conn, item_id)


@router.patch("/attachments/{att_id}")
def edit_attachment(att_id: int, body: AttachmentPatch, user=Depends(security.require_editor),
                    conn=Depends(get_conn)):
    att = _att_row(conn, att_id)
    if body.label is not None:
        label = " ".join(body.label.split())
        if att["role"] == "supplementary" and not label:
            raise HTTPException(422, "Supplementary files need a label.")
        conn.execute("UPDATE attachments SET label=? WHERE id=?", (label, att_id))
    conn.commit()
    return _item(conn, att["item_id"])


@router.put("/items/{item_id}/attachments/order")
def order_attachments(item_id: int, body: OrderIn, user=Depends(security.require_editor), conn=Depends(get_conn)):
    _item_row(conn, item_id)
    have = {r[0] for r in conn.execute("SELECT id FROM attachments WHERE item_id=? AND role='supplementary'",
                                       (item_id,))}
    if set(body.ids) != have:
        raise HTTPException(422, "Send every supplementary file of the item, in the new order.")
    for pos, att_id in enumerate(body.ids, 1):
        conn.execute("UPDATE attachments SET position=? WHERE id=?", (pos, att_id))
    conn.commit()
    return _item(conn, item_id)


@router.get("/attachments/{att_id}/file")
def attachment_file(att_id: int, user=Depends(security.current_user), conn=Depends(get_conn)):
    att = _att_row(conn, att_id)
    path = _att_path(att, att["item_deleted"])
    if not path.exists():
        raise HTTPException(404, "The file is missing on the server.")
    return FileResponse(path, media_type=att["mime"], filename=att["filename"])


@router.delete("/attachments/{att_id}")
def trash_attachment(att_id: int, user=Depends(security.require_editor), conn=Depends(get_conn)):
    """Move one supplementary file to the trash (the main file goes only with its item)."""
    att = _att_row(conn, att_id)
    if att["role"] == "main":
        raise HTTPException(409, "The main file cannot be removed on its own. Move the item to the trash instead.")
    if att["deleted_at"]:
        return {"ok": True}
    src = _att_path(att, att["item_deleted"])
    if src.exists() and not att["item_deleted"]:
        shutil.move(str(src), config.TRASH_DIR / att["filename"])
    conn.execute("UPDATE attachments SET deleted_at=? WHERE id=?", (now(), att_id))
    conn.commit()
    return {"ok": True}


@router.post("/attachments/{att_id}/restore")
def restore_attachment(att_id: int, user=Depends(security.require_editor), conn=Depends(get_conn)):
    att = _att_row(conn, att_id)
    if not att["deleted_at"]:
        return {"ok": True}
    src = config.TRASH_DIR / att["filename"]
    if src.exists() and not att["item_deleted"]:
        shutil.move(str(src), config.LIBRARY_DIR / att["filename"])
    conn.execute("UPDATE attachments SET deleted_at=NULL WHERE id=?", (att_id,))
    conn.commit()
    return {"ok": True}
