"""Uploading a file before adding it, page images of the upload, and looking up its record (Crossref / Open Library / arXiv)."""
import json

from fastapi import APIRouter, Depends, File, HTTPException, UploadFile
from fastapi.responses import Response

from library_server import catalog
from library_server.library import items as lib
from library_server.filetypes import pdf as pdfutil
from library_server import security
from library_server.db import get_conn
from library_server.api.common import AutofillIn, PDFMETA_CONFIDENCE, _auto_fields, _candidates, _fit, _lookup, _sidecar, _store_upload, _tmp_pdf

router = APIRouter(prefix="/api")


@router.post("/uploads")
def upload(file: UploadFile = File(...), user=Depends(security.require_editor), conn=Depends(get_conn)):
    temp_id, dest, digest, size = _store_upload(file, conn)
    try:
        pages = pdfutil.page_count(dest)
        guess = pdfutil.embedded_metadata(dest)
        ids = pdfutil.find_identifiers(pdfutil.extract_text(dest))
    except pdfutil.PdfError as e:
        dest.unlink(missing_ok=True)
        raise HTTPException(422, str(e))
    first = guess["creators"][0]["last_name"] if guess["creators"] else ""
    dups = lib.find_duplicates(conn, sha256=digest, doi=(ids["doi"] or [None])[0],
                               isbn=(ids["isbn"] or [None])[0], title=guess["title"], first_creator=first)
    _sidecar(temp_id).write_text(json.dumps(
        {"sha256": digest, "size": size, "pages": pages, "name": file.filename, "identifiers": ids}), encoding="utf-8")
    fields = _auto_fields({"title": guess["title"]}, "pdfmeta", PDFMETA_CONFIDENCE)
    creators = [{**c, "source": "pdfmeta", "confidence": PDFMETA_CONFIDENCE} for c in guess["creators"]]
    return {"temp_id": temp_id, "filename": file.filename, "size": size, "sha256": digest, "pages": pages,
            "guess": {"fields": fields, "creators": creators}, "identifiers": ids, "duplicates": dups}


@router.get("/uploads/{temp_id}/page/{page}")
def upload_page(temp_id: str, page: int, w: int = 420, user=Depends(security.current_user)):
    path = _tmp_pdf(temp_id)
    if not path.exists():
        raise HTTPException(404, "The upload expired.")
    return Response(pdfutil.render_page_jpeg(path, page, min(max(w, 100), 1200)), media_type="image/jpeg")


@router.post("/autofill")
def autofill(body: AutofillIn, user=Depends(security.require_editor), conn=Depends(get_conn)):
    """Look up a DOI / ISBN / arXiv ID (given, or found in the uploaded PDF) for the add form. Values come back
    fitted to the item type, each with its source; the person accepts them by saving the form."""
    cat = catalog.get(conn)
    found, source, ident = _lookup(_candidates(body.doi, body.isbn, body.arxiv, body.temp_id))
    t = found.get("item_type")
    item_type = t if t in cat.types and cat.types[t]["enabled"] else (body.item_type or "book")
    if item_type not in cat.types:
        raise HTTPException(422, f"Unknown item type '{item_type}'.")
    kind, _, value = ident.partition(":")
    return {"identifier": {"type": kind, "value": value}, "source": source, "item_type": item_type,
            "suggested_type": t, **_fit(cat, item_type, found, source)}
