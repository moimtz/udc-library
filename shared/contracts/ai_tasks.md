# AI service contract

The library server (`server/library_server/ai_client.py`) talks to the AI service (`ai/udc_ai/service/server.py`)
over HTTP. Both run on the same PC. The service listens only on `127.0.0.1:8766`: `SERVICE_HOST` and
`SERVICE_PORT` in `ai/config.py`, `BUDC_CLASSIFIER_URL` on the server. All bodies are JSON (64 KB at most).
Files are not sent: a request carries the **path** of a file that both programs can read.

The service runs **one job at a time** from a queue, because the CPU and the GPU are shared. Each task loads its
models with its first job and frees them after `SERVICE_IDLE_MINUTES` without use.

## Routes

### `GET /health`

```json
{"ready": true, "loaded": false, "error": null, "queue": 0, "tasks": ["udc_classify"],
 "device": {"mode": "auto", "device": "cpu", "reason": "another program is using the GPU", "gpu": {...}}}
```

- `ready`: the service started (`error` says why if not).
- `loaded`: some task has its models in memory.
- `queue`: jobs waiting or running.
- `device`: where the work runs (see `ai/README.md`, «CPU o GPU»).
  - `mode` is `cpu`, `auto` or `gpu`.
  - `device` is where the last piece of work ran.
  - `reason` says why.
  - `gpu` gives the card's name and its memory: total, free, ours and others.

### `GET /tasks`

```json
{"tasks": [{"name": "udc_classify", "description": "...", "actions": ["analyze", "learn"],
            "gpu_memory_gb": 1.5, "runs_on_cpu": true}]}
```

### `POST /tasks/<task>/<action>`

The body is the action's payload plus an optional `meta` object. The service stores `meta` and returns it with
the job unchanged, so the caller can keep its own context there.

- **202** `{"job": "<16 hex chars>"}`: the job was queued.
- **404**: unknown task or action.
- **400**: the body has a `path` that does not exist, or the body is not valid JSON.
- **503**: the service could not start.

### `GET /jobs/<id>`

```json
{"id": "...", "task": "udc_classify", "kind": "analyze", "status": "running", "position": 0,
 "loading": true, "meta": {...}}
```

- `status`: `queued`, `running`, `done` or `error`.
- `position`: 1 means it is the next job; 0 means running or finished.
- `loading`: shown while the task's models are being loaded for this job.
- When the job ends, it also has:
  - `result` (when done) or `error` (a text);
  - `seconds`;
  - `device`: `cpu` or `cuda:N`.
- Finished jobs are forgotten after an hour; after that the route returns 404.

## Tasks

### `udc_classify`

| Action | Payload | Result |
|---|---|---|
| `analyze` | `{"path": "C:/…/file.pdf", "name": "original name.pdf"}` | The record of the document, the same one `python -m udc_ai run` writes to `results.json`: `item_type`, `fields` (`{value, source, confidence}`), `classification.suggestions` (`[{udc, confidence, ...}]`), `warnings`, `sha256`... |
| `learn` | `{"sha256": "...", "notation": "94(460)", "file": "...", "title": "..."}` | `{"learned": true, "rank": 2, "examples": 51, "reranker": ...}` or `{"learned": false, "reason": "not analysed"}` |

- `name` is used as a hint for the title and authors. Uploaded PDFs arrive with a random name.
- The service analyses a copy of the file, so the server can move its own copy meanwhile.
- `learn` only works for a PDF that went through `analyze`. The analysis is cached by SHA-256 in
  `ai/data/service_cache`.

## Routes kept for older servers

- `POST /jobs {path, name, meta}` = `POST /tasks/udc_classify/analyze`.
- `POST /learn {...}` = `POST /tasks/udc_classify/learn`.

## Adding a task

1. Write `ai/udc_ai/tasks/<name>/task.py` declaring `TASK = Task(...)`. Its fields are listed in
   `ai/udc_ai/service/registry.py`.
2. Add `<name>` to `ENABLED` in `ai/udc_ai/tasks/__init__.py`.
3. Document its actions here.
4. On the server, call `POST /tasks/<name>/<action>` and poll `GET /jobs/<id>`. `ai_client.py` shows how.
