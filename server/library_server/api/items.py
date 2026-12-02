"""Items: search and list, read, create, update, change type (also of an unsaved form), automatic values, files and covers."""
import shutil

from fastapi import APIRouter, Depends, HTTPException, Query
from fastapi.responses import FileResponse, Response

from library_server import catalog
from library_server import ai_client as classifier
from library_server import config
from library_server.library import items as lib
from library_server.filetypes import pdf as pdfutil
from library_server.library import search
from library_server import security
from library_server.library import storage
from library_server import udc
from library_server.db import get_conn, now
from library_server.api.common import AutoValuesIn, AutofillIn, ConvertIn, CreateItem, TypeChangeIn, UpdateItem, _att_path, _candidates, _cover_path, _dups_for, _fit, _item, _item_error, _item_row, _lookup, _main_att, _read_sidecar, _rename_files, _sidecar, _tmp_pdf

router = APIRouter(prefix="/api")


@router.get("/items")
def list_items(q: str = "", field: str = "all", regex: bool = False, case: bool = False, whole: bool = False,
               udc_code: str | None = Query(None, alias="udc"), include_desc: bool = True,
               type: str | None = None, year_from: int | None = None, year_to: int | None = None,
               language: str | None = None, sort: str = "title", order: str = "asc", limit: int = 2000,
               udc_q: str = "", udc_exact: bool = False, udc_cancelled: bool = False,
               text_exact: bool | None = None, fields: str = "",
               user=Depends(security.current_user), conn=Depends(get_conn)):
    """Two ways of searching:
    - app v0.2+: `udc_q` (+ udc_exact, udc_cancelled) and `q` with `text_exact` (true/false) and `fields`
      (comma-separated; empty = all). See search.py.
    - older apps: `udc` (a tree node and its descendants) and `q` with field/regex/case/whole.
    Both can be mixed with the type/year/language filters and udc=none (unclassified)."""
    sql, args = ["SELECT id FROM items WHERE deleted_at IS NULL"], []
    if type:
        sql.append("AND item_type=?")
        args.append(type)
    if year_from is not None:
        sql.append("AND year>=?")
        args.append(year_from)
    if year_to is not None:
        sql.append("AND year<=?")
        args.append(year_to)
    if language:
        sql.append("AND language=?")
        args.append(lib.norm_language(language) or language.lower())
    if udc_code == "none":
        sql.append("AND id NOT IN (SELECT item_id FROM item_udc_nodes)")
    elif udc_code:
        nodes = udc.descendants(conn, udc_code) if include_desc else {udc_code}
        sql.append("AND id IN (SELECT item_id FROM item_udc_nodes WHERE node_code IN "
                   f"({','.join('?' * len(nodes))}))")
        args.extend(sorted(nodes))
    ids = [r[0] for r in conn.execute(" ".join(sql), args)]
    items = lib.load_items(conn, ids, light=True)
    if udc_q.strip():
        keep = search.udc_filter(conn, udc_q, exact=udc_exact, include_cancelled=udc_cancelled)
        kept = []
        for it in items:
            spans = keep(it)
            if spans is not None:
                if spans:
                    it.setdefault("matches", {})["udc"] = spans
                kept.append(it)
        items = kept
    if q.strip() and text_exact is not None:
        wanted = [f.strip() for f in fields.split(",") if f.strip() and f.strip() != "all"]
        items = lib.run_smart_search(conn, items, search.smart_text_matcher(q, exact=text_exact), wanted)
    elif q.strip():
        try:
            matcher = lib.build_matcher(q, regex=regex, case=case, whole=whole)
        except lib.SearchError as e:
            raise HTTPException(400, str(e))
        items = lib.run_search(conn, items, matcher, field)
    lib.sort_items(items, sort, order != "desc")
    return {"total": len(items), "items": items[:limit]}


@router.get("/items/{item_id}")
def get_item(item_id: int, user=Depends(security.current_user), conn=Depends(get_conn)):
    _item_row(conn, item_id)
    return _item(conn, item_id)


