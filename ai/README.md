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
│   │   └── metadata/       identifier lookups, Wikidata, verification, optional LLM
│   ├── documents/          reading documents: pdfio (PDF, OCR), metadata, music (scores), locales
│   └── evaluation/         evaluate (metrics), protocol (folds, cross-validation), reference (reference table)
├── scripts/run_ai.bat      starts the service (used by the UDCLibrary-AI start-up task)
├── tests/                  tests (unittest)
├── data/                   index, feedback.db, caches (almost all of it out of git)
├── books/                  the test PDFs, all in one folder (out of git: copyrighted)
├── reference/              referencia.xlsx, the truth for every PDF (only referencia.csv is in git)
└── output/                 results.json, metrics.json, reference_audit.csv (out of git)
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
     Without `tessdata_fast` in either, it uses the first one with `eng.traineddata` (the plain install): OCR
     still works, in `OCR_FALLBACK` (English), with no language detection. It must not be left empty: PyMuPDF
     would then look for `tesseract` in the `PATH`, which the Windows installer does not set, and every OCR page
     would fail.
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
python -m udc_ai run books --no-learning     # 4) process PDFs -> output\results.json (clean baseline)
python -m udc_ai reference audit             # 5) automatic checks of the reference -> output\reference_audit.csv
python -m udc_ai reference verify --fold 0   # 6) verify the reference BLIND, the test fold first
python -m udc_ai evaluate                    # 7) cross-validated metrics against the reference (§4.5)
python -m udc_ai learn                       # 8) verified rows -> learning examples (feedback.db) + reranker
python -m udc_ai validate "94(460)\"18\""    # utility: validate any notation
```
- To process the sample chosen by `sample`: `python -m udc_ai run --plan output\sample_plan.csv`.
- **The file name** is used as a hint for the title, authors, edition and year (source `filename`). It confirms
  what the PDF already says, and only wins on its own when the text supports it.
- **Useful `run` flags**: `--limit 5`, `--resume` (skips the PDFs already in `--out`), `--ocr`, `--ner`, `--verify` (Crossref/Open Library, annotates
  only), `--offline` (no catalogue or Wikidata lookups), `--no-learning` (neither kNN nor reranker: the clean
  baseline `evaluate` needs) and `--llm` (optional, see §6).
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

### Verifying the reference blind
The reference table (§4.4) is the only truth. Most of its UDCs were proposed by another AI, so they are weak
labels until a person checks them. `reference verify` shows one row at a time (title, authors, date, type…; `o`
opens the PDF) and asks for **your** UDC **before** showing the stored one, so the proposal cannot anchor you.
- Same as the stored one (or one of its accepted alternatives): the row becomes `verificado`.
- Different: Enter keeps yours (the old one goes to `nota_udc`), `s` keeps the stored one, `b` keeps yours and the
  stored one as an accepted alternative.
- `--fold 0` verifies the test fold first (§4.5), so its metrics become human-checked soonest; `--order audit`
  goes by the audit's priority instead. Each row is saved at once (close Excel first).
- `reference audit [results.json]` lists what to look at first: invalid or cancelled notations, a catalogue that
  disagrees, the classifier disagreeing from level 1 or 2, language or form inconsistent with the row.

### 2.2 Music scores
Scores are detected by their **staves** (`udc_ai/documents/music.py`): five evenly spaced lines, repeated, looked
for in a few pages at low resolution.
- This does not depend on the language or the text. In "Sobre las olas", the word "Rosas" used to lead to botany.
- A file is a score if most of the pages looked at have staves with little text. One page is enough if the file
  comes from IMSLP, MuseScore, LilyPond…
- A book **about** music (harmony, orchestration, counterpoint, exercises…) is not a score, even with examples.

For a score, the first suggestion comes from rules within class 78 (every notation checked against the tree):
- **genre or ensemble**, from multilingual keywords: opera `782` (buffa `782.7`, operetta/zarzuela `782.8`),
  sacred `783` (mass `783.21`, requiem/Te Deum `783.29`, psalm `783.27`, oratorio/passion `783.3`, motet `783.4`,
  Gregorian chant `783.51`, chorale `783.53`), vocal (madrigal `784.15`, folk song `784.4`, children's song
  `784.67`, song `784.3`, choir `784.1`), orchestra `785.11`, concerto `785.6`, chamber `785.72-.78`;
- with no keywords, the **staves per system**: 2 keyboard, 3 voice and piano, 4 quartet, 8+ orchestra;
- a solo instrument → `780.8:instrument` (piano, harpsichord, organ, strings, winds, brass, percussion…), with its
  **pitch** when the instrument comes in sizes (`780.643.2.013` alto saxophone, `780.643.1.015.2` bass clarinet).
  "Sonata for flute and piano": the piano accompanies, the flute is the instrument;
- the **form**, joined with `:` (`78.083.2` variations, `78.083.3` toccata, `78.083.6` impromptu, `78.082.1`
  symphony, `78.085.2` waltz, `78.085.3` ragtime…);
- up to two **characteristics** of the edition or the music: piano reduction `78.089.7`, arrangement `78.088`, parts
  `78.089.6`, collected works `78.089.8`, jazz `78.036.9`, ethnic music `78.031.4`, for learning `78.087.5`, solo
  with accompaniment `78.087.2`.

Example: `780.8:780.616.433:78.083.3`. Clefs are left for a later, visual phase: telling them apart needs optical
music recognition; today the register comes from words ("alto", "bass") and the layout from the staves.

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
  weight was calibrated with the 50 blind-classified PDFs: more weight pulls towards neighbouring classes.
- Only the identifier is sent. The answers are cached in `data/lookup_cache.json`.

### 2.4 Wikidata: the work and its people
Some documents say little about their subject in their own text: the first pages of "El Periquillo Sarniento" are
a preface and a copyright notice. `udc_ai/tasks/metadata/wikidata.py` asks Wikidata (`WIKIDATA_ENABLED`; off with
`--offline`):
- **The work, by title**, for every document: accepted only if a label or alias equals the title (in English or the
  document's language) and its kind is a creative work (novel, poem, opera, musical composition…). Its kind, genre,
  language and people (author, composer) go into the `authors` view (weight in `VIEW_WEIGHTS`).
- **Literature**: a class under 821 is rewritten by the UDC rule *821 + language* (`=134.2` → `821.134.2`), with
  the work's original language when Wikidata knows it; the author's country becomes the place auxiliary
  (`WIKIDATA_LITERATURE_PLACE`). "El Periquillo" went from `821.852.51` to `821.134.2(720)`.
- **Scores**: the work's kind and genre ("waltz", "opera buffa") feed the music rules; the composer's country goes
  to `explain.composer`, and to the place auxiliary only with `MUSIC_COMPOSER_PLACE` (the reference uses it only
  for some composers: to be decided by measuring).
- **People by name** are looked up only for scores, keeping people with a musical occupation
  (`WIKIDATA_PEOPLE_BY_NAME`): namesakes are common and the document's meaning did not tell them apart (the James
  Stewart of the calculus book was not among the first 30 results; "Manuel Ponce" the composer tied with a
  researcher).

Only titles and names are sent; the facts are cached in `data/lookup_cache.json`, one request per second at most.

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
| Evaluation folds and test fold | `EVAL_FOLDS`, `EVAL_TEST_FOLD`, `EVAL_STATES`, `LEARN_STATES` (see §4.5) |
| Wikidata | `WIKIDATA_*`, `MUSIC_COMPOSER_PLACE` (see §2.4) |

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
  such as `2-533` included) with their similarity to the document.
- **Reranker**: it gets the `see_also` mark (1 if the class is linked from one of the best candidates) and learns
  from the confirmations how much it is worth.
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
- **Evaluation**: if the reference uses a cancelled main class with **a single** replacement, hitting that
  replacement counts in `clase_principal_top1_con_reemplazos` / `top3_con_reemplazos`. The usual metrics do not
  change; `gold_con_notaciones_canceladas` says how many documents are affected.
- **Pending for calibration**: detect the notation printed in the PDF and add the old label to the replacement's
  text.

### 4.4 Reference table (`reference\referencia.xlsx`)
The correct data for **every PDF in the collection** (`books\`, one folder):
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
- **Resumen**: metrics per version, one column per version, of the suggestions exactly as each run stored them
  (plus "accepting alternatives", first author and cover page). For learning without leakage, use `evaluate`
  (§4.5).

Saving also writes `referencia.csv` (the Libros sheet as text), which **is in git**.

```powershell
python -m udc_ai reference add books                                   # new PDFs -> prefilled 'pendiente' rows
python -m udc_ai reference predictions output\results_v0.1.0.json --as v0.1.0
python -m udc_ai reference evaluate [--solo-verificados]               # -> Resumen sheet
python -m udc_ai reference export                                      # only rewrites referencia.csv
python -m udc_ai reference audit output\results_v0.1.0.json            # what to verify first
python -m udc_ai reference verify --fold 0                             # blind verification (§2.1)
python -m udc_ai reference split                                       # run plans: test fold 0 / the rest (§4.5)
```
Close Excel before running them.
- **`add`** extracts what it can without classifying: file name, metadata, ISBN and copyright year from the first
  pages, publisher, language and first page with content. Review those rows and add their UDC.
- **To compare a new AI**: run it on `books`, store its `results.json` with `predictions --as <name>` and run
  `evaluate` again.
- **Bulk import** uses the reference with `python -m library_server bulk-import plan ... --gold
  ai\reference\referencia.csv` (see `docs/guide.md`).

First version (2026-11-27), 175 PDFs:
- 50 UDCs come from the user's blind sample (the former `books\gold\udc_gold.csv`, merged here on 2026-12-02).
- 125 were decided by Claude (Opus 5.5) from the title page, the copyright page and the table of contents, all
  checked against the tree; Claude also reviewed the bibliographic data.
- Everything is `propuesto` until a person reviews it, except the user's correction of Goldberg.

### 4.5 Evaluation protocol (`evaluate`, `udc_ai/evaluation/protocol.py`)
The classifier learns from confirmed documents (kNN votes, reranker). Scoring a document with a model that already
learnt its answer is **data leakage**: version 1.0.0 was measured that way (its `feedback.db` and `reranker.pkl`
held the same 50 documents it was evaluated on).
- **Folds**: each document goes to fold `int(sha256[:12], 16) % EVAL_FOLDS`. Stable (new PDFs never move the
  others) and with no list to maintain.
- **Cross-validation**: for each fold, the kNN examples and the reranker come only from the other folds; every
  document is predicted once, by a model that never saw it. `--fold N` evaluates one fold only (train/test split).
- **Offline re-ranking**: learning only changes the order of the candidates, and `results.json` keeps them
  (`_candidates`, `KEEP_CANDIDATES`) with the document's embedding. Each fold re-ranks in seconds, with the same
  functions as the classifier: the whole protocol over 175 PDFs takes ~10 s instead of hours.
- **Modes**: `as_run` (the stored suggestions), `zero_shot` (no learning), `knn` (neighbours' vote), `reranker`
  (vote + logistic regression).
- **Truth**: reference rows `propuesto` + `verificado` (`EVAL_STATES`); `--only-verified` uses only the ones a person
  checked. `--learn-states` chooses what the folds may learn from.
- **Limit**: the candidate pool comes from the run; for a pool that depends on nothing learnt, run with
  `--no-learning`.
- **Confidence intervals** (95 %, paired bootstrap, `EVAL_BOOTSTRAP` resamples): the documents are resampled with
  replacement and every mode is measured on the same resample, so the interval of a difference between modes
  says whether it could be chance (an interval that contains 0) or not.
- **A held-out split with real runs**: `reference split [--fold 0]` writes `output\plan_fold0_train.csv` and
  `plan_fold0_test.csv` for `run --plan`. Then `evaluate A.json --versus B.json --fold 0` compares two runs as they
  came out (e.g. the test fold without and with learning from the train fold), with paired intervals.

```powershell
python -m udc_ai reference split                                                   # train / test plans
python -m udc_ai run --plan output\plan_fold0_train.csv --no-learning --out output\results_train.json
python -m udc_ai run --plan output\plan_fold0_test.csv --no-learning --out output\results_test.json
python -m udc_ai learn output\results_train.json                                   # train -> feedback.db
python -m udc_ai run --plan output\plan_fold0_test.csv --out output\results_test_learning.json
python -m udc_ai evaluate output\results_test.json --versus output\results_test_learning.json --fold 0
```

Metrics (`output\metrics.json`):
- `clase_principal_top1/top3`: the main class(es) match in suggestion 1 / in any of the 3; `main_top1/3_accepted`
  also accepts the row's alternatives.
- `notacion_completa_top1`: the whole notation matches (very demanding).
- `hierarchical_precision/recall/f1`: over the chain of main classes from the root (shared ancestors / length of
  the predicted or true chain), micro-averaged; `mean_tree_distance`: steps through the lowest common ancestor.
- `acierto_por_nivel`: `nivel_2: 14/20` = of 20 documents whose truth reaches depth 2, 14 were right down to it.
- `tablas_auxiliares`: per table, how many the truth had, how many were proposed and how many were right.
- `campos`: title (similarity ≥ 0.85), year, language and type.

First measurement (2026-12-02, candidates of v0.1.0, 175 documents, 5 folds; truth mostly AI-proposed):

| | zero-shot | kNN | reranker |
|---|---|---|---|
| Main class top-1 | 5.7 % | 11.4 % | 12.0 % |
| Main class top-3 | 7.4 % | 16.0 % | 14.3 % |
| Hierarchical F1 | 0.50 | 0.57 | 0.57 |
| Mean tree distance | 5.6 | 4.5 | 3.9 |

## 5. Learning from your confirmations
Each confirmation is stored in `data/feedback.db`: the document's embedding, the final notation and the candidates.
Confirmations come from the app (saving an analysed item) or from the reference: `python -m udc_ai learn
[results.json]` turns the reference rows in `LEARN_STATES` (only `verificado` by default) into confirmations and
retrains the reranker. Re-running replaces, never duplicates.
- For a new document, the neighbours you already classified **vote** and re-weight the candidates, with immediate
  effect.
- With ≥ 30 confirmations, a reranker (logistic regression) is trained automatically and learns how much each signal
  weighs. `python -m udc_ai train` forces it and prints the coefficients.
- It is beam search plus neighbours, not a greedy descent, so a first-level error does not propagate.

**From the app**: the library server asks this local service for analyses (`python -m udc_ai serve`, or
`scripts\run_ai.bat`; see `udc_ai/service/server.py`).
- When a person saves an analysed item, its main UDC is taken as a confirmation.
- The analysis is kept in `data/service_cache/<sha256>.json`, so the service can learn later without reading the
  PDF again. `run` writes it too (since 1.2.0), so the PDFs of a bulk import are learnt from when a person confirms
  their UDC in the app. Run `run` on the PC of the service; an older `results.json` gets its entries with
  `run ... --resume` over the same output (it reads no PDF again).
- The model is loaded with the first analysis and freed after `SERVICE_IDLE_MINUTES` (15) without use.
  `serve --idle 0` keeps it loaded from the start.
- To start the service with Windows (no window, log in `logs/ai.log`), use `server\scripts\install_autostart.bat`;
  see `docs/guide.md`, "1.6 Start on boot".

## 5.1 CPU or GPU

Set it with `set UDC_AI_DEVICE=auto` in `scripts\run_ai.local.bat`, a file of your own that `run_ai.bat` calls
(not in git, so `git pull` never clashes with it). The settings block of `run_ai.bat` shows every variable. The choice is made by `udc_ai/service/devices.py`. `GET /health` reports in `device`
which mode is set, where the last piece of work ran and why. In `auto` and `gpu` the service starts CUDA before it
says it is ready (5 s or more), so that `/health` answers at once: the library server waits only 1.5 s for it.

| Mode | What it does | For |
|---|---|---|
| `cpu` (default) | Never touches the GPU; it does not even query it. | A shared PC, until it is known how its owner uses the GPU. |
| `auto` | Uses the GPU **only when it is free**, with a memory cap; otherwise, the CPU. Work goes in chunks (`GPU_CHUNK` texts), and before each chunk the GPU is checked again: if the owner starts using it, the next chunk runs on the CPU and the GPU memory is given back. | A shared PC where another program has priority. |
| `gpu` | Uses the GPU whenever there is a CUDA one, with no cap. | A dedicated server. |

In `auto`, the GPU counts as **busy**, and the work stays on the CPU, if any of these happens:
- other programs use more than `GPU_OTHERS_MAX_GB` of its memory (the Windows desktop alone uses 0.5–1.5 GB);
- its use goes over `GPU_BUSY_UTILIZATION` %. This check needs `pip install nvidia-ml-py`; without it, only the
  memory is checked. The driver gives the use of the whole card, ours included, so it does not count while our
  model is on the card (between the chunks of a job): otherwise our own work would send us to the CPU after every
  chunk. The owner's program still shows by its memory, and between jobs we hold nothing, so each new job checks
  the use again;
- only with `GPU_YIELD_TO_PROCESSES = 1` (and `nvidia-ml-py`): the driver lists any other process on the card.
  It is 0 by default because on Windows the driver (WDDM) lists the desktop's own processes too (`dwm.exe`,
  `explorer.exe`, browsers), so the GPU would always count as busy. A program that really works on the card, such
  as an LLM, takes memory and use, and the two checks above catch it. On a Linux server without a desktop, 1 makes
  `auto` give way to any other compute program, even a small one;
- what the task needs (`EMBEDDING_GPU_GB`) does not fit in `GPU_MAX_MEMORY_GB`, or would leave less than
  `GPU_MIN_FREE_GB` free for the owner.

Five more safeguards:
- In `auto` and `gpu`, the model runs in half precision (`GPU_HALF_PRECISION`), which takes half the memory. It is
  converted on the CPU before it is copied to the card, and copied off the card before it goes back to full
  precision: bge-m3 takes 2.1 GiB in full precision, more than the default cap (1.06 GiB in half).
- In `auto`, PyTorch cannot reserve more than `GPU_MAX_MEMORY_GB`.
- If the work fails on the GPU (out of memory, a CUDA error), the model goes back to the CPU, the GPU memory is
  given back and the job ends on the CPU. `/health` says so ("the GPU failed (...): ran on the CPU").
- In `auto`, the GPU is held only while a job runs: when it ends, the models go back to the CPU (still loaded) and
  the GPU memory is given back, so the owner can start a program that needs almost all of it. The next job moves
  them to the GPU again (~1 s) if it is free.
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

Set these values in `scripts\run_ai.local.bat`, not in `config.py` or `run_ai.bat` (both in git), so a `git pull`
on the server never clashes with them. Each `GPU_*` value has its variable: `UDC_AI_GPU_OTHERS_MAX_GB`,
`UDC_AI_GPU_MIN_FREE_GB`, `UDC_AI_GPU_MAX_MEMORY_GB`, `UDC_AI_GPU_BUSY_UTILIZATION`,
`UDC_AI_GPU_YIELD_TO_PROCESSES`. Left empty, the value in `config.py` applies.

The current values are provisional until they are measured on the real PC.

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
- the evaluation protocol: folds, cross-validation without leakage, hierarchical metrics (`test_protocol.py`);
- the reference audit and the blind verification;
- Wikidata with canned answers (no network), literature by language, the finer music rules;
- `run` and `evaluate`;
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
