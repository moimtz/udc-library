# UDC tree: download and fusion (`udcs-skos.rdf`)

Tools to maintain `udcs-skos.rdf`, the full UDC tree used by the server, the app and the AI. It holds the
hierarchy, the labels, the notes, the combination examples, "See also", the auxiliary type and the cancelled
classes. The tools use only the Python standard library.

**Where things are.** The **final RDF** lives in `shared/data/udc/udcs-skos.rdf`.
- The server reads it with `python -m library_server import-udc`, and the AI through `ai/config.py`.
- Everything else stays in this folder.
- The scripts use these paths by default (the `CONVERSION_DIR`, `GENERATED_DIR` and `SERVER_UDC_DIR` constants in
  `modules/udc_merge.py`), so nothing has to be moved by hand.

```
udc_rdf_conversion/
├── udc_main_tree_fusion.py   the one you run: snapshot → RDF
├── udc_export_txt.py         a separate tool: RDF → .txt (checks, translation review)
├── extra_notes.json          hand-written notes (applied at the end of every fusion)
├── tree_decisions.json       exceptions to the automatic placement of classes (empty by default)
├── udcs-skos.rdf.bak         backup: the RDF before the last fusion (not in git)
├── modules/                  code used by the fusion: udc_merge.py, udc_records.py, udc_cancelled.py
└── generated/                intermediate output of the last fusion (the RDF already holds it; not in git)
```

| In `generated/` | What it is |
|---|---|
| `UDC_hierarchy.txt` | The tree as text, generated from the snapshot (format below). |
| `udc_records.json` | The interpreted class records (same format as `extra_notes.json`). |
| `udc_cancelled.json` | The interpreted cancelled classes. |
| `fusion_report.txt`, `conversion_report.txt`, `udc_records_report.txt`, `udc_cancelled_report.txt` | Reports of the last fusion. |
| `*_es.txt`, `*_es.json` | The same for a download in another language (language suffix). |

`generated/` can be emptied at any time: the server and the AI only read the RDF, and the fusion rebuilds it from
the snapshot. The downloader is `../udc_tree_download/udc_tree_download.js`; snapshots are kept in
`../udc_tree_download/snapshots/`.

## Full update: two steps

1. **Download** in the browser. It takes an estimated 1–2 h and can be paused and resumed another day.
   - **Start**: logged in to UDC Online, on the search page (`search.php`), paste
     `udc_tree_download/udc_tree_download.js` into the console (F12) and press "Start / Continue".
   - **Progress** is saved in the browser (IndexedDB). If the page reloads or the session expires, log in, paste it
     again and press the same button.
   - **At the end** it downloads `udc_snapshot_YYYY-MM-DD.json.gz`; save it in `udc_tree_download/snapshots/`.
   - "Export now" saves a partial one to review. "Delete data" starts from scratch: do it before every new
     download in the same browser, for example in another language.

   The download has four phases:
   - **Phase 1, tree**: `getTreeData.php`, branch by branch. It gets the hierarchy, the order, the labels and each
     record's internal key, which is also used to fetch the 4 notations that contain commas.
   - **Phase 2, records**: a class's record lists **all** its subdivisions with their notes, 100 per page
     (`n=…&p=k&x=1&cs=0&z=-2`).
     - Only classes not yet covered are requested: ~1,000–2,000 requests instead of 72,000.
     - Single digits (`0`, `5`) return only one row, so their children are fetched instead.
     - It first checks that the record of `330.322` brings its example `330.322.014.3`.
   - **Phase 3, search with "Include cancelled"**: the cancelled classes and the list of current notations, by
     notation prefix, 100 results per page.
     - One-digit prefixes announce thousands but show one row, so they are split: `0` → `00`…`09`, `0.`, `0-`…
     - Pages with missing rows are recorded (`diag`).
   - **Phase 4, gaps**: the own record of each current class that did not appear in any record.

   It also saves the names of the interface fields (from the search form: "Scope Note"…) and their language.
