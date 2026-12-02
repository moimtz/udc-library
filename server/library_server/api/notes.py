"""Notes of an item."""
from fastapi import APIRouter, Depends, HTTPException

from library_server import security
from library_server.db import get_conn, now
from library_server.api.common import NoteIn, _item, _item_row

router = APIRouter(prefix="/api")


@router.post("/items/{item_id}/notes", status_code=201)
def add_note(item_id: int, body: NoteIn, user=Depends(security.require_editor), conn=Depends(get_conn)):
    _item_row(conn, item_id)
    if not body.body.strip():
        raise HTTPException(422, "The note is empty.")
    conn.execute("INSERT INTO item_notes(item_id, body, created_at, created_by, modified_at) VALUES (?,?,?,?,?)",
                 (item_id, body.body.strip(), now(), user["id"], now()))
    conn.commit()
    return _item(conn, item_id)


@router.put("/notes/{note_id}")
def edit_note(note_id: int, body: NoteIn, user=Depends(security.require_editor), conn=Depends(get_conn)):
    note = conn.execute("SELECT item_id FROM item_notes WHERE id=?", (note_id,)).fetchone()
    if note is None:
        raise HTTPException(404, "Note not found.")
    if not body.body.strip():
        raise HTTPException(422, "The note is empty.")
    conn.execute("UPDATE item_notes SET body=?, modified_at=? WHERE id=?", (body.body.strip(), now(), note_id))
    conn.commit()
    return _item(conn, note["item_id"])


@router.delete("/notes/{note_id}")
def delete_note(note_id: int, user=Depends(security.require_editor), conn=Depends(get_conn)):
    note = conn.execute("SELECT item_id FROM item_notes WHERE id=?", (note_id,)).fetchone()
    if note is None:
        raise HTTPException(404, "Note not found.")
    conn.execute("DELETE FROM item_notes WHERE id=?", (note_id,))
    conn.commit()
    return _item(conn, note["item_id"])
