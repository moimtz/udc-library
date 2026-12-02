"""Deleting for good: an item or a supplementary file and their files (trash and the daily maintenance)."""
from library_server import config
from library_server.library import storage


def purge_item(conn, row) -> None:
    for att in conn.execute("SELECT filename FROM attachments WHERE item_id=?", (row["id"],)).fetchall():
        (config.TRASH_DIR / att["filename"]).unlink(missing_ok=True)
        (config.LIBRARY_DIR / att["filename"]).unlink(missing_ok=True)
    storage.cover_path(row["id"]).unlink(missing_ok=True)
    conn.execute("DELETE FROM items WHERE id=?", (row["id"],))


def purge_attachment(conn, att) -> None:
    (config.TRASH_DIR / att["filename"]).unlink(missing_ok=True)
    conn.execute("DELETE FROM attachments WHERE id=?", (att["id"],))
