"""The library server (see server/README.md). Start it with  python -m library_server  (scripts\\run_server.bat).

udc_core (the UDC notation and syntax shared with the AI service) lives in shared/python; it is added to the
import path here, so the server works from the server folder without setting PYTHONPATH."""
import sys
from pathlib import Path

_SHARED = Path(__file__).resolve().parents[2] / "shared" / "python"
if _SHARED.is_dir() and str(_SHARED) not in sys.path:
    sys.path.append(str(_SHARED))
