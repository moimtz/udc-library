"""Request models and helpers shared by the routes of the library API."""
import gzip
import hashlib
import json
import re
import uuid
from pathlib import Path
from typing import Any

from fastapi import File, HTTPException, Request, UploadFile
from fastapi.responses import Response
from pydantic import BaseModel, Field

from library_server import catalog
from library_server import ai_client as classifier
from library_server import config
from library_server.library import items as lib
from library_server.library import lookup
from library_server import filetypes
from library_server.filetypes import pdf as pdfutil
from library_server.library import search
from library_server.library import storage
from library_server import udc


TEMP_RE = re.compile(r"^[0-9a-f]{32}$")


SUPP_RE = re.compile(r"_s(\d+)\.pdf$")


LOOKUP_CONFIDENCE = 0.9      # values from Crossref / Open Library / arXiv


PDFMETA_CONFIDENCE = 0.3     # title/author from the PDF's info dictionary


class ItemIn(BaseModel):
    """fields: {code: "text" | {value, source, confidence}}; creators: [{creator_type, last_name, first_name,
    field_mode, source?, confidence?}]; tags: ["name" | {name, source}]; udc: ["notation" | {notation, source}]."""
    item_type: str
    fields: dict[str, Any] = Field(default_factory=dict)
    creators: list[dict[str, Any]] = Field(default_factory=list)
    tags: list[Any] = Field(default_factory=list)
    udc: list[Any] = Field(default_factory=list)


class CreateItem(BaseModel):
    temp_id: str
    item: ItemIn
    cover_page: int = 1
    duplicate_action: str = "check"  # check | keep_both | replace
    replace_id: int | None = None


class UpdateItem(ItemIn):
    cover_page: int | None = None
    regen_citekey: bool = False


class AutofillIn(BaseModel):
    temp_id: str | None = None
    doi: str | None = None
    isbn: str | None = None
    arxiv: str | None = None
    item_type: str | None = None   # the form's current type, used when the lookup's type is not available


class ConvertIn(BaseModel):
    from_type: str
    to_type: str
    fields: dict[str, Any] = Field(default_factory=dict)
    creators: list[dict[str, Any]] = Field(default_factory=list)


class TypeChangeIn(BaseModel):
    item_type: str
    dry_run: bool = False


class AttachmentIn(BaseModel):
    temp_id: str
    label: str


class AttachmentPatch(BaseModel):
    label: str | None = None


class OrderIn(BaseModel):
    ids: list[int]


class NoteIn(BaseModel):
    body: str


class AnalyzeIn(BaseModel):
    item_type: str | None = None   # fit the values to this type (the edit form's); None = the detected type


class AutoValuesIn(BaseModel):
    """Values from an automatic source for a stored item: {code: {value, source, confidence}}."""
    fields: dict[str, dict[str, Any]] = Field(default_factory=dict)
    udc: dict[str, Any] | None = None   # {notation, source, confidence}


def _item_row(conn, item_id: int, include_deleted: bool = False):
    row = conn.execute("SELECT * FROM items WHERE id=?", (item_id,)).fetchone()
    if not row or (row["deleted_at"] and not include_deleted):
        raise HTTPException(404, "Item not found.")
    return row


def _item(conn, item_id: int) -> dict:
    return lib.load_item(conn, item_id)


def _att_path(att, item_deleted) -> Path:
    in_trash = bool(att["deleted_at"]) or bool(item_deleted)
    return (config.TRASH_DIR if in_trash else config.LIBRARY_DIR) / att["filename"]


def _main_att(conn, item_id: int):
    att = conn.execute("SELECT * FROM attachments WHERE item_id=? AND role='main'", (item_id,)).fetchone()
    if att is None:
        raise HTTPException(404, "This item has no main file.")
    return att


def _cover_path(item_id: int) -> Path:
    return storage.cover_path(item_id)


def _tmp_pdf(temp_id: str) -> Path:
    if not TEMP_RE.match(temp_id or ""):
        raise HTTPException(400, "Invalid upload id.")
    return config.TMP_DIR / f"{temp_id}.pdf"


def _sidecar(temp_id: str) -> Path:
    return config.TMP_DIR / f"{temp_id}.json"


def _read_sidecar(temp_id: str) -> dict:
    p = _sidecar(temp_id)
    if not _tmp_pdf(temp_id).exists() or not p.exists():
        raise HTTPException(404, "The upload expired. Select the file again.")
    return json.loads(p.read_text(encoding="utf-8"))


def _used_bytes(conn) -> int:
    return storage.used_bytes(conn)


def _item_error(e: lib.ItemError):
    return HTTPException(422, str(e))


def _first_creator(item: ItemIn) -> str:
    for c in item.creators:
        if (c.get("last_name") or c.get("first_name") or "").strip():
            return (c.get("last_name") or c.get("first_name")).strip()
    return ""


def _title_of(conn, item: ItemIn) -> str:
    cat = catalog.get(conn)
    v = item.fields.get(lib.title_field(cat, item.item_type)) if item.item_type in cat.types else None
    return (v.get("value") if isinstance(v, dict) else v) or ""


def _value(item: ItemIn, code: str) -> str:
    v = item.fields.get(code)
    return ((v.get("value") if isinstance(v, dict) else v) or "").strip()


def _dups_for(conn, sha, item: ItemIn, exclude_id=None):
    year = None
    if d := lib.parse_date(_value(item, "date")):
        year = int(d[:4]) or None
    doi = _value(item, "DOI") or lib.extra_vars(_value(item, "extra")).get("doi")
    return lib.find_duplicates(conn, sha256=sha, doi=doi, isbn=_value(item, "ISBN"), title=_title_of(conn, item),
                               year=year, first_creator=_first_creator(item), exclude_id=exclude_id)


