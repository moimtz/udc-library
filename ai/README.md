# The library's AI service (`udc_ai`) — no LLM by default

One local service with several **tasks** (`udc_ai/tasks/`).
- The first task, `udc_classify`, suggests a **complete** UDC notation (main class + auxiliary tables). It also
  fills Zotero-style metadata for PDFs with no DOI, ISBN or arXiv ID.
- It runs on the **CPU** by default, or on the GPU (see "CPU or GPU"), with local models and free resources.
- It never touches `library.db`: the library server asks it for jobs over HTTP (`shared/contracts/ai_tasks.md`).

```
ai/
├── config.py               every setting (models, thresholds, weights, CPU/GPU, service)
├── udc_ai/
│   ├── cli.py              the command line (python -m udc_ai ...)
│   ├── service/            server.py (HTTP + queue), registry.py (tasks), devices.py (CPU/GPU)
│   ├── tasks/
│   │   ├── __init__.py     ENABLED: the tasks the service offers
│   │   ├── udc_classify/   UDC classification: task.py, classify, embed, tree, auxtables, notation, feedback
│   │   └── metadata/       identifier lookups, verification, optional LLM
│   ├── documents/          reading documents: pdfio (PDF, OCR), metadata, music (scores), locales
│   └── evaluation/         evaluate (metrics), reference (reference table)
├── scripts/run_ai.bat      starts the service (used by the UDCLibrary-AI start-up task)
├── tests/                  tests (unittest)
├── data/                   index, feedback.db, caches (almost all of it out of git)
├── books/                  test PDFs and gold answers (only the gold CSV files are in git)
└── output/                 results.json, sample_plan.csv, gold.csv (out of git)
```

The UDC syntax and notation shared with the server live in `shared/python/udc_core`. The package adds that folder
to `sys.path` by itself, and `scripts\run_ai.bat` also puts it in `PYTHONPATH`.

**Adding a task** (another model, another kind of file, another job):
1. Write `udc_ai/tasks/<name>/task.py` with `TASK = Task(name=..., load=..., actions={...}, gpu_memory_gb=...)`.
2. Add the name to `ENABLED` in `udc_ai/tasks/__init__.py`.
3. Call it from the server with `POST /tasks/<name>/<action>`.

The service provides the queue, on-demand loading, freeing the models after `SERVICE_IDLE_MINUTES` and the
CPU/GPU choice.

## 1. Installation (Windows)

```powershell
cd ai
python -m venv .venv
.venv\Scripts\activate
pip install torch --index-url https://download.pytorch.org/whl/cpu
pip install -r requirements.txt
```
To use an NVIDIA GPU, install the CUDA build of torch instead of the CPU one:
`pip install torch --index-url https://download.pytorch.org/whl/cu126` (see "CPU or GPU").

1. **The UDC tree** is read from `shared/data/udc/udcs-skos.rdf`, where the tree fusion writes it (`UDC_RDF` in
   `config.py`). There is nothing to copy.
2. **The model**: the first time, `bge-m3` (~2.3 GB) is downloaded from Hugging Face, for free. A lighter fallback:
   set `EMBEDDING_MODEL` to `intfloat/multilingual-e5-small` in `config.py`.
3. **Optional packages**: `py3langid` and `langdetect` (language), `gliner` (authors, flag `--ner`). They all
   install on Python 3.15 without a compiler. `lingua` and `rapidocr-onnxruntime` were dropped because they have no
   wheels for 3.15.
