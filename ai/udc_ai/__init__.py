"""The AI service of the library (see ai/README.md).

udc_core (the UDC notation and syntax shared with the library server) lives in shared/python; it is added to
the import path here, so `python -m udc_ai ...` works from the ai folder without setting PYTHONPATH."""
import sys
from pathlib import Path

_SHARED = Path(__file__).resolve().parents[2] / "shared" / "python"
if _SHARED.is_dir() and str(_SHARED) not in sys.path:
    sys.path.append(str(_SHARED))