def _store_upload(file: UploadFile, conn) -> tuple[str, Path, str, int]:
    """Save an uploaded PDF to tmp; returns (temp_id, path, sha256, size)."""
    temp_id = uuid.uuid4().hex
    dest = _tmp_pdf(temp_id)
    sha, size = hashlib.sha256(), 0
    try:
        with dest.open("wb") as out:
            head = file.file.read(5)
            if filetypes.detect(head) is None:   # filetypes/: the kinds of file the library accepts
                raise HTTPException(422, f"Only these kinds of file can be added: {filetypes.supported_names()}.")
            out.write(head)
            sha.update(head)
            size = len(head)
            while chunk := file.file.read(1024 * 1024):
                out.write(chunk)
                sha.update(chunk)
                size += len(chunk)
        if _used_bytes(conn) + size > config.MAX_BYTES:
            gb = config.MAX_STORAGE_GB
            raise HTTPException(507, f"Storage limit reached ({gb:g} GB). Delete items or raise BUDC_MAX_STORAGE_GB.")
    except Exception:
        dest.unlink(missing_ok=True)
        raise
    return temp_id, dest, sha.hexdigest(), size


def _rename_files(conn, item_id: int, citekey: str, item_deleted) -> None:
    """Attachment files follow the citekey: citekey.pdf, citekey_s1.pdf, ..."""
    for att in conn.execute("SELECT * FROM attachments WHERE item_id=?", (item_id,)).fetchall():
        if att["role"] == "main":
            new = f"{citekey}.pdf"
        else:
            m = SUPP_RE.search(att["filename"])
            new = f"{citekey}_s{m.group(1) if m else att['id']}.pdf"
        if new == att["filename"]:
            continue
        src = _att_path(att, item_deleted)
        dst = src.with_name(new)
        if src.exists():
            src.rename(dst)
        conn.execute("UPDATE attachments SET filename=? WHERE id=?", (new, att["id"]))


def _auto_fields(values: dict[str, str], source: str, confidence: float) -> dict[str, dict]:
    return {k: {"value": v, "source": source, "confidence": confidence} for k, v in values.items() if v}


def _gzip_json(request: Request, payload) -> Response:
    body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    # The full tree is ~10 MB of JSON; gzip cuts it ~10x (Dart's HttpClient decompresses it).
    # Only here: compressing PDFs would hide Content-Length (download progress).
    if "gzip" in request.headers.get("accept-encoding", ""):
        return Response(gzip.compress(body, 6), media_type="application/json",
                        headers={"Content-Encoding": "gzip", "Vary": "Accept-Encoding"})
    return Response(body, media_type="application/json")


def _lookup(cands: list[tuple[str, str]]) -> tuple[dict, str, str]:
    last_error = None
    for kind, value in cands:
        try:
            if kind == "doi":
                found = lookup.lookup_doi(lib.norm_doi(value))
                source = "crossref"
            elif kind == "isbn":
                digits = re.sub(r"[^0-9Xx]", "", value).upper()
                if not pdfutil.isbn_valid(digits):
                    continue
                found = lookup.lookup_isbn(pdfutil.isbn10_to_13(digits) if len(digits) == 10 else digits)
                source = "openlibrary"
            else:
                found = lookup.lookup_arxiv(re.sub(r"(?i)^arxiv:\s*", "", value))
                source = "arxiv"
        except lookup.LookupFailed as e:
            last_error = str(e)
            continue
        if found:
            return found, source, f"{kind}:{value}"
    if last_error:
        raise HTTPException(502, last_error)
    raise HTTPException(404, "The identifiers found are not in Crossref, Open Library or arXiv.")


def _candidates(doi=None, isbn=None, arxiv=None, temp_id=None) -> list[tuple[str, str]]:
    cands = [(k, v.strip()) for k, v in (("doi", doi), ("isbn", isbn), ("arxiv", arxiv)) if v and v.strip()]
    if not cands and temp_id:
        ids = _read_sidecar(temp_id)["identifiers"]
        cands = [("doi", v) for v in ids["doi"]] + [("isbn", v) for v in ids["isbn"]] + \
                [("arxiv", v) for v in ids["arxiv"]]
    if not cands:
        raise HTTPException(404, "No DOI, ISBN or arXiv ID found in the PDF. Type one in the form and try again.")
    return cands


def _fit(cat, item_type: str, found: dict, source: str) -> dict:
    fields, extra = lib.fit_to_type(cat, item_type, found["fields"])
    out = _auto_fields(fields, source, LOOKUP_CONFIDENCE)
    if extra:
        out["extra"] = {"value": "\n".join(extra), "source": source, "confidence": LOOKUP_CONFIDENCE}
    creators = []
    for c in found["creators"]:
        ct = c["creator_type"]
        if not cat.allows_creator(item_type, ct):
            ct = "contributor" if cat.allows_creator(item_type, "contributor") else cat.primary_creator(item_type)
        creators.append({**c, "creator_type": ct, "source": source, "confidence": LOOKUP_CONFIDENCE})
    return {"fields": out, "creators": creators,
            "tags": [{"name": t, "source": source} for t in found.get("tags", []) if t]}


def _submit_analysis(path: Path, name: str, item_type: str | None) -> dict:
    try:
        return {"job": classifier.submit(path, name, {"filename": name, "item_type": item_type})}
    except classifier.Unavailable as e:
        raise HTTPException(503, str(e))


def _att_row(conn, att_id: int):
    att = conn.execute("SELECT a.*, i.deleted_at AS item_deleted FROM attachments a JOIN items i ON i.id=a.item_id "
                       "WHERE a.id=?", (att_id,)).fetchone()
    if att is None:
        raise HTTPException(404, "File not found.")
    return att