4. **OCR** (flag `--ocr`) uses **Tesseract** through PyMuPDF; there is no pip package. On Windows:
   ```powershell
   winget install UB-Mannheim.TesseractOCR    # in the installer, tick the languages you need
   ```
   To get the models of every language (126) and script (37), ~670 MB, copy them into the program folder. Run
   this in PowerShell **as administrator**; `robocopy` does not overwrite the ones the installer added:
   ```powershell
   git clone --depth 1 https://github.com/tesseract-ocr/tessdata_fast $env:TEMP\tessdata_fast
   robocopy $env:TEMP\tessdata_fast "C:\Program Files\Tesseract-OCR\tessdata" /E /XC /XN /XO /XD .git
   Remove-Item -Recurse -Force $env:TEMP\tessdata_fast
   ```
   - `config.TESSDATA_DIR` uses that folder if it has `script\Latin.traineddata`; otherwise, `data\tessdata`.
   - With `OCR_LANGS = "auto"`, not all models are used at once, which would be slow and inaccurate:
     1. a test OCR runs with the Latin-script model;
     2. the language is detected and `<language>+eng` is used;
     3. if the text is not Latin, OSD (`TESSERACT_EXE`) detects the script (Hebrew, Cyrillic, Arabic…).

     The reason is recorded in `ocr_langs` in `results.json`.
   - To fix the languages instead, set for example `OCR_LANGS = "fra+eng"`.

   **Pages read:** the first `HEAD_PAGES` and last `TAIL_PAGES` pages *with content*, searching up to
   `SCAN_LIMIT` pages from each end.
   - Skipped: empty pages (no text and no ink: endpapers, plain covers, "intentionally left blank"), junk text
     layers (old OCR over decorated covers) and pages that give no readable text after OCR (music, engravings,
     manuscripts).
   - After `OCR_GIVE_UP` such pages in a row, the search stops at that end.
   - `results.json` records `pages_used` and `blank_skipped`.
   - Thresholds: `BLANK_INK`, `MIN_LANG_CONF`, `MIN_TEXT_QUALITY`, `OCR_MAX_ATTEMPTS`.

## 2. Workflow

```powershell
python -m udc_ai index                       # 1) load the RDF, print statistics, build the index
python -m udc_ai tree --kind form            # 2) inspect your tree (form, place, lang, time, common, special, main)
python -m udc_ai sample C:\books --n 28      # 3) pick a stratified sample -> output\sample_plan.csv
python -m udc_ai run C:\books_sample         # 4) process PDFs -> output\results.json
python -m udc_ai review --blind              # 5) review/confirm (with --blind you type your UDC first)
python -m udc_ai evaluate                    # 6) metrics against output\gold.csv
python -m udc_ai validate "94(460)\"18\""    # utility: validate any notation
```
- To process the sample chosen by `sample`: `python -m udc_ai run --plan output\sample_plan.csv`.
- **The file name** is used as a hint for the title, authors, edition and year (source `filename`). It confirms
  what the PDF already says, and only wins on its own when the text supports it.
- **`gold.csv`** leaves the "true" metadata columns empty; fill them in by hand for field metrics. `*_detectado` is
  what the system extracted.
- **Useful `run` flags**: `--limit 5`, `--resume`, `--ocr`, `--ner`, `--verify` (Crossref/Open Library, annotates
  only) and `--llm` (optional, see §6).
- After changing the RDF, start with `index`: its output shows how the auxiliary tables were detected.

### 2.1 Documents in any language
The AI does not assume the language of the documents. The language of its messages is a separate matter: the
command-line messages are in Spanish.
- **Language**: `py3langid`, with its ~140 languages. The language table `=` is resolved with the English name of
  the language (CLDR, `babel` package) against the tree: 126 of the 140 have a UDC node.
- **Place**:
  - The English labels of the tree are always searched, plus the CLDR names of countries and regions **in the
    document's language** (Mexiko, Мексика, メキシコ, المكسيك…).
  - Declined forms are covered in languages with cases (Испании, Polski, Mexikos).
  - Country names win over namesakes in the tree (India ≠ Indian Ocean).
  - `index` lists the countries with no node; fix them in `TERRITORY_UDC` (CLDR code → notation).
- **Dates**: the month names of the document's language, plus English, plus the unambiguous names of any CLDR
  language.
