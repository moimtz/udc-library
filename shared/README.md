# shared/

What more than one part of the project uses. Nothing here runs on its own.

```
shared/
├── python/
│   ├── udc_core/          UDC notation and syntax, used by the server and the AI service
│   │   ├── syntax.py      check(text) -> None | {start, end, message}: is this a well-written UDC number?
│   │   ├── analyze.py     analyze(): what each part of a number means and whether it is a real class (exact,
│   │   │                  not in the tables, cancelled, malformed); nodes_for(): the tree nodes it touches
│   │   └── query.py       parse(): the query language of the search boxes (OR, -exclude, "phrase", *); fold()
│   └── tests/             unittest, reading the cases in contracts/
├── contracts/             how the parts talk to each other
│   ├── api.md             the library server's HTTP API (used by the app)
│   ├── ai_tasks.md        the AI service's HTTP API (used by the server)
│   ├── udc_syntax_cases.json   UDC syntax cases shared by the Python and the Dart tests
│   ├── udc_analysis_cases.json UDC analyzer cases, with a small tree of their own
│   └── query_cases.json        query parser and folding cases
└── data/
    ├── udc/udcs-skos.rdf  the full UDC tree (written by tools/udc_rdf_conversion; read by the server and the AI)
    └── zotero/            Zotero's official schema.json (never edited) + zotero_overlay.json (our settings)
```

## How the parts find it

- **Python** (`server/library_server`, `ai/udc_ai`): each package's `__init__.py` adds `shared/python` to
  `sys.path`, so `import udc_core` works from the `server` or `ai` folder with no extra setup. The `.bat`
  scripts also put it in `PYTHONPATH`.
- **Data**: `server/library_server/config.py` and `ai/config.py` point to `shared/data`. The server accepts
  another folder with `BUDC_SHARED_DATA`.
- **Dart** (the app): `client/app/lib/core/` has a port of each module: `udc_syntax.dart` (syntax.py),
  `udc_notation.dart` (analyze.py) and `query.dart` (query.py). Python is the reference. They are kept in step by
  the shared cases: change a rule in both and add its cases to `contracts/`; the Python and the Dart tests read
  the same files.

`udc_core` must run on the server's Python (3.11+) and on the AI's (3.15): no syntax newer than 3.11 and no
third-party packages.

## Tests

From the repository root:

```
server\.venv\Scripts\python.exe -m unittest discover -s shared/python/tests -t shared/python/tests
```

## The server PC

The server PC needs `server`, `ai` and `shared`, and nothing else:

```
git sparse-checkout set server ai shared
```
