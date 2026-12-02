"""Analysis by the AI service (the app's "Analyze" button)."""
from fastapi import APIRouter, Depends, HTTPException

from library_server import catalog
from library_server import ai_client as classifier
from library_server import security
from library_server.db import get_conn
from library_server.api.common import AnalyzeIn, _att_path, _item_row, _main_att, _read_sidecar, _submit_analysis, _tmp_pdf

router = APIRouter(prefix="/api")


@router.get("/classifier")
def classifier_status(user=Depends(security.current_user)):
    """{available, loading, queue}: the app enables Analyze only while the classifier is running."""
    return classifier.status()


@router.post("/uploads/{temp_id}/analyze", status_code=202)
def analyze_upload(temp_id: str, body: AnalyzeIn = AnalyzeIn(), user=Depends(security.require_editor)):
    """Queue the analysis of an uploaded PDF (metadata + UDC). Poll GET /analyze/{job}."""
    side = _read_sidecar(temp_id)
    return _submit_analysis(_tmp_pdf(temp_id), side.get("name") or "document.pdf", body.item_type)


@router.post("/items/{item_id}/analyze", status_code=202)
def analyze_item(item_id: int, body: AnalyzeIn = AnalyzeIn(), user=Depends(security.require_editor),
                 conn=Depends(get_conn)):
    row = _item_row(conn, item_id)
    att = _main_att(conn, item_id)
    if att is None:
        raise HTTPException(404, "This item has no PDF to analyse.")
    return _submit_analysis(_att_path(att, row["deleted_at"]), att["filename"], body.item_type or row["item_type"])


@router.get("/analyze/{job_id}")
def analyze_result(job_id: str, user=Depends(security.require_editor), conn=Depends(get_conn)):
    """{status: queued|running|done|error, position}; when done, the values for the form (see
    classifier.to_form). Nothing is saved: the person accepts the values by saving the form."""
    try:
        j = classifier.job(job_id)
    except classifier.UnknownJob:
        raise HTTPException(404, "This analysis is no longer available. Run it again.")
    except classifier.Unavailable as e:
        raise HTTPException(503, str(e))
    out = {"status": j["status"], "position": j.get("position", 0), "loading": bool(j.get("loading"))}
    if j["status"] == "error":
        out["error"] = j.get("error") or "unknown error"
    elif j["status"] == "done":
        meta = j.get("meta") or {}
        out.update(classifier.to_form(catalog.get(conn), j["result"], meta.get("filename"), meta.get("item_type")))
    return out