@router.post("/items", status_code=201)
def create_item(body: CreateItem, user=Depends(security.require_editor), conn=Depends(get_conn)):
    tmp = _tmp_pdf(body.temp_id)
    side = _read_sidecar(body.temp_id)
    dups = _dups_for(conn, side["sha256"], body.item)
    if body.duplicate_action == "check" and dups:
        raise HTTPException(409, {"message": "This looks like a duplicate.", "duplicates": dups})
    data = body.item.model_dump()
    cover = min(max(body.cover_page, 1), side["pages"] or 1)

    if body.duplicate_action == "replace":
        if body.replace_id is None:
            raise HTTPException(422, "Choose which item to replace.")
        old = _item_row(conn, body.replace_id, include_deleted=True)
        try:
            item_id = lib.save_item(conn, user["id"], data, old["id"])
        except lib.ItemError as e:
            conn.rollback()
            raise _item_error(e)
        main = conn.execute("SELECT * FROM attachments WHERE item_id=? AND role='main'", (old["id"],)).fetchone()
        if old["deleted_at"]:   # bring the item (and its files) back from the trash
            for att in conn.execute("SELECT * FROM attachments WHERE item_id=? AND deleted_at IS NULL",
                                    (old["id"],)).fetchall():
                src = config.TRASH_DIR / att["filename"]
                if src.exists():
                    shutil.move(str(src), config.LIBRARY_DIR / att["filename"])
            conn.execute("UPDATE items SET deleted_at=NULL WHERE id=?", (old["id"],))
        name = main["filename"] if main else f"{old['citekey']}.pdf"
        dest = config.LIBRARY_DIR / name
        dest.unlink(missing_ok=True)
        shutil.move(str(tmp), dest)
        conn.execute("DELETE FROM attachments WHERE item_id=? AND role='main'", (old["id"],))
        conn.execute("INSERT INTO attachments(item_id, role, filename, sha256, size, mime, pages, cover_page, "
                     "added_at, added_by) VALUES (?,'main',?,?,?,'application/pdf',?,?,?,?)",
                     (old["id"], name, side["sha256"], side["size"], side["pages"], cover, now(), user["id"]))
        pdfutil.save_cover(dest, _cover_path(old["id"]), cover)
        conn.commit()
        _sidecar(body.temp_id).unlink(missing_ok=True)
        classifier.learn(conn, old["id"])
        return _item(conn, old["id"])

    try:
        item_id = lib.save_item(conn, user["id"], data)
    except lib.ItemError as e:
        conn.rollback()
        raise _item_error(e)
    dest = None
    try:
        dest = storage.add_main_file(conn, item_id, tmp, sha256=side["sha256"], size=side["size"],
                                     pages=side["pages"], cover_page=cover, user_id=user["id"])
        conn.commit()
    except Exception:
        conn.rollback()
        if dest is not None:
            storage.undo_main_file(dest, tmp, copy=False)
        raise
    _sidecar(body.temp_id).unlink(missing_ok=True)
    classifier.learn(conn, item_id)
    return _item(conn, item_id)


@router.put("/items/{item_id}")
def update_item(item_id: int, body: UpdateItem, user=Depends(security.require_editor), conn=Depends(get_conn)):
    row = _item_row(conn, item_id)
    data = body.model_dump(exclude={"cover_page", "regen_citekey"})
    try:
        lib.save_item(conn, user["id"], data, item_id)
    except lib.ItemError as e:
        conn.rollback()
        raise _item_error(e)
    if body.regen_citekey:
        key = lib.citekey_for(conn, item_id)
        if key != row["citekey"]:
            conn.execute("UPDATE items SET citekey=? WHERE id=?", (key, item_id))
            _rename_files(conn, item_id, key, row["deleted_at"])
    main = conn.execute("SELECT * FROM attachments WHERE item_id=? AND role='main'", (item_id,)).fetchone()
    new_cover = None
    if main and body.cover_page and body.cover_page != main["cover_page"]:
        new_cover = min(max(body.cover_page, 1), main["pages"] or 1)
        conn.execute("UPDATE attachments SET cover_page=? WHERE id=?", (new_cover, main["id"]))
    conn.commit()
    if new_cover:
        pdfutil.save_cover(_att_path(main, None), _cover_path(item_id), new_cover)
    classifier.learn(conn, item_id)
    return _item(conn, item_id)


@router.post("/items/{item_id}/type")
def change_item_type(item_id: int, body: TypeChangeIn, user=Depends(security.require_editor),
                     conn=Depends(get_conn)):
    """Convert a stored item to another type (dry_run: only report what would move or go to Extra)."""
    _item_row(conn, item_id)
    try:
        report = lib.change_type(conn, user["id"], item_id, body.item_type, dry_run=body.dry_run)
    except lib.ItemError as e:
        conn.rollback()
        raise _item_error(e)
    if body.dry_run:
        return {"report": report}
    conn.commit()
    return {"report": report, "item": _item(conn, item_id)}