- **Type, form, abstract, keywords, edition, publisher, centuries, personal names**: vocabulary of the main
  languages (en, es, fr, de, it, pt, nl, pl, ru and others). Names may be in Latin, Greek or Cyrillic script. For
  other languages, subject classification does not depend on this, because bge-m3 is multilingual.
- **OCR**: the language is detected per document (see §1, item 4). Without a reliable detection, the Latin-script
  model is used.

### Building an unbiased gold set
Take 25–30 PDFs from `sample_plan.csv` and use `review --blind`: you type **your** UDC before seeing the
suggestion. If you only accept suggestions, the metrics measure your tendency to accept, not the quality.

- **Enter** saves your UDC both in the gold set and as a learning example.
- **If your notations are already decided**, put them in `books\gold\udc_gold.csv` (columns `file,udc,nota`, where
  `file` = the PDF's name). `review --blind` takes them from there without asking, and only asks for the missing
  ones.
- Another file: `--answers path.csv`. To turn it off: `--answers ""`.
- Reviewing a document again replaces its learning example; it does not duplicate it.

### 2.2 Music scores
Scores are detected by their **staves** (`udc_ai/documents/music.py`): five evenly spaced lines, repeated, looked
for in a few pages at low resolution.
- This does not depend on the language or the text. In "Sobre las olas", the word "Rosas" used to lead to botany.
- A file is a score if most of the pages looked at have staves with little text. One page is enough if the file
  comes from IMSLP, MuseScore, LilyPond…
- A book **about** music (harmony, orchestration, counterpoint, exercises…) is not a score, even with examples.

For a score, the first suggestion comes from rules within class 78:
- **genre or ensemble**, from multilingual keywords: opera `782`, sacred `783`, song `784.3`, choir `784.1`,
  orchestra `785.11`, concerto `785.6`, chamber `785.72-.79`;
- with no keywords, the **staves per system**: 2 keyboard, 3 voice and piano, 4 quartet, 8+ orchestra;
- a solo instrument → `780.8:instrument` (`780.616.433` piano, `780.616.31` harpsichord, `780.614.332` violin…);
- the **form**, joined with `:` (`78.083.2` variations, `78.083.3` toccata, `78.085.2` waltz…). Example:
  `780.8:780.616.433:78.083.3`.

The language is only added if the work is vocal. Thresholds: `SCORE_*` in `config.py`. Suggestions 2 and 3 stay
within class 78.

### 2.3 Identifier first (ISBN, DOI, arXiv)
`run` looks up the identifier **before** any heuristics or AI (`udc_ai/tasks/metadata/enrich.py`; `--offline`
turns it off):
- **Open Library** (ISBN): title, publisher, place, date, pages, **subjects** and the **LC/Dewey** classification;
- **Crossref** (DOI): title, authors, journal, publisher, date, volume, issue, pages, ISSN;
- **arXiv**: title, authors, date, abstract and categories (cs.CL…), turned into text;
- **Catalogue UDC**: the National Library of Poland (MARC 080), when the book is in its catalogue. Open Library,
  Crossref and arXiv do **not** carry UDC; national catalogues do (Poland, Spain, Czechia, Slovenia, Croatia…).

  A valid UDC from a catalogue becomes the first suggestion.

How the answers are used:
- External fields come in with confidence 0.9, so they win over what was extracted from the PDF.
- If the catalogue title matches the PDF's, the more complete one is kept.
- The subjects and the LC/Dewey classes, as text, form the classifier's `subjects` view, with weight 0.3. That
  weight was calibrated with the gold set: more weight pulls towards neighbouring classes.
- Only the identifier is sent. The answers are cached in `data/lookup_cache.json`.

## 3. Where to change things (all in `config.py`)

| What | Setting |
|---|---|
| Zotero item types and fields | Not here: `ZOTERO_ITEM_TYPES` is read from `shared/data/zotero/` (Zotero's official `schema.json` + `zotero_overlay.json`, the same files the server uses). Enabled types: `enabled_types` in the overlay |
| Critical fields (mark a record "incomplete") | `CRITICAL_FIELDS` |
| How the document type is detected | `DOCTYPE_RULES` (regexes and weights) |
| Form table `(0...)` | `FORM_BY_DOCTYPE`, `FORM_BY_TEXT` (keywords looked for in the tree's **English labels**) |
| Languages and places | Automatic for any language (see §2.1). Exceptions: `LANG_UDC`, `TERRITORY_UDC`, `PLACE_ALIASES`; to restrict the detector: `LANGID_LANGS` |
| Music scores | `SCORE_ITEM_TYPE` + `SCORE_EXTRA` (as Zotero recommends: `book` with `Type: musical_score` in `extra`) |
| Thresholds and weights | `LOW_CONFIDENCE`, `MIN_SIM`, `AUX_MIN_SIM`, `DEFAULT_WEIGHTS`, `VIEW_WEIGHTS`, … |
| When a combination example beats its class | `EXAMPLE_MARGIN` (see §4.1) |
| Alternative classes through "See also" | `SEE_ALSO_FROM`, `SEE_ALSO_MAX` (see §4.2) |
| Order of the auxiliaries in a notation | `AUX_ORDER` |

To add a new type, for example `computerProgram`:
1. Enable it in `enabled_types` in `zotero_overlay.json`; the server and the AI both read it there.
2. To have it detected, add it to `DOCTYPE_RULES`.

Without clear signals, the proposed type is `book` (Zotero discourages `document`).

## 4. Reading `results.json`

One object per PDF:

- **`item_type`**: the detected type (`value`), its `confidence` and the `scores` of every type. If `confidence`
  < 0.4, be wary.
- **`fields`**: each field with its `value`, `source` and `confidence`.
  - Sources: `layout`, `regex`, `inid` (patent front page), `pdfmeta`, `ner`, `stopwords/lingua` (language) and
    `llm`.
  - **If a piece of data does not appear in the document, the field does not exist**: nothing is ever made up.
  - `missing_critical` lists the missing critical fields; `unmapped` keeps what was extracted but does not belong
    to the type.
- **`classification.suggestions`**: up to 3, ranked.
  - `udc`: the composed and **validated** notation. If it is not syntactically valid or the class does not
    exist, it is dropped.
  - `confidence`: a relative share among the candidates. It is not a calibrated probability until there is
    enough data.
  - `aux`: each auxiliary with its `source`:
    - generally reliable: `language-detection`, `gazetteer`, `regex`, `rules`;
    - `embedding (experimental)`: common/special/point-of-view auxiliaries; take them with caution.
  - `explain`: the node's similarity, the path average, the neighbours' vote, `retroceder_a` (ancestors, in case
    the suggestion is too deep) and `segundo_tema` (when `A:B` was proposed).
  - `issues`: warnings. `warning` = a code not in the Summary (it may exist in the full table).
- **`classification.low_confidence`** + `note`: when `true`, a suggestion is still made, but **check it by
  hand**.
- **`verification`** (only with `--verify`): `verificado`, `dudoso` or `conflicto` against Crossref/Open Library.
  - It **never overwrites**; `relleno_sugerido` only proposes values for empty fields.
  - It does not apply to patents, scores or grey literature.
- **`warnings`**: for example, a scanned PDF without `--ocr`.

### 4.1 Combination examples (the `◇` boxes of UDC Online)
The RDF keeps each class's examples as `skos:example` (`330.322.014.3    Net investment`). When the tree is
loaded:
- **Examples that only extend their class's notation become child nodes** (`origin: "example"`).
  - They are nested by decimal prefix: `330.322 > 330.322.01 > 330.322.014 > 330.322.014.3`.
  - They are embedded with their path, the beam search reaches them and the validator accepts them.
  - In `results.json`: `main[].origin = "example"` and `explain.origen = "ejemplo de combinación de 330.322 …"`.
- **Combinations with `:` `+` `(` `=`** (e.g. `17:7`) do not become nodes; they are added to their class's text
  (`e.g. …`).
- **An example is only proposed** if its similarity beats its class's by `EXAMPLE_MARGIN` (0 by default; raise it
  if examples come out too specific). `retroceder_a` always includes the class.
- **`udc:includingNote`** ("Including …") and `udc:informationNote` also go into the node's text.
- **`udcx:auxType`**, UDC Online's official mark, decides whether a class is main or a special auxiliary when the
  RDF has it; without it, this is deduced from the notation.
  - With the current tree it fixes ~1,100 special auxiliaries that looked like main classes (`661.187.047`) and
    ~170 main classes that looked special (`621.039.5…`).
  - Within the common tables the fine type is kept (`place`, `lang`, `time`…). `tree` shows it in
    `marca_auxiliar_oficial`.
- **Limit**: only combinations that the UDC gives as examples are reached. Building new combinations is future
  work.
- **When notes or examples change** in the RDF, the index is rebuilt by itself: its fingerprint includes the
  embedded text.

### 4.2 "See also" (alternative classes in another branch)
UDC Online's ⇨ references (`skos:related`, e.g. `903.26 Objects of worship` ⇨ `2-533 Object of worship`) link
classes in different branches. The AI uses them **both ways**, since UDC Online sometimes lists them only one way:

- **New candidates**: the best `SEE_ALSO_FROM` (10) candidates bring in their linked classes, one hop only.
  - They compete with the same formula as the rest. This reaches branches the beam search did not explore.
  - Only main-table classes come in, because the score uses the chain of main classes.
  - `explain.via_see_also` says which class it came from.
- **Visible alternatives**: each suggestion carries `ver_tambien` (up to `SEE_ALSO_MAX`, from any table, auxiliaries
  such as `2-533` included) with their similarity to the document. `run` and `review` show the first 3.
- **Reranker**: it gets the `see_also` mark (1 if the class is linked from one of the best candidates) and learns
  from your confirmations how much it is worth.
  - Older confirmations count the same: without the mark, it counts as 0.
  - A `reranker.pkl` trained before this feature is discarded; retrain it with `python -m udc_ai train`.
- **Pending for calibration**: prefer a linked class as the second subject (`A:B`) in near ties.
- `SEE_ALSO_FROM = 0` turns all this off.

### 4.3 Cancelled classes
The RDF carries UDC Online's cancelled classes (`udcx:CancelledClass`: year, E&C issue, old label and replacements).
They are not nodes, so they are never proposed.

- **Validator**: if a component does not exist because it was cancelled, the message says so and gives the
  replacements. Example: `568.1 fue cancelada en la UDC [2011, E&C33] (Reptilia. Fossil reptiles); se reemplaza
  por: 56; 598.1`.
  - The severity is the same as for any missing class: an error in the main class, a warning in auxiliaries.
  - Reused notations (`94`) are valid.
- **Evaluation**: if your gold set uses a cancelled main class with **a single** replacement, hitting that
  replacement counts in `clase_principal_top1_con_reemplazos` / `top3_con_reemplazos`. The usual metrics do not
  change; `gold_con_notaciones_canceladas` says how many documents are affected.
- **Pending for calibration**: detect the notation printed in the PDF and add the old label to the replacement's
  text.

### `evaluate` metrics
- `clase_principal_top1/top3`: the main class(es) match your gold in suggestion 1 / in any of the 3.
- `notacion_completa_top1`: the whole notation matches (very demanding).
- `acierto_por_nivel`: `nivel_2: 14/20` = of 20 documents whose gold reaches depth 2, 14 were right, going down
  the tree.
- `tablas_auxiliares`: per table, how many your gold had, how many were proposed and how many were right
  (precision and coverage).
- `campos`: title (similarity ≥ 0.85), year, language and type.

### 4.4 Reference table (`books\gold\referencia.xlsx`)
The correct data for **every PDF in the collection**, not only the gold sample:
- the complete UDC, with accepted alternatives;
- the bibliographic data: Zotero type, title, authors, translators/editors, edition, volume, series, number,
  journal, date, publisher, place, ISBN, DOI, language and original language;
- the cover page.

Each row is identified by the file's **SHA-256**, so renaming or moving the file does not break it. The workbook
has three sheets:
- **Libros**: the truth, the sheet you edit. The grey columns are computed: main class and auxiliaries per table.
  - `estado`: `pendiente` · `propuesto` (filled in by an AI or a catalogue, not reviewed by a person) ·
    `verificado` (reviewed by a person) · `dudoso`.
  - `fuente_udc` says who decided the UDC.
- **Predicciones**: what each version of the classifier proposed. It is kept apart so you can review blind.
- **Resumen**: metrics per version, one column per version. They are the same as `evaluate`, plus "accepting
  alternatives", first author and cover page.

Saving also writes `referencia.csv` (the Libros sheet as text), which **is in git**.

```powershell
python -m udc_ai reference add books                                   # new PDFs -> prefilled 'pendiente' rows
python -m udc_ai reference predictions output\results_v0.1.0.json --as v0.1.0
python -m udc_ai reference evaluate [--solo-verificados]               # -> Resumen sheet
python -m udc_ai reference export                                      # only rewrites referencia.csv
```
Close Excel before running them.
- **`add`** extracts what it can without classifying: file name, metadata, ISBN and copyright year from the first
  pages, publisher, language and first page with content. Review those rows and add their UDC.
- **To compare a new AI**: run it on `books`, store its `results.json` with `predictions --as <name>` and run
  `evaluate` again.
- **Bulk import** uses the reference with `python -m library_server bulk-import plan ... --gold referencia.csv`
  (see `docs/guide.md`).

First version (2026-11-27), 175 PDFs:
- 50 UDCs come from the gold sample.
- 125 were decided by Claude (Opus 5.5) from the title page, the copyright page and the table of contents, all
  checked against the tree; Claude also reviewed the bibliographic data.
- Everything is `propuesto` until a person reviews it, except the user's correction of Goldberg.

## 5. Learning from your confirmations
Each confirmation (`review`) is stored in `data/feedback.db`: the document's embedding, the final notation and the
candidates.
- For a new document, the neighbours you already classified **vote** and re-weight the candidates, with immediate
  effect.
- With ≥ 30 confirmations, a reranker (logistic regression) is trained automatically and learns how much each signal
  weighs. `python -m udc_ai train` forces it and prints the coefficients.
- It is beam search plus neighbours, not a greedy descent, so a first-level error does not propagate.

**From the app**: the library server asks this local service for analyses (`python -m udc_ai serve`, or
`scripts\run_ai.bat`; see `udc_ai/service/server.py`).
- When a person saves an analysed item, its main UDC is taken as a confirmation, as in `review` but without
  `gold.csv`.
- The analysis is kept in `data/service_cache/<sha256>.json`, so the service can learn later without reading the
  PDF again.
- The model is loaded with the first analysis and freed after `SERVICE_IDLE_MINUTES` (15) without use.
  `serve --idle 0` keeps it loaded from the start.
- To start the service with Windows (no window, log in `logs/ai.log`), use `server\scripts\install_autostart.bat`;
  see `docs/guide.md`, "1.6 Start on boot".

## 5.1 CPU or GPU

Set `DEVICE_MODE` in `config.py`, or the `UDC_AI_DEVICE` environment variable (in `scripts\run_ai.bat`:
`set UDC_AI_DEVICE=auto`). The choice is made by `udc_ai/service/devices.py`. `GET /health` reports in `device`
which mode is set, where the last piece of work ran and why.

| Mode | What it does | For |
|---|---|---|
| `cpu` (default) | Never touches the GPU; it does not even query it. | A shared PC, until it is known how its owner uses the GPU. |
| `auto` | Uses the GPU **only when it is free**, with a memory cap; otherwise, the CPU. Work goes in chunks (`GPU_CHUNK` texts), and before each chunk the GPU is checked again: if the owner starts using it, the next chunk runs on the CPU and the GPU memory is given back. | A shared PC where another program has priority. |
| `gpu` | Uses the GPU whenever there is a CUDA one, with no cap. | A dedicated server. |

In `auto`, the GPU counts as **busy**, and the work stays on the CPU, if any of these happens:
- other programs use more than `GPU_OTHERS_MAX_GB` of its memory (the Windows desktop alone uses 0.5–1.5 GB);
- the driver lists another compute process on the card, or its use goes over `GPU_BUSY_UTILIZATION` %. These two
  checks need `pip install nvidia-ml-py`; without it, only the memory is checked;
- what the task needs (`EMBEDDING_GPU_GB`) does not fit in `GPU_MAX_MEMORY_GB`, or would leave less than
  `GPU_MIN_FREE_GB` free for the owner.

Three more safeguards:
- In `auto` and `gpu`, the model runs in half precision (`GPU_HALF_PRECISION`), which takes half the memory.
- In `auto`, PyTorch cannot reserve more than `GPU_MAX_MEMORY_GB`.
- With `LOW_PRIORITY = True`, the process runs at "below normal" priority on Windows, so the CPU also gives way to
  the owner's programs.

**Installing for the GPU**:
1. Install torch with CUDA: `pip install torch --index-url https://download.pytorch.org/whl/cu126`. The number
   depends on the driver: see "CUDA Version" at the top right of `nvidia-smi`.
2. For `auto`, also run `pip install nvidia-ml-py`.
3. Check it: `.venv\Scripts\python.exe -c "import torch; print(torch.cuda.is_available())"`.

**Tuning `auto`** on the real PC:
1. Run `nvidia-smi` with the owner's program off, then on, and look at the memory used and the processes.
2. Set `GPU_OTHERS_MAX_GB` between what the desktop uses alone and what it uses with the owner's program working.

The current values are provisional (see `docs/TODO.md`).

Only the embedding model (bge-m3) uses the GPU. OCR (Tesseract) and PDF reading always run on the CPU.

## 6. Optional LLM (off)
`llm.py` talks to an OpenAI/Ollama-compatible endpoint (`LLM_BASE_URL`, `LLM_MODEL`) and only fills **missing**
fields. It is turned on with `--llm`. Whether to use it will be decided by an ablation (with and without the LLM).

## 7. Tests

Run `python -m unittest discover -s tests -t .` in the `ai` folder. The tests use a **synthetic** UDC of ~30 nodes,
a fake embedder and a simulated `fitz`. They cover:
- reading the tree and its hierarchy (prefix inference included);
- the validator, composition and auxiliary tables;
- patents, names and layout-based titles;
- feedback and the reranker;
- `run`, `review` and `evaluate`;
- the HTTP service with a fake task: queue, `/tasks`, `/health` and the routes of version 0.2;
- the device modes with a simulated GPU (`test_devices.py`; no real GPU needed).

**Used with real data**: the full RDF, PyMuPDF, `bge-m3`, OCR and `--verify` (see §4.4 and `output/`).

**Not tested yet**: GLiNER, `--llm`, and the `auto`/`gpu` modes on a real GPU. What depends most on real data: the
thresholds (`MIN_SIM`, `AUX_MIN_SIM`, `SOFTMAX_TEMP`) and the labels of the form table (`FORM_BY_*`).

## 8. Known limitations
- **UDC Summary**: it has few special auxiliaries, so suggestions are shorter than with the full table (marked with
  a `warning`).
- **No LLM**: titles and authors on messy title pages (grey literature, scores) come out worse, and there is no
  natural-language justification, only `explain`.
- **Time `"..."`**: it describes the period of the **subject**, so only the title, abstract and table of contents
  are read for it.
- **Two subjects (`A:B`)**: the global auxiliaries are appended at the end, which is a simplification.