2. **Fusion**, in Python (~1.5 min):
   ```
   python udc_main_tree_fusion.py ../udc_tree_download/snapshots/udc_snapshot_YYYY-MM-DD.json.gz
   ```
   - It saves the previous RDF as `udcs-skos.rdf.bak`, writes the intermediate output to `generated/` and the new
     RDF to `shared/data/udc/`. `extra_notes.json` is applied last.
   - Options:
     - `--dry-run`: writes the tree, the JSON and the reports, but not the RDF nor the backup;
     - `--lang xx`: by default, the language detected in the snapshot; see "Another language";
     - `--prune`: deletes from the RDF what is no longer on the site; only with a complete snapshot in English;
     - `--rdf`, `--workdir`, `--backup`, `--decisions`.
3. **Afterwards**:
   - Re-import on the server: `python -m library_server import-udc`, with no path.
   - The AI's index only needs rebuilding if the English text changed. `python -m udc_ai index` checks this itself
     and does nothing if not needed; a download in another language does not change it.

**Backup (`udcs-skos.rdf.bak`).** Every real fusion (not `--dry-run`) copies the server's RDF to
`udc_rdf_conversion/udcs-skos.rdf.bak` just before writing it, and merges from that copy.
- So the backup is always **the version before the last fusion**; it is replaced by itself on every fusion.
- If a fusion goes wrong, recover by copying the `.bak` over `shared/data/udc/udcs-skos.rdf`.
- Careful: two fusions in a row (e.g. English, then Spanish) leave the intermediate state as the backup. To keep a
  given state, copy it under another name first.

**Another language.** The same script works with the interface in any language.
- It recognises rows, pages, counts, icons (`incl_square.png`) and symbols (`◇`, `⇨`) by the HTML structure, not by
  their text.
- **The language is detected** from the snapshot: by the site's subdomain (`es.udc-hub.com` → `es`) or by the field
  names (`ui`).
- The snapshot's `lang` field is not used: it is the page's `<html lang>`, and the Spanish site also says `en`.
- `--lang xx` sets it by hand. If it does not match the detected one, the fusion stops (`--ignore-site-lang` forces
  it), because a Spanish download merged as English would change the hierarchy and the English labels.

Then:
```
python udc_main_tree_fusion.py <snapshot> --dry-run     (check the reports; the first line says the language)
python udc_main_tree_fusion.py <snapshot>
```
- The tree only contributes `@es` labels: the hierarchy is defined by the English download. The record notes come
  in as `@es`; cancelled classes are not touched (they keep a single label, the English one).
- The note names ("Scope Note:", "Nota de…") are the only language-dependent part.
  - The fusion takes them from the snapshot itself: the names in the search form, which are the same as in the
    records.
  - As a fallback, it uses `NOTE_LABELS` in `modules/udc_records.py`.
  - If one is not recognised, it shows under "No reconocido" in `udc_records_report_es.txt`; add it to
    `NOTE_LABELS`.
- Files get a suffix (`UDC_hierarchy_es.txt`, `udc_records_es.json`, `_es` reports), so the English ones are not
  overwritten.

**Tree completed by notation.** The site's tree does not show some current classes that do appear in its records
or in the search; it happened with `903`, `66.047.4/.5`, `598.141/.143`, `599.63` and Guadeloupe. The fusion adds
them by itself, with their notes:
- **parent** = the tightest range that contains the class (`903.01` → `903.01/.08`; `598.141` → `598.131/.143`).
  With no range, the longest existing prefix (`903.36` → `903.3`);
