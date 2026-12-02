"""Kinds of file the library can store. One module per kind; PDF is the only one today.

A module for a kind of file provides (see filetypes/pdf.py):

    NAME, EXTENSIONS            "PDF", (".pdf",)
    sniff(head: bytes) -> bool  does a file that starts with these bytes belong to this kind?
    page_count(path) -> int
    render_page_jpeg(path, page_number, width) -> bytes        page images for the app (cover chooser)
    save_cover(src, dest, page_number) -> None
    extract_text(path, first, last) -> str                     text of the first and last pages
    embedded_metadata(path) -> dict                            title / author stored inside the file

To add a kind (e.g. EPUB): write filetypes/epub.py with those functions and add it to KINDS below. Uploads are
accepted when one of KINDS recognises the first bytes (detect); the rest of the server can then ask
for_path(path) which module handles a stored file.
"""
from pathlib import Path

from library_server.filetypes import pdf

KINDS = [pdf]


def detect(head: bytes):
    """The module for a file that starts with `head`, or None if no kind accepts it."""
    for kind in KINDS:
        if kind.sniff(head):
            return kind
    return None


def for_path(path: Path):
    """The module that handles a stored file, by its extension (None if unknown)."""
    suffix = Path(path).suffix.lower()
    for kind in KINDS:
        if suffix in kind.EXTENSIONS:
            return kind
    return None


def supported_names() -> str:
    return ", ".join(kind.NAME for kind in KINDS)
