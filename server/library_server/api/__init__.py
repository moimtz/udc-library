"""The library API (FastAPI routers), one module per topic. app.py includes every router listed here.

To add a topic: create api/<topic>.py with `router = APIRouter(prefix="/api")` and its routes, and add it below.
Shared request models and helpers live in api/common.py; the library logic itself lives in library/, catalog/,
udc/ and filetypes/ (the API only translates HTTP to those calls)."""
from library_server.api import (analyze, attachments, items, meta, notes, trash, udc_tree, uploads,
                                users)

ROUTERS = [users.router, meta.router, udc_tree.router, uploads.router, analyze.router, items.router,
           attachments.router, notes.router, trash.router]