@router.post("/items/{item_id}/autofill")
def autofill_item(item_id: int, body: AutofillIn, user=Depends(security.require_editor), conn=Depends(get_conn)):
    """Look up an identifier for a stored item. Confirmed values are never overwritten: differing values come
    back as suggestions."""
    row = _item_row(conn, item_id)
    item = _item(conn, item_id)

    def val(code):
        return item["fields"].get(code, {}).get("value")

    cands = _candidates(body.doi or val("DOI"), body.isbn or val("ISBN"), body.arxiv)
    found, source, _ = _lookup(cands)
    fitted = _fit(catalog.get(conn), row["item_type"], found, source)
    fitted["fields"].pop("extra", None)   # never rewrite Extra automatically
    try:
        suggestions = lib.apply_auto(conn, item_id, fitted["fields"])
    except lib.ItemError as e:
        conn.rollback()
        raise _item_error(e)
    conn.commit()
    return {"item": _item(conn, item_id), "suggestions": suggestions, "source": source}


@router.post("/items/{item_id}/auto")
def auto_values(item_id: int, body: AutoValuesIn, user=Depends(security.require_editor), conn=Depends(get_conn)):
    """Values from an automatic process (extraction, classifier). Same rules as autofill."""
    _item_row(conn, item_id)
    try:
        suggestions = lib.apply_auto(conn, item_id, body.fields)
        if body.udc:
            s = lib.set_udc_auto(conn, item_id, str(body.udc.get("notation") or "").strip(),
                                 body.udc.get("source") or "", body.udc.get("confidence"))
            if s:
                suggestions.append({"field": "udc", **s})
    except lib.ItemError as e:
        conn.rollback()
        raise _item_error(e)
    conn.commit()
    return {"item": _item(conn, item_id), "suggestions": suggestions}


@router.get("/items/{item_id}/file")
def item_file(item_id: int, user=Depends(security.current_user), conn=Depends(get_conn)):
    row = _item_row(conn, item_id)
    att = _main_att(conn, item_id)
    path = _att_path(att, row["deleted_at"])
    if not path.exists():
        raise HTTPException(404, "The PDF is missing on the server.")
    return FileResponse(path, media_type=att["mime"], filename=att["filename"])


@router.get("/items/{item_id}/cover")
def item_cover(item_id: int, user=Depends(security.current_user), conn=Depends(get_conn)):
    row = _item_row(conn, item_id, include_deleted=True)
    cover = _cover_path(item_id)
    if not cover.exists():
        att = _main_att(conn, item_id)
        pdfutil.save_cover(_att_path(att, row["deleted_at"]), cover, att["cover_page"] or 1)
    return FileResponse(cover, media_type="image/jpeg", headers={"Cache-Control": "private, max-age=86400"})


@router.get("/items/{item_id}/page/{page}")
def item_page(item_id: int, page: int, w: int = 420, user=Depends(security.current_user), conn=Depends(get_conn)):
    row = _item_row(conn, item_id)
    att = _main_att(conn, item_id)
    return Response(pdfutil.render_page_jpeg(_att_path(att, row["deleted_at"]), page, min(max(w, 100), 1200)),
                    media_type="image/jpeg")


@router.post("/convert-type")
def convert_type(body: ConvertIn, user=Depends(security.current_user), conn=Depends(get_conn)):
    """Move a form's values to another item type (nothing is saved). report says what moved and what went
    to Extra, so the app can warn before the person saves."""
    cat = catalog.get(conn)
    for t in (body.from_type, body.to_type):
        if t not in cat.types:
            raise HTTPException(422, f"Unknown item type '{t}'.")
    fields = {}
    for code, v in body.fields.items():
        obj = dict(v) if isinstance(v, dict) else {"value": v, "source": "manual", "confidence": None}
        if str(obj.get("value") or "").strip():
            fields[code] = obj
    creators = [{"last_name": "", "first_name": "", "field_mode": 0, "source": "manual", "confidence": None,
                 **c} for c in body.creators]
    return catalog.convert(cat, body.from_type, body.to_type, fields, creators)
