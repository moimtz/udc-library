"""UDC tree for the app: nodes, class information, cancelled notations and the check before saving."""
from fastapi import APIRouter, Depends, HTTPException, Query, Request

from library_server import catalog
from library_server.catalog import coherence
from library_server import security
from library_server import udc
from udc_core import syntax as udc_syntax
from library_server.db import get_conn
from library_server.api.common import _gzip_json

router = APIRouter(prefix="/api")


@router.get("/udc/tree")
def udc_tree(request: Request, user=Depends(security.current_user), conn=Depends(get_conn)):
    unclassified = conn.execute(
        "SELECT COUNT(*) FROM items WHERE deleted_at IS NULL AND id NOT IN (SELECT item_id FROM item_udc_nodes)"
    ).fetchone()[0]
    return _gzip_json(request, {"nodes": udc.tree_payload(conn), "unclassified": unclassified})


@router.get("/udc/node")
def udc_node(code: str = Query(..., min_length=1), user=Depends(security.current_user), conn=Depends(get_conn)):
    """Notes of one class for the information window. The code goes in the query string
    because notations may contain '/' (e.g. 62-1/-9)."""
    d = udc.node_detail(conn, code)
    if d is None:
        raise HTTPException(404, "Unknown UDC class")
    return d


@router.get("/udc/cancelled")
def udc_cancelled(code: str = Query(..., min_length=1), user=Depends(security.current_user), conn=Depends(get_conn)):
    """A cancelled notation: year, E&C issue, old label and the classes that replace it."""
    d = udc.cancelled_detail(conn, code)
    if not d:
        raise HTTPException(404, "Not a cancelled UDC notation")
    return {"code": code, "cancellations": d, "exists": conn.execute(
        "SELECT 1 FROM udc_nodes WHERE code=?", (code,)).fetchone() is not None}


@router.get("/udc/cancelled-index")
def udc_cancelled_index(request: Request, user=Depends(security.current_user), conn=Depends(get_conn)):
    """Cancelled notations that are not in the current tree, for the tree filter (loaded once by the app)."""
    return _gzip_json(request, {"cancelled": udc.cancelled_index(conn)})


@router.get("/udc/check")
def udc_check(udc_text: str = Query(..., alias="udc"), item_type: str = "", extra: str = "",
              user=Depends(security.current_user), conn=Depends(get_conn)):
    """Warnings for a UDC string before saving: syntax errors (udc_syntax.py), components that are cancelled
    notations and, with item_type, a mismatch between the type and the form auxiliary (coherence.py).
    Several notations: 'A ; B'; syntax offsets refer to the whole string."""
    form = []
    if item_type in catalog.get(conn).types:
        form = coherence.check(conn, item_type, [n.strip() for n in udc_text.split(";")], extra)
    syntax, pos = [], 0
    for part in udc_text.split(";"):
        err = udc_syntax.check(part)
        if err:
            syntax.append({**err, "start": err["start"] + pos, "end": err["end"] + pos, "notation": part.strip()})
        pos += len(part) + 1
    return {"cancelled": udc.find_cancelled(conn, udc_text), "form": form, "syntax": syntax}