- **position** = the site's order, if some page lists the parent and then the class. Otherwise (the site shows it
  out of place), UDC notation order (`-`, `.0`, `` ` ``, `.1`…`.9`);
- **not added**: current classes with no record and no label, such as the ranges `622.01/.06`, `629.3.01/.08`,
  `681.7.01/.08`;
- **exceptions** go in `tree_decisions.json`:
  - `"exclude": ["notation", …]` to skip a class;
  - `"parent": {"notation": "parent"}` to force its parent;
- `fusion_report.txt` lists every added class with its parent and the criterion (range / prefix).

General rule: when the site contradicts itself, the notation decides.

**Tested** (November 2026) with a snapshot built from the previous download (the site's original tree, records and
search):
- the fusion placed by itself the 56 classes that had been added by hand before;
- it reproduced the tree byte for byte and an identical RDF, except for the date;
- it also runs with `--lang es`.

**First real download** (27–28 November 2026, `es.udc-hub.com`, `udc_snapshot_2026-11-28.json.gz`, no errors):
- downloaded: 71,764 tree nodes, 785 records and 13,514 search pages;
- fusion, with detected language `es` (~1.7 min): 71,867 `@es` labels (no class without a label), 45,445 classes
  with notes, 103 classes placed by notation and 0 unrecognised notes;
- 17 classes that the Spanish site hangs under another parent were not moved, because the English download defines
  the hierarchy;
- the AI's index did not change, since it uses the English text.

## `.txt` format

```
- AUXILIARY TABLES
    -- COMMON AUXILIARY SIGNS
        +, / Table 1a - Connecting symbols. Coordination. Extension
            + Coordination. Addition
```

- One node per line: `notation␠label`. The notation ends at the first space.
- **4-space** indentation per level: no tabs and no skipped levels. Notations cannot repeat.
- Lines that start with dashes (`-`, `--`, `---`, `----`) are group headings. In the RDF they have **no notation**
  and are identified by the number of dashes.
- 4 notations contain commas and cannot be cut at the first space: `+, /`, `:, ::, []`, `*, A/Z` and
  `-1/-9,.01/.09, \`0/\`9`. They are listed in `COMMA_NOTATIONS` in `udc_merge.py`; if another one appears, the
  script stops and says which one to add.
- Encoding: UTF-8, with or without BOM.

## Running parts by hand

The fusion does all of this by itself. These commands are for one-off cases, run from this folder
(`D` = `../../shared/data/udc`, `G` = `generated`).

- Add the labels of a language from a `.txt`. This does not change the hierarchy; a previous label that changes is
  kept as a `hiddenLabel`:
  ```
  python modules/udc_merge.py --rdf D/udcs-skos.rdf --txt UDC_hierarchy_de.txt --lang de
  ```
- Update the structure from an English `.txt`. This creates, moves and reorders nodes and never deletes notes;
  `--prune` deletes what is not in the `.txt`, and should only be used with the full tree:
  ```
  python modules/udc_merge.py --rdf D/udcs-skos.rdf --txt G/UDC_hierarchy.txt --lang en
  ```
- Re-interpret `*.jsonl.gz` parts without the fusion. Both write to `G`:
  - `python modules/udc_records.py --parts folder` (lines `{"n": notation, "h": html}`);
  - `python modules/udc_cancelled.py --parts folder` (lines from phase 3).

`udc_merge.py` options:

| Option | Effect |
|---|---|
| `--lang xx` | Language of the `.txt` labels (default `en`). |
| `--mode structure\|labels` | Forces the mode (default `structure` with `--lang en`, `labels` otherwise). |
| `--prune` | (structure) deletes the nodes missing from the `.txt`. |
| `--keep-langs en,de` | Drops literals in other languages from the input RDF. |
| `--notes file.json` | Extra notes (default: this folder's `extra_notes.json`, if present). |
| `--records file.json` | Class records (default `G/udc_records.json`, if present). Applied **before** `--notes`. |
| `--cancelled file.json` | Cancelled classes (default `G/udc_cancelled.json`, if present). Without it, the ones already in the RDF are kept. |
| `--out file.rdf` | Output (default: overwrites `--rdf`, with a `.bak` next to it). |
| `--report file.txt` | Report (default `G/conversion_report.txt`). |
| `--dry-run` | Only writes the report; does not touch the RDF. |

## Hand-written notes: `extra_notes.json`
They are applied on every run (they are idempotent), so they are never lost when regenerating. Key = notation (or
`heading-N` for a heading):

```json
{
  "-1/-9,.01/.09, `0/`9": {
    "nodeType": "info",
    "prefLabel": {"es": "Información sobre las tablas auxiliares especiales"},
    "scopeNote": {"en": "…", "es": "…"},
    "applicationNote": {"en": "…"},
    "example": {"en": ["62-242-436    Engine pistons - spherical"]}
  }
}
```

- Each field replaces the values of that language. An empty text is ignored and flagged in the report.
- Accepted fields: `nodeType`, `auxType`, `prefLabel`, `scopeNote`, `applicationNote`, `informationNote`,
  `includingNote`, `example` and `related` (a list of notations; it replaces the node's list).
- **Precedence**, per node and field: what the RDF already has < `udc_records.json` < `extra_notes.json`; the
  hand-written one always wins.
  - A present, non-empty field replaces the previous value; an empty one deletes nothing.
  - To **remove** data that was already merged, start again from the backup or from an earlier version of the RDF.

## UDC Online class records (`modules/udc_records.py`)

Each class has a record in UDC Online with information the tree does not have: notes, "Including", references and
the `◇` boxes of **combination examples** (e.g. in `330.322`: `330.322.014.3 Net investment`).
- They are not tree nodes; they are stored as notes of the node that shows them.
- The HTML is stored almost raw in the snapshot. If the interpretation needs fixing, fix `udc_records.py` and run
  the fusion again with the same snapshot, without downloading.

How each record is read:
- **Layout**: a class's record shows the class (in bold) and **all** its subdivisions, each with its hidden panel
  (`div id="rdNNN"`), 100 per page.
  - If a class appears in several records, its own record is used, if it has one.
  - The report warns when two records differ.
- **Auxiliary type**: the notation cell has the CSS class `aux-cell` (common auxiliary) or `spec-aux-cell` (special
  auxiliary) → `auxType` (`common` / `special`; no value = main table).
- **Notes**:
  - next to the label, the box icon (`incl_square.png`) → `includingNote`;
  - in the panel, the paragraphs `Scope Note:` / `Application Note:` / `Information Note:` (or their names in another
    language) → `scopeNote` / `applicationNote` / `informationNote`;
  - `◇` rows → `example` (`notation␣␣␣␣text`); `⇨` rows → `related`.
- **Hyphens**: UDC Online writes the hyphens in notations as non-breaking hyphens (U+2011: `2‑1`); they are
  converted to `-`.
- **Anything unrecognised** (another icon, another note, a paragraph with no label…) goes under "No reconocido" in
  the report. If something shows up there, extend the script; do not edit the JSON.
- **`related` links** to notations that are not in the tree are dropped and listed in the report.

November 2026 download (with earlier scripts): 71,803 records, 0 errors and 0 unrecognised elements.
- Data in 21,709 classes: Scope note 1,627, Application note 1,389, Information note 908, Including 11,481, 7,210
  combination examples in 2,791 classes, and 8,336 see-also links.
- Usual warnings in the report:
  - ~1,050 labels differ between record and tree, almost always a final full stop or `º`/`°`; the tree's is kept;
  - the site lists some classes out of place: Guadeloupe's `(729.741.…)` appear under Saint Kitts and `(728.4)`,
    and those of `66.047.4/.5` under `599.63`.

## Cancelled classes (`modules/udc_cancelled.py`)

UDC Online keeps the classes cancelled since 1993 and shows them when searching with "Include cancelled". In
November 2026:
- 12,287 notations and 12,309 cancellations;
- 22 with no replacement and 3,219 with several;
- 335 cancelled notations were reused with another meaning, e.g. `94`.

```
568  x [2011, E&C33] Sauropsida (fossil). Synapsida (fossil)  → 56; 598
```

Each line has:
- the cancelled notation, the year and the *Extensions and Corrections* (E&C) issue;
- the old label;
- the classes that replace it, from 0 to 12 ("No replacement" if there are none).

They are used to convert books classified with old editions. udcc.org publishes yearly files, but only from 1994 to
2011; UDC Online also has the later ones.

The report `udc_cancelled_report.txt` lists:
- unrecognised formats;
- prefixes whose counts do not add up;
- replacements that are not tree classes (e.g. combinations such as `94(4/9)`);
- cancelled notations that exist again today;
- the comparison of the search's **current** notations with the tree.

It is normal for some pages to bring fewer rows than announced: the site announces more than it shows (in the `.00x`
table the count is doubled).

In the RDF they go **outside the hierarchy**, as `udcx:CancelledClass` (not `skos:Concept`), so that the app, the
server and the AI do not read them as classes. The same notation can be cancelled and reused.

```xml
<udcx:CancelledClass rdf:about="urn:udc:cancelled:568%402011">
  <udcx:cancelledNotation>568</udcx:cancelledNotation>
  <rdfs:label xml:lang="en">Sauropsida (fossil). Synapsida (fossil)</rdfs:label>
  <owl:deprecated rdf:datatype="…#boolean">true</owl:deprecated>
  <udcx:cancelledYear rdf:datatype="…#integer">2011</udcx:cancelledYear>
  <udcx:cancelledIn>E&amp;C33</udcx:cancelledIn>
  <udcx:replacedByNotation>56</udcx:replacedByNotation>
  <dct:isReplacedBy rdf:resource="urn:udc:56"/>
  …
</udcx:CancelledClass>
```

- `udcx:replacedByNotation` keeps every replacement in order, including those that are not tree classes.
- `dct:isReplacedBy` links only those that are.
- Optional: `udc:includingNote` and `udcx:replacementNote`.

## What the RDF contains

| Data | Property | Notes |
|---|---|---|
| Identifier | `rdf:about` = `urn:udc:` + encoded notation (`urn:udc:62-1%2F-9`) | Computed from the notation. Headings: `urn:udc:heading-1`…`-4`. |
| Notation | `skos:notation` | Absent in headings. |
| Label | `skos:prefLabel@xx` | If the chosen language is missing, use `en`. |
| Parent / children | `skos:broader` / `skos:narrower` | Roots: `skos:topConceptOf`. |
| Order among siblings | `udcx:order` (`urn:udc:ext#order`) | Integer from 0, in `.txt` order. |
| Node type | `udcx:nodeType` | `heading` (a group with no notation) or `info` (informative, not assignable). No value = a normal class. |
| Auxiliary type | `udcx:auxType` | `common` or `special`, from UDC Online's mark. No value = main table. |
| Scope note | `skos:scopeNote@xx` | |
| Application note | `udc:applicationNote@xx` (`http://udcdata.info/udc-schema#`) | Includes the UDC Summary's former `skos:note`. |
| Information note | `udc:informationNote@xx` | Context (e.g. other names of a language). |
| Including | `udc:includingNote@xx` | Concepts included in the class ("Including …"). |
| Examples | `skos:example@xx` | Format `notation␣␣␣␣text`. These are the `◇` boxes (combination examples). |
| See also | `skos:related` | |
| Earlier labels | `skos:hiddenLabel@xx` | For search only. |
| Cancelled classes | `udcx:CancelledClass` (apart from the concepts) | Used by the server, the app and the AI. |

History: the RDF started from the UDC Summary (en/fi/sv, ~2,400 classes) and was merged with UDC Online's full tree
(November 2026; 2,425 classes inherited notes from the Summary). Current state: 71,867 classes and 12,309
cancellations.

## Checks after each fusion
1. `fusion_report.txt` and `conversion_report.txt`: running the fusion again with the same snapshot must give 0
   created and 0 changed.
2. Structure round trip, from this folder:
   ```
   python udc_export_txt.py --rdf ../../shared/data/udc/udcs-skos.rdf --out check.txt
   fc /b check.txt generated\UDC_hierarchy.txt
   ```
3. Optionally, with rdflib (in `ai/.venv`): the file loads in ~20 s.

## Warnings
- With ~72,000 nodes, computing the AI's embeddings (`python -m udc_ai index`) with bge-m3 on a CPU takes hours.
- After each fusion, re-import on the server (`python -m library_server import-udc`) so the app sees the changes.
