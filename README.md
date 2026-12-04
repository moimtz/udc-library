# UDC Library

A self-hosted library for PDF documents (books, theses, articles, patents, standards, music scores and grey literature), organised with the **Universal Decimal Classification (UDC)**.

The project has four parts, each in its own folder, that talk to each other through small documented contracts:

1. **`server/`**: a Python server that stores the files and their bibliographic records and runs the search.
2. **`client/`**: a Flutter app for Windows and Android that browses, searches, adds and opens the files.
3. **`ai/`**: a local AI service that reads a new PDF and proposes its item type, its fields and a full UDC
   notation, using local embeddings, with no LLM and no paid APIs. It is one service with room for more tasks
   and models.
4. **`tools/`**: the utilities that download the UDC from UDC Online and turn it into the RDF the others read.

It is built for personal use and a small group of friends: one shared library, a few user accounts, and access
only through a private Tailscale network.

> **Status (December 2026, v1.1.0):** the server, the app (Windows and Android, English and
> Spanish) and the AI service ("Analyze" button) work end to end. See [Project status](#project-status).

---

## Table of contents

- [What it does](#what-it-does)
- [Design principles](#design-principles)
- [Repository layout](#repository-layout)
- [Architecture](#architecture)
- [Data model](#data-model)
- [Getting started](#getting-started)
- [The UDC data pipeline](#the-udc-data-pipeline)
- [How the AI classifier works](#how-the-ai-classifier-works)
- [Project status](#project-status)
- [Roadmap](#roadmap)
- [Security notes](#security-notes)
- [Licensing and attribution](#licensing-and-attribution)

---

## What it does

**Browse.** The full UDC tree (about 72,000 classes) with [+] boxes and guide lines. Clicking a class searches for it, subdivisions included. The ⓘ icon on a class opens its scope note, application note, "Including" note, combination examples and "See also" links.

**Search.** By UDC number (with its subdivisions and inside combinations: `61` finds `616.1`, `004.8:61` and `61(460)`) and by text, across every bibliographic field or the chosen ones. Options:
- Words in any order, `"exact phrase"`, `a | b` / `OR`, `AND`, `-excluded`, `*` and `?` wildcards; ISBNs match with or without hyphens.
- Accent-insensitive matching by default, so `fisica` finds `Física`.
- Matches are highlighted in the result card.
- Results can be sorted by title, author, year or date added.

**Read.** Each result expands into a Zotero-style record with the cover image and a breakdown of its UDC number (each part with its meaning). Buttons: **Open** (downloads the file and opens it in the system PDF viewer), **Edit fields**, **Keep offline** and **Delete**. Deleted items go to a trash bin that is purged after 30 days.

**Add.** "Add files" opens one dialog per selected PDF, with a queue counter ("2 of 5"). In each dialog you can:
- choose which page is used as the cover;
- fill the fields by hand, or press **Fill automatically**. This finds a DOI, ISBN or arXiv ID in the first and last pages and queries Crossref, Open Library or arXiv;
- or press **Analyze**: the AI service proposes the item type, the fields and three UDC notations. What you already typed is never overwritten.

The **Number builder** composes a UDC number by clicking classes in the tree and the signs (`+ / : :: [ ]`); clicks go where the cursor is, in citation order. Under the box, every part of the number is explained, and what is not valid notation (red) or not in the UDC tables (amber) is marked. Its tree search uses the language of the Text box, opens the way to one match at a time and can be limited to some classes with a funnel. Three help windows explain searching the library, searching the tree and how UDC numbers are built, with examples drawn by the app itself.

Duplicates are detected by file hash, DOI, ISBN and similar title/author/year. For each duplicate you choose *Replace*, *Keep both* or *Skip*.

**Offline.** The client keeps a local cache of opened PDFs (2 GB by default, least-recently-used eviction). Files marked "Keep offline" are never evicted. Without a connection, the app shows what is saved on the device.

**Administer.** Admins manage users and roles (admin, editor, viewer). Item types and fields are not edited in the app: they come from Zotero's official schema (see *Data model*).

## Design principles

- **Local and free.** No API keys and no paid services. Crossref, Open Library and arXiv are the only (optional) online lookups. ML models run on CPU by default, or on a GPU when it is free (`DEVICE_MODE` in `ai/config.py`).
- **SQLite is the source of truth.** PDFs are never modified. Metadata lives in the database, with a daily DB backup and a human-readable JSON export per record.
- **Predictable file names.** Files are stored in one flat folder and named with a Zotero-like citation key: first author's surname + three significant title words + year, e.g. `garciaIntroduccionTeoriaConjuntos1998.pdf`. A suffix (`a`, `b`, …) is added on collision.
- **Composite UDC notations are first-class.** A document classified `004.8:61` appears under both `004.8` and `61`.
- **Never invent metadata.** The classifier only fills a field when the value is found in the document. Every field records its `source` and `confidence`, and manual edits always win over catalogue lookups.
- **Any language.** The interface is in English or Spanish (more languages are one table each). The documents can be in any language: the classifier uses a multilingual embedding model and CLDR data.
- **Modular.** Each part has its own folder, its own environment and its own README. The parts meet only through the contracts in `shared/contracts/` and the data in `shared/data/`, so one can change without touching the others.

## Repository layout

```
.
├── README.md                    ← you are here
├── client/                      THE APP (Flutter, Windows + Android)        → client/README.md
│   ├── app/                     the source: pubspec.yaml, lib/ (core, screens, widgets), test/
│   └── setup.ps1                generates client/build/ (Flutter platform folders + copy of app/)
│
├── server/                      THE LIBRARY SERVER (FastAPI + SQLite)        → server/README.md
│   ├── library_server/          python -m library_server [serve | create-admin | import-udc | bulk-import]
│   │   ├── api/                 HTTP routes, one module per section (users, items, uploads, analyze, trash...)
│   │   ├── library/             items with provenance, search, storage, trash, catalogue lookups, bulk import
│   │   ├── catalog/             the Zotero catalog and type ↔ UDC form coherence
│   │   ├── udc/                 the UDC tree in the database and its importer
│   │   └── filetypes/           kinds of file accepted (PDF today; one module per kind)
│   ├── scripts/                 install, run, start with Windows, migrate
│   └── tests/                   pytest
│
├── ai/                          THE AI SERVICE ("Analyze")                   → ai/README.md
│   ├── config.py                every tunable: models, thresholds, weights, CPU/GPU
│   ├── udc_ai/
│   │   ├── service/             HTTP + job queue, task registry, CPU/GPU broker
│   │   ├── tasks/               one folder per task: udc_classify (UDC + metadata), metadata (lookups, LLM)
│   │   ├── documents/           reading documents: PDF, OCR, metadata heuristics, music scores
│   │   └── evaluation/          metrics and the reference table
│   ├── scripts/run_ai.bat
│   └── tests/                   unittest (synthetic tree, fake embedder, fake GPU)
│
├── shared/                      WHAT SEVERAL PARTS USE                       → shared/README.md
│   ├── python/udc_core/         UDC syntax and notation (server + AI)
│   ├── contracts/               api.md (server ↔ app), ai_tasks.md (server ↔ AI), udc_syntax_cases.json
│   └── data/                    udc/udcs-skos.rdf (the full tree), zotero/ (schema.json + overlay)
│
├── tools/
│   ├── udc_tree_download/       browser-console downloader of the whole of UDC Online (needs your own login)
│   └── udc_rdf_conversion/      snapshot → tree, notes, cancellations → shared/data/udc/udcs-skos.rdf
│
└── docs/
    ├── guide.md                 install from scratch and use, step by step
    ├── design.md                how it works inside: decisions and data model
    ├── development.md           changing the code: where things go, tests, releases
    ├── upgrade-old-layout.md    moving an installation from the old folder layout to 1.0.0
    ├── TODO.md                  what is pending
    ├── changes/                 what changed in each version
    └── reference/               Zotero types and fields
```

**The server PC needs only `server`, `ai` and `shared`:** `git sparse-checkout set server ai shared`.

**Not in the repository** (see `.gitignore`):
- the PDFs themselves (copyrighted; `ai/books/` is local only);
- virtual environments, the server's `data/` folder, the AI's index and caches, logs;
- `client/build/`, which is regenerated with `client/setup.ps1`.

## Architecture

```mermaid
flowchart LR
    subgraph Devices["Client devices (Tailscale)"]
        W["Flutter app<br/>Windows desktop"]
        A["Flutter app<br/>Android phone / tablet"]
        C[("Local file cache<br/>LRU, 2 GB")]
        W --- C
        A --- C
    end

    subgraph Server["Server PC (Windows)"]
        API["library_server<br/>FastAPI :8765 /api"]
        DB[("SQLite<br/>library.db")]
        FS[["data/library/*.pdf<br/>covers/ trash/ backups/"]]
        AI["udc_ai service<br/>127.0.0.1:8766<br/>bge-m3 · CPU / GPU"]
        API --- DB
        API --- FS
        API -- "jobs (ai_tasks.md)" --> AI
    end

    W -- "HTTP over Tailscale (api.md)" --> API
    A -- "HTTP over Tailscale (api.md)" --> API
    API -. "optional lookups" .-> EXT["Crossref · Open Library · arXiv"]

    RDF["shared/data/udc/udcs-skos.rdf"] -- "import-udc" --> DB
    RDF --> AI
```

- **Client:** Flutter/Dart with `provider`, `http`, `file_picker`, `path_provider`, `shared_preferences` and `open_filex`. Opening a file downloads it to the cache, then hands it to the OS viewer (`explorer.exe` on Windows, an intent on Android). On a laptop the search panel and the tree are on the left and the results on the right; on a phone the results slide in from the right.
- **Server:** Python 3.11+, FastAPI, Uvicorn, SQLite, PyMuPDF, httpx and rdflib. It runs on a Windows PC that also hosts other services, so it binds to its own port and its own database file. Search is done in Python rather than with SQLite FTS5, because FTS5 supports neither the UDC-aware matching nor exact highlighting; at a few thousand records this is instantaneous.
- **AI service:** a separate process with its own Python and its own environment (PyTorch, sentence-transformers). It listens only on 127.0.0.1, runs one job at a time, loads each task's models on the first job and frees them after 15 idle minutes. With `DEVICE_MODE = "auto"` it uses the GPU only while no other program does, so it can share a PC whose owner has priority.
- **Network:** the server is reachable only through Tailscale. Do not use `tailscale funnel`, which would expose it to the internet.

The HTTP API is described in [shared/contracts/api.md](shared/contracts/api.md), and the AI service's in [shared/contracts/ai_tasks.md](shared/contracts/ai_tasks.md).

## Data model

The database is `data/library.db`, which sits next to the files in `data/library/`, `covers/`, `trash/`, `tmp/` and `backups/`. Item data follows Zotero: the catalog is built from Zotero's official `schema.json` (version 45, copied unchanged) plus a small `zotero_overlay.json` (enabled types, help texts, control kinds), both in `shared/data/zotero/`, synced at startup. All 37 Zotero types are seeded; 20 are enabled in v1. Every value is a row with its provenance, and SQLite triggers reject a field or creator role the item's type does not allow.

| Table | Purpose |
|---|---|
| `users` | username, PBKDF2-SHA256 hash, role (`admin` / `editor` / `viewer`), enabled flag |
| `sessions` | hashed session tokens (60-day lifetime) |
| `item_types`, `fields`, `item_type_fields`, `creator_types`, `item_type_creators` | the Zotero catalog: types, fields (with kind and help), which fields each type has in which order and through which base field (`university` → `publisher`), creator roles and the primary role of each type. Written only by the sync |
| `items` | `citekey` (also the file name and Zotero's `citationKey`), `item_type`, derived sort/filter columns (`sort_title`, `sort_creator`, `date_sort`, `year`, `language`), added/modified by and when, `deleted_at` (trash) |
| `item_fields` | one row per value: `value`, `norm` (ISO date, ISBN-13, lower-case DOI, language code), `source` (manual, crossref, pdfmeta, classifier...), `confidence`, `confirmed` |
| `item_creators` | ordered creators with role, name (two fields or one, for organizations) and provenance |
| `attachments` | one main file per item (gives the cover) and labelled supplementary files (PDF in v1) |
| `tags` / `item_tags`, `item_notes` | tags (with source) and free notes |
| `item_udc` / `item_udc_nodes` | the item's UDC notations (position 0 = main; source `manual` or `classifier`) and, derived from them, every tree node they touch, auxiliaries included (`94(460)"18"` → `94`, `(460)`, `"18"`) |
| `udc_nodes` | `code`, `parent`, `labels` (JSON per language), `ord` (tree order), `node_type` (`heading` = group heading without notation; `info` = informative, not assignable), `notes` (JSON: scope, application, including, examples, related) |
| `meta` | key/value settings and schema version |

## Getting started

The step-by-step guide is [docs/guide.md](docs/guide.md); each part's README has its own
commands. In short:

| Part | Install | Run |
|---|---|---|
| Server | `server\scripts\install_server.bat` (venv, requirements, admin, UDC tree) | `server\scripts\run_server.bat`; at boot: `server\scripts\install_autostart.bat` |
| AI service | `ai\README.md` §1 (venv, PyTorch CPU or CUDA, requirements, Tesseract), then `python -m udc_ai index` | `ai\scripts\run_ai.bat` (started with the server by the autostart tasks) |
| App | Flutter SDK, Visual Studio 2022 (C++), Android Studio; `client\setup.ps1` | `flutter run -d windows` in `client\build`; release: `client\release.ps1` |

The server needs Windows, Python 3.11+, Git and Tailscale ("Run unattended" and MagicDNS on). The app
connects to `http://PC-NAME:8765`. Server settings are `BUDC_*` environment variables in
`server\scripts\run_server.bat`:

| Variable | Default | Meaning |
|---|---|---|
| `BUDC_HOST` | `tailscale` in `run_server.bat` (`127.0.0.1` if unset) | bind address; `tailscale` = this PC's Tailscale IP, detected at start-up |
| `BUDC_PORT` | `8765` | port |
| `BUDC_DATA_DIR` | `server\data` | database, files, covers, backups |
| `BUDC_MAX_STORAGE_GB` | `20` | storage limit (files + trash) |
| `BUDC_TRASH_DAYS` | `30` | days before trash is purged |
| `BUDC_CLASSIFIER_URL` | `http://127.0.0.1:8766` | the AI service (empty = none) |

Health checks: `http://127.0.0.1:8765/api/health` (server) and `http://127.0.0.1:8766/health` (AI).

## The UDC data pipeline

The open **UDC Summary** contains only about 2,400 classes, with labels in English, Finnish and Swedish (no Spanish), and very few special auxiliaries. To use the full depth of the classification, the tree was rebuilt:

1. **Download.** `tools/udc_tree_download/udc_tree_download.js` runs in the browser console of a logged-in UDC Online session and saves one file, `udc_snapshot_YYYY-MM-DD.json.gz`, with:
   - the full hierarchy, sibling order and labels;
   - every class record: notes, "Including", combination examples (◇), "See also" and auxiliary type;
   - cancelled classes (year, E&C issue, replacements) and the list of live notations.

   It resumes after a reload or an expired session, and does not depend on the interface language.
2. **Fusion.** `tools/udc_rdf_conversion/udc_main_tree_fusion.py <snapshot>` turns the snapshot into `UDC_hierarchy.txt`, `udc_records.json` and `udc_cancelled.json` (intermediate files in `generated/`), and merges them into `shared/data/udc/udcs-skos.rdf` with `modules/udc_merge.py`:
   - it creates new nodes, moves the ones whose parent changed and keeps the sibling order;
   - live classes that the site's tree omits are placed by their notation (tightest containing range, else longest prefix); exceptions go in `tree_decisions.json`;
   - it applies `extra_notes.json` last and writes `fusion_report.txt`.

   The result is `udcs-skos.rdf` with **71,867 classes**, their notes and **12,309 cancellations** (kept outside the hierarchy). The first conversion started from the UDC Summary: 2,425 classes inherited its notes and 27 obsolete Summary notations were dropped.
3. **Add a language later.** Download a snapshot from a session in that language and run the fusion with `--lang xx`: it adds `@xx` labels and notes without changing the hierarchy. A plain text tree also works:
   ```
   python modules/udc_merge.py --rdf ../../shared/data/udc/udcs-skos.rdf --txt UDC_hierarchy_xx.txt --lang xx
   ```
4. **Check the result.** `udc_export_txt.py` turns the RDF back into text so you can diff it or review translations.

All of these use only the Python standard library.

## How the AI classifier works

The goal is to suggest a **complete** UDC notation: main class plus auxiliary tables (language `=…`, form `(0…)`, place `(…)`, time `"…"`, and common or special auxiliaries). The classifier also fills Zotero-style metadata when the DOI/ISBN/arXiv lookup finds nothing. It runs on CPU (or a free GPU) and no LLM is used by default. The code is the `udc_classify` task of the AI service (`ai/udc_ai/tasks/udc_classify/`).

```
PDF ─► pdfio      first 6 + last 3 pages, font sizes, TOC, scanned-page detection, optional OCR
    ─► metadata   item type (weighted regex rules), title (largest-font block), authors (heuristics / GLiNER),
                  year, publisher, abstract, keywords, language, ISBN with checksum, patent INID fields
                  → four "views" of the document: front, toc, body, tail
    ─► embed      bge-m3 embeddings of each view
    ─► classify   similarity to every tree node (node text = hierarchical path + synonyms + notes + examples)
                  candidates = flat top-K ∪ beam search down the tree (width 5)
                  features: sim, path, parent, depth, kNN vote, flat, beam → weighted score or learned reranker
                  top-3 suggestions, none an ancestor/descendant of another; optional second topic "A:B"
    ─► aux        language (detected), place (gazetteer + Spanish aliases), time (centuries/years in title,
                  abstract, TOC), form (document type + keywords), common/special via embeddings (experimental)
    ─► notation   tokenise, compose in canonical order, validate syntax and existence in the tree
    ─► results.json  per PDF: item_type, fields {value, source, confidence}, missing_critical,
                     classification.suggestions[{udc, main, aux, confidence, issues, explain}], warnings
```

**Learning from the user.** Every UDC a person saves in the app for an analysed PDF, and every confirmation made in `review`, is stored in `ai/data/feedback.db`. Confirmed neighbours immediately vote on candidates for new documents (kNN). After 30 or more confirmations, a logistic-regression reranker learns how much each signal should weigh.

Classification uses beam search plus neighbours, not a greedy descent, so an early mistake at a high level of the tree does not propagate.

**Metadata types.** The AI service reads the same Zotero `schema.json` and overlay as the server, so it proposes only the 20 enabled types, with detection rules for each. Following Zotero's guidelines, music scores are a `book` (or `manuscript`) with `Type: musical_score` in `extra`; without clear signals the proposed type is `book` (Zotero discourages `document`).

## Project status

| Component | State |
|---|---|
| Server | In daily use on a shared Windows PC. Zotero schema, UDC-aware search, bulk import, Analyze. 46 pytest tests. |
| UDC tree | 71,867 classes with notes and 12,309 cancellations from UDC Online; labels in every language the RDF has. |
| App | Windows and Android, English and Spanish, laptop and phone layouts. 40 widget tests drawn at both sizes in both languages. |
| AI service | `udc_classify` task: run on 175 real PDFs and compared with a reference table (`ai/books/gold/referencia.csv`). 45 unittest tests. CPU / auto / GPU modes tested with a simulated card only. |
| Shared | UDC syntax and notation in one Python package; the syntax cases are one JSON file read by the Python and the Dart tests. |

Pending work is listed in [docs/TODO.md](docs/TODO.md); the release notes are in [docs/changes/](docs/changes/).

## Roadmap

- **Calibrate the classifier on real data:** larger reference set, thresholds, and the reranker once there are
  enough confirmations.
- **Use the GPU on the shared server PC** with `DEVICE_MODE = "auto"`, once its owner's use of the card is known.
- **More kinds of file** (EPUB, DjVu, images...): one module in `server/library_server/filetypes/`, and AI tasks
  that read them.
- **More AI tasks and models**: one folder in `ai/udc_ai/tasks/` each, behind the same service and queue.
- **Export** (CSV / Zotero) of a selection.

## Security notes

- Passwords are hashed with PBKDF2-SHA256. Sessions use random tokens that are stored hashed. The number of login attempts is rate-limited in memory.
- Traffic is plain HTTP inside the Tailscale tunnel, which encrypts it. Android allows this with `usesCleartextTraffic="true"`, which `client/setup.ps1` adds. The client stores its session token in `shared_preferences` without encryption. This is acceptable for a small trusted group; if the group grows, switch to HTTPS with `tailscale serve` and secure storage.
- Never copy PDFs straight into `data/library/`. They will not be registered, and they can be overwritten when citation keys are assigned. Use the app or the bulk importer.

## Licensing and attribution

- **UDC Summary** © UDC Consortium, licensed under [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/). The app shows this attribution in its *About* screen.
- **Full UDC tree and class records** (`shared/data/udc/`, the snapshots and the embedding index built from them) are © UDC Consortium and come from a UDC Online subscription. They are **not** openly licensed. They are kept in this repository for private use only. Do not make the repository public or redistribute these files without the consortium's permission.
- **PDFs** are not part of the repository.
- **Project code:** no license has been chosen yet; all rights reserved by the author.
