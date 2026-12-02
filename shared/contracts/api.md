# Library server API

The app (`client/app/lib/core/api.dart`) talks to the server (`server/library_server/api/`) over HTTP, inside
Tailscale. Every route is under `/api`. Every route except `/api/health` and `/api/auth/login` needs the session
token in a header: `Authorization: Bearer <token>`.

Roles:
- `viewer` reads.
- `editor` adds, edits and deletes.
- `admin` also manages users.

Errors come back as `{"detail": "<message in English>"}`. The app translates the messages it knows; they are
listed in `client/app/lib/core/l10n_es.dart`.

Each group of routes is one module in `server/library_server/api/`. To add a group, write `<module>.py` with a
`router` and add it to `ROUTERS` in `api/__init__.py`.

| Module | Routes |
|---|---|
| (app.py) | `GET /health` returns `{ok, name, version}` |
| `users` | `POST /auth/login`, `POST /auth/logout`, `GET /auth/me`; `GET`/`POST /users`, `PATCH`/`DELETE /users/{id}` (admin) |
| `meta` | `GET /schema?lang=` (Zotero types, their fields in Zotero's order, creator roles), `GET /stats` (storage used and limit) |
| `udc_tree` | `GET /udc/tree` (the whole tree, gzip), `GET /udc/node?code=` (notes, ancestors, See also, `replaces`, `earlier`), `GET /udc/cancelled?code=`, `GET /udc/cancelled-index`, `GET /udc/check?udc=` (before saving: syntax errors with their position, and cancelled parts) |
| `uploads` | `POST /uploads` (multipart; returns `temp_id`, hash, pages, metadata found, possible duplicates), `GET /uploads/{temp_id}/page/{n}` (page preview), `POST /autofill` (DOI / ISBN / arXiv) |
| `analyze` | `GET /classifier` (is the AI service running?), `POST /uploads/{temp_id}/analyze`, `POST /items/{id}/analyze` (both queue a job: `{job}`), `GET /analyze/{job}` (status, then the values as form values) |
| `items` | `GET /items` (search, see below), `GET /items/{id}`, `POST /items` (commit an upload; `duplicate_action` = `check` / `keep_both` / `replace`), `PUT /items/{id}`, `POST /items/{id}/type`, `POST /convert-type` (an unsaved form), `POST /items/{id}/autofill`, `POST /items/{id}/auto`, `GET /items/{id}/file`, `/cover`, `/page/{n}` |
| `attachments` | `POST /items/{id}/attachments`, `PATCH`/`DELETE /attachments/{id}`, `POST /attachments/{id}/restore`, `PUT /items/{id}/attachments/order`, `GET /attachments/{id}/file` |
| `notes` | `POST /items/{id}/notes`, `PUT`/`DELETE /notes/{id}` |
| `trash` | `DELETE /items/{id}` (to the trash), `GET /trash`, `POST /trash/{id}/restore`, `DELETE /trash/{id}` (for good) |

## An item

```json
{"id": 7, "citekey": "garciaIntroduccionTeoriaConjuntos1998", "item_type": "book",
 "fields": {"title": {"value": "...", "source": "manual", "confidence": null, "confirmed": true}},
 "creators": [{"creator_type": "author", "last_name": "García", "first_name": "Ana", "field_mode": 0, "source": "manual"}],
 "tags": [...], "udc": [{"notation": "510.22", "source": "manual", "confirmed": true}],
 "attachments": [...], "notes": [...],
 "title": "...", "creators_text": "...", "year": 1998, "udc_text": "510.22", "main": "5"}
```

When saving, a field can be sent as plain text (it counts as `manual`) or as an object with its source.
Automatic values never overwrite confirmed ones: they come back in `suggestions` instead.

## Search (`GET /items`)

| Parameter | Meaning |
|---|---|
| `udc_q` | UDC number: subdivisions and combinations included; `004.8:61` means both parts (the app checks its syntax before sending it) |
| `udc_exact`, `udc_cancelled` | match the exact number (`*` and `?` wildcards); include items classified with cancelled numbers whose replacement falls under the one searched |
| `q`, `fields`, `text_exact` | text: words in any order, `"phrase"`, `a \| b` / `OR`, `AND`, `-word`, `*` / `?` wildcards; an ISBN matches with or without hyphens; `fields` = comma-separated field codes (empty = all) |
| `type`, `year_from`, `year_to`, `language`, `sort` (`title` / `author` / `year` / `added`), `order`, `limit` | filters and order |

The search logic lives in `server/library_server/library/search.py`. The UDC syntax rules live in
`shared/python/udc_core/syntax.py`.
