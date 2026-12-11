# Design of UDC Library

How the library works inside. This is optional reading: to install and use it, [guide.md](guide.md) is enough. The
API is described in [shared/contracts/api.md](../shared/contracts/api.md).

## Main decisions

- **Source of truth**: the server's SQLite database (`server/data/library.db`).
  - The PDFs are **never modified**.
  - Every day the server copies the database (7 copies are kept) and exports one JSON per item to
    `data/backups/json/`, as a human-readable backup.
- **Data model = Zotero**: item types, fields, creator roles and their labels come from Zotero's official
  `schema.json` (see "Item data"). Whatever has no field goes to Extra, as Zotero recommends.
- **Files**: they go in the flat folder `data/library/`.
  - Each one is named after its citation key: `garciaIntroduccionTeoriaConjuntos1998.pdf`, with a suffix a, b, c
    when two collide.
  - An item's supplementary files are named `key_s1.pdf`, `key_s2.pdf`...
- **Search**: it runs on the server (`server/library_server/library/search.py`).
  - By UDC number: with subdivisions and inside combinations.
  - By text: words in any order, phrases, OR, AND, exclusions and wildcards, ignoring accents.
  - With a few thousand items it is instantaneous.
  - SQLite FTS5 is not used, because it allows neither the notation searches nor exact highlighting. It can be
    added if the library ever grows past ~20,000 items.
- **UDC**: a book can have a compound notation (`004.8:61`) and then appears in several branches.
  - The tree is the full one, with ~72,000 classes, generated in `tools/udc_rdf_conversion/`.
  - Each class's notes (Scope note, Application note, Information note, Including, combination examples, See also)
    are shown in an information window.
- **Users**: the library is **shared**. There are three roles:
  - `admin`: also manages the users;
  - `editor`: adds, edits and deletes;
  - `viewer`: searches and opens.
- **Local cache**: opening a file downloads it to the device's cache.
  - Files marked "Keep offline" are never deleted.
  - The rest are evicted, least recently used first, when the limit is exceeded (2 GB by default, in Settings).
- **Trash**: the server keeps deleted items for 30 days (`BUDC_TRASH_DAYS`) and then deletes them for good.
- **Autofill**:
  - It looks for a DOI, ISBN or arXiv ID in the first and last pages of the PDF and queries Crossref, Open Library
    and arXiv.
  - Each value arrives with its source and never overwrites what a person confirmed.
  - The AI ("Analyze" button) also proposes the type, the fields and the UDC from the PDF itself.

## Item data (Zotero schema)

- **Catalog**: the catalog comes from two files, which the AI service reads too.
  - `shared/data/zotero/schema.json` is Zotero's official file (zotero/zotero-schema, version 45), copied as is.
  - `zotero_overlay.json` adds only what is specific to this library: enabled types, each field's help, control
    kind and hidden fields.
  - At start-up the server compares the schema version and a fingerprint of the overlay with the stored ones. If
    they changed, it updates the tables `item_types`, `fields`, `item_type_fields`, `creator_types` and
    `item_type_creators`.
  - It never deletes what existing items use: a field Zotero removes becomes `obsolete` (read-only).
  - **Updating Zotero = replacing `schema.json` and restarting.**
- **Types**: all 37 Zotero types are seeded.
  - Enabled, the only ones for new items: artwork, book, bookSection, case, conferencePaper, dictionaryEntry,
    encyclopediaArticle, journalArticle, letter, magazineArticle, manuscript, map, newspaperArticle, patent,
    preprint, presentation, report, standard, statute, thesis.
  - Others are enabled by editing `enabled_types` in the overlay.
  - Music scores: book (or manuscript) with `Type: musical_score` in Extra.
- **Values in rows**: `items` keeps only the citation key, the type and derived columns for sorting and filtering
  (`sort_title`, `sort_creator`, `date_sort`, `year`, `language`). Everything else has its own table:
  - each field is a row of `item_fields`, with `value`, `norm` (ISO date, ISBN-13, lower-case DOI, language code),
    `source`, `confidence` and `confirmed`;
  - creators go in `item_creators`;
  - notations go in `item_udc`, and the tree nodes they touch, derived from them, in `item_udc_nodes`;
  - tags go in `tags` / `item_tags`, and notes in `item_notes`.

  SQLite triggers prevent saving a field or a role that the type does not allow.
- **Provenance**: what a person types is `manual` and confirmed.
  - When a record is saved, the automatic values the person leaves as they are become confirmed, keeping their
    source.
  - An automatic process never overwrites a confirmed value: it returns it as a suggestion.
  - Over an unconfirmed value, it only writes if it is more confident.
- **Type change**: nothing is lost. Each value, in this order:
  - stays in its field;
  - or goes through its base field (`university` → `publisher` → `institution`);
  - or is appended to Extra as `Label: value`.

  Creators whose role the new type lacks get its primary role or `contributor`.
- **Files**: they go in `attachments`.
  - Each item has one main file, which gives the cover.
  - It can also have labelled supplementary files: PDF only for now, counted in `BUDC_MAX_STORAGE_GB`.
- **Extra**: a `longtext` field like any other. Its `Variable: value` lines are read when exporting and citing
  (`Type: musical_score`, `DOI: ...` in types with no DOI field); otherwise it is free text, and no automatic
  process rewrites it.
- **Citation key**: Zotero's `citationKey` is `items.citekey` (also the base of the file names), so the field is
  hidden in the form to avoid two keys.
- **Duplicates**: when an item or a file is added, the server looks, in this order, for the same file (`sha256` of
  any attachment, also in the trash), the same DOI (field or `DOI:` in Extra) or ISBN, and a very similar title
  with the same first creator and year.
- **Out of scope for now**: authority control of people (the same author across items), collections and a
  per-field change history.

## The UDC tree in the database

`python -m library_server import-udc` reads `shared/data/udc/udcs-skos.rdf` with all its languages.

- **Per class**, the `udc_nodes` table stores:
  - notation and parent;
  - labels per language;
  - global order (depth-first, following `udcx:order`);
  - type: `heading` is a heading with no notation (MAIN TABLES); `info` is an informative node that cannot be
    assigned;
  - notes: JSON with `scope`, `app`, `info`, `including` and `examples` per language, plus `related`.
- **Cancelled classes** in the RDF (`udcx:CancelledClass`) go to `udc_cancelled`: notation, year, E&C issue, old
  label, "Including", replacements and note. They are not part of the tree.
- **Re-importing** replaces the whole tree and links the books to their classes again.

The importer also accepts the original UDC Summary (`udcsummary-skos.rdf`): without `skos:broader`, it infers the
parent from the notation. The UDC Summary is © UDC Consortium under the CC BY-SA 3.0 licence; the app shows the
attribution in "About".
