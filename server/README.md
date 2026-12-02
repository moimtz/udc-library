# server/

The library server: FastAPI + SQLite. It stores the files and their Zotero-style records and runs the search;
the app talks to it over Tailscale. Install, deploy and day-to-day running: `docs/guide.md`.
The HTTP API: `shared/contracts/api.md`.

```
server/
├── library_server/          the package (python -m library_server ...)
│   ├── __main__.py          commands: serve (default), create-admin, import-udc, bulk-import
│   ├── app.py               the FastAPI app: mounts api.ROUTERS, /api/health, VERSION
│   ├── config.py            settings; every one can be overridden with a BUDC_* environment variable
│   ├── db.py                SQLite schema and migrations
│   ├── security.py          PBKDF2 passwords, session tokens, roles
│   ├── maintenance.py       every 6 h: trash purge, tmp clean-up, daily backup
│   ├── text.py              accent folding, matching, highlighting
│   ├── ai_client.py         client of the AI service (shared/contracts/ai_tasks.md)
│   ├── api/                 the HTTP routes, one module per section (see api/__init__.py)
│   │   └── common.py        request models and helpers shared by the routes
│   ├── library/             items (saving with provenance, type change, duplicates), search, storage (files
│   │                        and covers), trash, lookup (DOI / ISBN / arXiv), bulk_import
│   ├── catalog/             the Zotero catalog (synced from shared/data/zotero at start) and coherence
│   │                        (Zotero type vs. UDC form auxiliary)
│   ├── udc/                 the tree in the database, and importer.py (shared/data/udc/udcs-skos.rdf)
│   ├── filetypes/           the kinds of file the library accepts (PDF today), see below
│   └── create_admin.py
├── scripts/                 install_server.bat, run_server.bat, install_autostart.bat/.ps1, migrate_old_layout.ps1
├── tests/                   pytest
├── requirements.txt
└── data/                    database, files, covers, trash, backups (not in git; BUDC_DATA_DIR)
```

The UDC syntax and notation come from `shared/python/udc_core`. `library_server/__init__.py` puts it on the
import path.

## Commands

From the `server` folder, with its virtual environment:

```
.venv\Scripts\python.exe -m library_server                 # serve (what scripts\run_server.bat runs)
.venv\Scripts\python.exe -m library_server create-admin    # create or reset an admin
.venv\Scripts\python.exe -m library_server import-udc      # (re)load the UDC tree from shared/data/udc
.venv\Scripts\python.exe -m library_server bulk-import plan|load ...   # bulk import (docs/guide.md)
.venv\Scripts\python.exe -m pytest tests -q                # tests (pip install pytest)
```

## Adding a kind of file

`filetypes/__init__.py` lists the kinds in `KINDS`. A kind is a module like `filetypes/pdf.py`. It provides:

- `NAME`;
- `EXTENSIONS`;
- `sniff(head)`: does this start of a file belong to this kind?
- what the library needs from a file: page count, cover, text.

Uploads go through `filetypes.detect()`, so a new kind needs three steps:

1. Write its module.
2. Add it to `KINDS`.
3. Add its extension to `kFileExtensions` in the app (`client/app/lib/core/models.dart`).
