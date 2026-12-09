"""
SETTINGS OF THE AI SERVICE (udc_ai)
===================================
Almost everything you may want to tune is in this file:

  1. ZOTERO_ITEM_TYPES  -> Zotero item types and fields (read from Zotero's schema.json; not edited here).
  2. CRITICAL_FIELDS    -> fields that mark a record "incomplete" when missing.
  3. DOCTYPE_RULES      -> keywords that detect the document type.
  4. FORM_BY_DOCTYPE / FORM_BY_TEXT -> rules of the auxiliary table of form (0...).
  5. LANG_UDC / TERRITORY_UDC / PLACE_ALIASES -> exceptions for languages and places (the rest comes from CLDR).
  6. Classification thresholds and weights (to be calibrated with real data).
"""
import os
from pathlib import Path

# ----------------------------------------------------------------- paths
BASE_DIR = Path(__file__).resolve().parent
DATA_DIR = BASE_DIR / "data"
OUTPUT_DIR = BASE_DIR / "output"
BOOKS_DIR = BASE_DIR / "books"                # the test PDFs (copyrighted: never in git)
# The reference table: the correct data and UDC of every PDF in books/, one row per file (by SHA-256).
# It is the single source of truth for evaluation and verification (udc_ai/evaluation/reference.py).
REFERENCE_XLSX = BASE_DIR / "reference" / "referencia.xlsx"
SHARED_DATA = BASE_DIR.parent / "shared" / "data"   # data shared with the server and the tools
UDC_RDF = SHARED_DATA / "udc" / "udcs-skos.rdf"   # written by the tree fusion (tools/udc_rdf_conversion)
INDEX_DIR = DATA_DIR / "index"                # embeddings of the tree (rebuilt by themselves)
FEEDBACK_DB = DATA_DIR / "feedback.db"        # confirmations ONLY; never touches the library database
RERANKER_PATH = DATA_DIR / "reranker.pkl"
SERVICE_CACHE = DATA_DIR / "service_cache"     # `serve`: one JSON per analysed PDF (to learn when saved)
SERVICE_HOST = "127.0.0.1"                     # `serve` listens on this PC only (the server is next to it)
SERVICE_PORT = 8766
SERVICE_IDLE_MINUTES = 15                       # `serve`: the models (~3-4 GB) load with the first analysis and
                                                # are freed after these idle minutes; 0 = load at start, never free

# ------------------------------------------------------------ embeddings
EMBEDDING_MODEL = "BAAI/bge-m3"                # ~2.3 GB, multilingual. Lighter fallback: "intfloat/multilingual-e5-small"

# ------------------------------------------------- CPU / GPU (udc_ai/service/devices.py; see ai/README.md)
# Where the models' work runs (can also be set with the UDC_AI_DEVICE environment variable):
#   "cpu"   never use the GPU. The default: on a shared PC the GPU belongs to its owner.
#   "auto"  use the GPU only while nobody else does, with a memory cap; if another program takes it, the next
#           chunk of work runs on the CPU, and goes back to the GPU when it is free again.
#   "gpu"   use the GPU whenever there is one (a dedicated server); the CPU only without a CUDA GPU.
# "auto" and "gpu" need PyTorch with CUDA (see ai/README.md); without it everything runs on the CPU.
DEVICE_MODE = "cpu"
GPU_INDEX = 0                  # which card (0 = the first one)
GPU_MAX_MEMORY_GB = 2.0        # auto: the most GPU memory reserved (bge-m3 in half precision uses ~1.2 GB)
GPU_BUSY_UTILIZATION = 10      # auto: above this % of use by others, the GPU counts as busy (needs nvidia-ml-py)
GPU_MIN_FREE_GB = 1.0          # auto: memory always left free for the owner, besides ours
GPU_OTHERS_MAX_GB = 1.0        # auto: if other programs use more than this, the GPU is in use. The Windows desktop alone
                               # takes ~0.5-1.5 GB: tune it to what nvidia-smi shows with the PC idle
GPU_YIELD_TO_PROCESSES = 0     # auto: 1 = also give way to any other process the driver lists on the card (needs
                               # nvidia-ml-py). Leave 0 on Windows: there the driver (WDDM) lists the desktop too
                               # (dwm.exe, browsers...), so the GPU would always count as busy. The memory and use
                               # checks above already catch a program that really works on the card


def _env_number(name: str, default):
    """A number from the environment (set in scripts\\run_ai.bat on the server), else the default above: the PC's
    own tuning stays out of this tracked file."""
    raw = os.environ.get(name, "").strip()
    if not raw:
        return default
    try:
        return type(default)(float(raw)) if isinstance(default, int) else float(raw)
    except ValueError:
        print(f"Ignoring {name}={raw!r}: not a number.")
        return default


GPU_INDEX = _env_number("UDC_AI_GPU_INDEX", GPU_INDEX)
GPU_MAX_MEMORY_GB = _env_number("UDC_AI_GPU_MAX_MEMORY_GB", GPU_MAX_MEMORY_GB)
GPU_BUSY_UTILIZATION = _env_number("UDC_AI_GPU_BUSY_UTILIZATION", GPU_BUSY_UTILIZATION)
GPU_MIN_FREE_GB = _env_number("UDC_AI_GPU_MIN_FREE_GB", GPU_MIN_FREE_GB)
GPU_OTHERS_MAX_GB = _env_number("UDC_AI_GPU_OTHERS_MAX_GB", GPU_OTHERS_MAX_GB)
GPU_YIELD_TO_PROCESSES = _env_number("UDC_AI_GPU_YIELD_TO_PROCESSES", GPU_YIELD_TO_PROCESSES)
GPU_CHUNK = 64                 # texts per chunk: CPU/GPU is decided again between chunks (smaller = gives way sooner)
GPU_HALF_PRECISION = True      # on the GPU, half precision (fp16): half the memory, the same practical result
EMBEDDING_GPU_GB = 1.5         # GPU memory the embedding model needs
LOW_PRIORITY = True            # the process runs at "below normal" priority: the PC serves its owner first
LABEL_LANGS = ["en", "sv", "fi"]               # preference order of the RDF labels

# ------------------------------------------------------------ PDF reading
HEAD_PAGES = 6              # pages WITH CONTENT read at the start (empty ones do not count)
TAIL_PAGES = 3              # pages with content read at the end
SCAN_LIMIT = 40             # most pages scanned (from each end) looking for content
# Readable text (the PDF's text layer or the OCR result): at least BLANK_MAX_CHARS letters/digits and
#  - long page (>= LONG_PAGE_TOKENS words): language detector confidence >= MIN_LANG_CONF
#    (real text ~1.0; OCR junk over music, engravings, decorated covers or manuscripts <= 0.65);
#  - short page (title page): share of characters in letter-only words >= MIN_TEXT_QUALITY.
BLANK_MAX_CHARS = 10        # a "TITLE / Author" title page already counts
LONG_PAGE_TOKENS = 40
MIN_LANG_CONF = 0.9
MIN_TEXT_QUALITY = 0.45
OCR_GIVE_UP = 4             # pages in a row with no readable text after OCR => stop searching at that end
# Empty page = no readable text and almost no ink: it is rendered at BLANK_DPI and the share of pixels clearly
# darker than the background is measured (plain covers, endpapers, ink showing through from the other side).
BLANK_INK = 0.003
BLANK_DPI = 40
OCR_MAX_ATTEMPTS = 20      # most pages sent to OCR per document (including probes and unreadable pages)
OCR_PROBE_PAGES = 3         # pages used to detect the language/script
OSD_MIN_CONF = 5.0          # minimum OSD confidence to accept a non-Latin script
# Tesseract languages: "auto" detects the language per document (first page with OCR_PROBE, then the detected
# language + English; if the text is not Latin, the script through OSD). Or a fixed string, e.g. "spa+eng".
OCR_LANGS = "auto"
OCR_PROBE = "script/Latin"  # model for the first pass (covers every Latin-script language)
OCR_FALLBACK = "eng"        # without tessdata_fast or a reliable detection (with tessdata_fast: script/Latin)
OCR_DPI = 300               # render resolution for OCR
# tessdata_fast models (every language + the script/ folder). The first folder that has them is used: the
# Tesseract program's and, failing that, data/tessdata. Without them, the first of those with English only.
TESSERACT_EXE = r"C:\Program Files\Tesseract-OCR\tesseract.exe"   # only for OSD (detecting the script)
def _tessdata_dir(dirs) -> str | None:
    """The first folder with the tessdata_fast models; else the first with at least English (a plain Tesseract
    install: OCR in OCR_FALLBACK). None only when there is no Tesseract data at all: PyMuPDF then looks for it by
    running "tesseract" from the PATH, which fails when the installer did not add it there."""
    dirs = [Path(d) for d in dirs]
    for need in (Path("script") / "Latin.traineddata", Path("eng.traineddata")):
        found = next((d for d in dirs if (d / need).exists()), None)
        if found:
            return str(found)
    return None


TESSDATA_DIR = _tessdata_dir((Path(TESSERACT_EXE).parent / "tessdata", DATA_DIR / "tessdata"))

# ----------------------------------------------------- UDC classification
# Music scores: visual detection of staves (udc_ai/documents/music.py)
SCORE_SAMPLE_PAGES = 6      # pages spread over the document that are looked at (fast: rendered at SCORE_DPI)
SCORE_DPI = 80
SCORE_LINE_FRAC = 0.35      # share of the width a staff line must cover
SCORE_MIN_STAVES = 3        # staves per page to count it as a score page
SCORE_MIN_PAGES_FRAC = 0.5  # share of the pages looked at that must be score pages
SCORE_MAX_GAP_FRAC = 0.009  # max. gap between lines (share of the height): staff ~0.006, text line ~0.012
CATALOG_UDC_CONFIDENCE = 0.8  # UDC assigned by a library catalogue (MARC 080)
SCORE_RULES_CONFIDENCE = 0.6 # confidence shown for the music class deduced by rules
SCORE_MAX_TEXT = 1000      # max. characters of text on a score page
FRONT_MIN_CHARS = 60       # title + abstract shorter than this: the "front" view is completed with the first pages
# Weight of each "view" of the document when comparing it with the tree.
VIEW_WEIGHTS = {"front": 0.45, "toc": 0.20, "body": 0.25, "tail": 0.10,
                # catalogue subjects (Open Library, Crossref, arXiv). Calibrated on 2026-11-24 with the gold set
                # (12 docs with an identifier): 0.3 = the same exact hits as without subjects and +5 area levels;
                # 0.6 pulled towards neighbouring classes (Roth -> mathematical logic).
                "subjects": 0.30,
                # what Wikidata says about the authors (occupations, country, dates). Provisional: to calibrate.
                "authors": 0.15}
# Lookup by identifier (udc_ai/tasks/metadata/enrich.py): ISBN/DOI/arXiv -> fields, subjects, LC/Dewey and catalogue UDC.
ENRICH_ONLINE = True        # `run --offline` turns it off
ENRICH_CONFIDENCE = 0.9     # confidence of the fields found by identifier (wins over what the PDF gives)
ENRICH_UDC_CATALOGS = True  # query national catalogues that carry UDC (today: the National Library of Poland)
ENRICH_TIMEOUT = 20
# Wikidata (udc_ai/tasks/metadata/wikidata.py): facts about the people named in the document (occupation,
# nationality, life dates). Only the person's name is sent; the answers are cached in data/lookup_cache.json.
#  - "authors" view: "novelist; Mexico; 1776-1827" pulls a novel towards literature even when its text says little.
#  - literature (82...): the author's country becomes the place auxiliary, e.g. 821.134.2(720) for a Mexican novel.
#  - music scores: the composer's country and dates go to the explanation and, if MUSIC_COMPOSER_PLACE, to the
#    place auxiliary (to be decided by measuring: the reference uses it only for some composers).
WIKIDATA_ENABLED = True
WIKIDATA_MAX_PEOPLE = 2      # people looked up per document (the first authors)
# Looking people up by NAME is unreliable: namesakes are common and the meaning of the document does not tell
# them apart (measured: "Manuel Ponce" the composer and a researcher scored the same against a song; the James
# Stewart who wrote the calculus book was not even among the first 30 results). So, by default, names are looked
# up only for music scores, keeping only people with a musical occupation. The work lookup by title is precise
# (an exact title and a creative-work kind) and its people come with it, so it runs for every document.
#   "scores": only for scores, musical occupations only · "all": every document, the namesake closest in meaning
#   (WIKIDATA_PERSON_MIN_SIM) · "none": never
WIKIDATA_PEOPLE_BY_NAME = "scores"
WIKIDATA_PERSON_MIN_SIM = 0.45
MUSIC_OCCUPATIONS = ("composer", "musician", "pianist", "organist", "violinist", "guitarist", "conductor",
                     "songwriter", "singer", "harpsichordist", "cellist", "music arranger", "lyricist")
WIKIDATA_LITERATURE_PLACE = True
MUSIC_COMPOSER_PLACE = False
K_FLAT = 40                 # candidates from the flat search
BEAM_WIDTH = 5              # branches kept open in the beam search
MAX_DEPTH = 22              # max. tree depth (21, at 598.192.162) + 1; the loop ends earlier when there are no children
# An example node (origin='example') is only proposed if its similarity beats its host node's by at least this
# margin; otherwise the host is proposed. To be calibrated with real data.
EXAMPLE_MARGIN = 0.0
# "See also" (skos:related, both ways): the best SEE_ALSO_FROM candidates bring their linked classes (main table
# only) as new candidates; they compete with the same formula, and the reranker gets the "see_also" mark. Each
# suggestion lists up to SEE_ALSO_MAX links (any table) in "ver_tambien". 0 = off.
SEE_ALSO_FROM = 10
SEE_ALSO_MAX = 5
# Starting weights (before there are enough confirmations to train the reranker).
DEFAULT_WEIGHTS = {"sim": 1.0, "path": 0.5, "knn": 0.6, "depth": 0.02}
SOFTMAX_TEMP = 0.08         # turns scores into a relative "confidence"
LOW_CONFIDENCE = 0.35       # top-1 confidence below this => low-confidence warning
MIN_SIM = 0.30              # minimum top-1 similarity (calibrate with real data)
# A second subject with ':' only if its score is within this distance of the top-1's AND it is in another
# branch from the 2nd level on (not 537.3:537.6). Scores are around 0.8, so a ratio would not work.
SECOND_TOPIC_MAX_GAP = 0.01
MIN_SUGGEST_DEPTH = 2       # do not suggest 1-digit classes (0-9): they are too general
KNN_K = 7
KNN_MIN_SIM = 0.55
RERANKER_MIN_EVENTS = 30    # confirmations needed to train the reranker
KEEP_CANDIDATES = 50        # ranked candidates stored per document (_candidates): what `learn`, the reranker and
                            # the offline evaluation (`evaluate`) can re-rank without reading the PDF again

# ------------------------------------------------------------ evaluation (udc_ai/evaluation/protocol.py)
# Each document goes to a fold by its SHA-256 (stable: adding PDFs never moves the others). In cross-validation
# the kNN examples and the reranker of a fold come ONLY from the other folds: no document is scored with what
# was learnt from itself. EVAL_TEST_FOLD is the held-out fold for a single train/test split and the first one
# to verify by hand (reference verify --fold).
EVAL_FOLDS = 5
EVAL_TEST_FOLD = 0
# Reference rows that count as truth: "propuesto" (filled in by an AI or a catalogue) and "verificado" (by a person).
EVAL_STATES = ("propuesto", "verificado")
LEARN_STATES = ("verificado",)   # `learn`: only rows checked by a person become learning examples
# Confidence intervals: documents resampled with replacement this many times (paired bootstrap, 95 %).
EVAL_BOOTSTRAP = 2000

# Auxiliaries proposed by embeddings (experimental): minimum similarity and margin over the 2nd one.
# common went from 0.45 to 0.60: with the real bge-m3, "-026" (sim 0.48-0.53) came out as noise. To calibrate.
AUX_MIN_SIM = {"common": 0.60, "special": 0.45, "viewpoint": 0.50}
AUX_MARGIN = 0.03
# Standard citation order of the common auxiliaries after the class: place, time, form, language.
AUX_ORDER = ["place", "time", "form", "lang"]

# Place and time
PLACE_MIN_SCORE = 3.0       # minimum weighted score (title x5, abstract x2, contents x1.5, text x1)
PLACE_DOMINANCE = 2.0       # the 1st must double the 2nd
TIME_MIN_MENTIONS = 2

# ---------------------------------------------------------- verification
CROSSREF_MAILTO = ""        # your e-mail for Crossref's "polite pool" (optional)
VERIFY_TYPES = {"journalArticle", "book", "conferencePaper"}   # types that do live in catalogues
VERIFY_MIN_SIM = 0.90       # title >= this => "verificado"; < 0.60 => "conflicto"
VERIFY_CONFLICT_SIM = 0.60

# ------------------------------------------------------------- LLM (optional)
LLM_ENABLED = False
LLM_BASE_URL = "http://localhost:11434/v1"     # Ollama / llama.cpp / any OpenAI-compatible endpoint
LLM_MODEL = "qwen3.5:9b"
LLM_MAX_CHARS = 6000

# =========================================================== 1. ZOTERO SCHEMA
# Not edited here: it comes from Zotero's official schema.json and zotero_overlay.json (enabled types), the same
# files the server uses (shared/data/zotero/), so the AI, the server and the app never diverge.
# The extractor produces a wide set of fields; only those the detected type allows are kept in "fields". The
# rest goes to "unmapped" (nothing is lost). "creators", "tags" and "extra" are always allowed.
ZOTERO_DIR = SHARED_DATA / "zotero"


def _load_zotero():
    import json
    schema = json.loads((ZOTERO_DIR / "schema.json").read_text(encoding="utf-8"))
    overlay = json.loads((ZOTERO_DIR / "zotero_overlay.json").read_text(encoding="utf-8"))
    enabled = overlay["enabled_types"]
    hidden = set(overlay.get("hidden_fields", []))
    by_type = {t["itemType"]: t for t in schema["itemTypes"]}
    types = {code: ["creators"] + [f["field"] for f in by_type[code]["fields"] if f["field"] not in hidden]
             for code in enabled}
    primary = {code: next((c["creatorType"] for c in by_type[code]["creatorTypes"] if c.get("primary")), "author")
               for code in enabled}
    return types, primary


ZOTERO_ITEM_TYPES, PRIMARY_CREATOR = _load_zotero()   # {type: [fields]}, {type: primary role}
# Music scores, as Zotero recommends: book (or manuscript) with "Type: musical_score" in Extra.
SCORE_ITEM_TYPE = "book"
SCORE_EXTRA = "Type: musical_score"
CRITICAL_FIELDS = ["title", "creators", "date"]

# ====================================================== 2. DOCUMENT TYPE
# (regex, weight). Evaluated on the text of the first pages (lower case).
DOCTYPE_RULES = {
    "patent": [(r"\(54\)", 3), (r"\(57\)\s*(abstract|r[ée]sum[ée]|zusammenfassung|resumen|resumo)", 3),
               (r"\b(patent|patente|brevet|brevetto|patentschrift|offenlegungsschrift|патент)\b|特許|专利", 2),
               (r"\b(inventors?|inventor(es|a)?|inventeurs?|erfinder|inventori)\b", 2),
               (r"\b(us|ep|wo)\s?\d{4}/?\d{5,}", 3), (r"\(72\)", 2)],
    "thesis": [(r"\b(thesis|dissertation|tesis|tesina|disertaci[oó]n|trabajo de grado|trabajo fin de|thèse|"
                r"mémoire|doktorarbeit|masterarbeit|diplomarbeit|tesi di laurea|tesi|tese|disserta[cç][aã]o|"
                r"proefschrift|avhandling|v[äa]it[öo]skirja|praca (?:magisterska|doktorska|dyplomowa)|"
                r"диссертация|дипломная)\b|学位論文|学位论文|博士论文", 3),
               (r"\b(universit\w*|universidad|uniwersytet|университет|hochschule|[ée]cole)\b|大学|大學", 1),
               (r"\b(doctor\w*|maestr[ií]a|licenciatura|master|ph\.?\s?d|dottorato|mestrado|doutorado|"
                r"kandidat|магистр|кандидат)\b", 2),
               (r"\b(director|asesor|advisor|supervisor|directeur|betreuer|relatore|orientador|"
                r"научный руководитель)\b", 1)],
    "report": [(r"\b(report|informe|reporte|rapport|bericht|relazione|relat[óo]rio|raport|отч[её]т|"
                r"white paper|working paper|documento de trabajo|document de travail|arbeitspapier)\b", 2),
               (r"\b(report no|informe n|technical report|reporte t[eé]cnico|rapport technique|"
                r"technischer bericht)\b", 2)],
    "journalArticle": [(r"\b(abstract|resumen|r[ée]sum[ée]|zusammenfassung|riassunto|resumo|streszczenie|"
                        r"аннотация)\b|摘要|要旨", 1),
                       (r"\b(keywords?|palabras clave|mots[- ]cl[ée]s|schl[üu]sselw[öo]rter|parole chiave|"
                        r"palavras[- ]chave|słowa kluczowe|ключевые слова)\b|关键词|キーワード", 1),
                       (r"\b10\.\d{4,9}/", 2), (r"\b(vol\.?|volume|volumen|band|bd\.|том)\s*\d+", 1),
                       (r"\b(journal|revista|revue|zeitschrift|rivista|tidskrift|czasopismo|журнал|issn)\b", 2)],
    "conferencePaper": [(r"\b(proceedings|conference|congreso|simposio|symposium|workshop|conf[ée]rence|congr[eè]s|"
                         r"colloque|actes|konferenz|tagung|tagungsband|convegno|congresso|atti|anais|"
                         r"конференция|труды)\b", 3)],
    "book": [(r"\bisbn\b", 3), (r"\b(editorial|ediciones|publisher|press|[ée]ditions|verlag|edizioni|editora|"
                                r"uitgeverij|f[öo]rlag|wydawnictwo|издательство)\b|出版社", 1),
             (r"\b([ií]ndice|table of contents|contents|contenido|table des mati[eè]res|sommaire|"
              r"inhaltsverzeichnis|inhalt|indice|sum[áa]rio|spis tre[śs]ci|содержание|оглавление)\b|目次|目录", 1),
             (r"all rights reserved|derechos reservados|todos los derechos|tous droits r[ée]serv[ée]s|"
              r"alle rechte vorbehalten|tutti i diritti riservati|todos os direitos reservados|"
              r"все права защищены", 2)],
    "standard": [(r"\b(iso|iec|astm|ieee std|une|nom|ansi|asme|din|nfpa|nf|jis|gost|гост|gb/t)"
                  r"[\s\-]?[a-z]?\d", 3),
                 (r"\b(standard|norma|norme|normativa|стандарт)\b", 1)],
    "bookSection": [(r"\b(chapter|cap[ií]tulo|chapitre|kapitel|capitolo|rozdział|глава)\s+\d+\b", 1),
                    (r"\b(in|en|dans|im)\s*:\s", 1),
                    (r"\b(eds?\.|editors?|coord(?:s|inadores)?\.?|hrsg\.|dir\.|a cura di|org\.|под ред\.)\s", 1)],
    "magazineArticle": [(r"\b(magazine|semanario|weekly|magazin|hebdomadaire|settimanale)\b", 2)],
    "newspaperArticle": [(r"\b(newspaper|peri[oó]dico|staff writer|corresponsal|edici[oó]n impresa|quotidien|"
                          r"zeitung|quotidiano|jornal|gazeta|газета)\b", 2),
                         (r"\b(times|gazette|herald|tribune|daily)\b", 1)],
    "encyclopediaArticle": [(r"\b(encyclop(?:a)?edia|enciclopedia|encyclop[ée]die|enzyklop[äa]die|enciclop[ée]dia|"
                             r"энциклопедия)\b|百科", 2)],
    "dictionaryEntry": [(r"\b(dictionary|diccionario|dictionnaire|w[öo]rterbuch|dizionario|dicion[áa]rio|"
                         r"woordenboek|ordbok|słownik|sözlük|словарь)\b|辞典|词典|辭典", 2)],
    "presentation": [(r"\b(slides?|diapositivas|presentaci[oó]n|presentation|pr[ée]sentation|pr[äa]sentation|"
                      r"vortrag|presentazione|apresenta[cç][aã]o|webinar|keynote|ponencia|доклад)\b", 2)],
    "manuscript": [(r"\b(manuscript|manuscrito|manuscrit|manuskript|manoscritto|рукопись|unpublished|"
                    r"in preparation|sin publicar|in[ée]dit|unver[öo]ffentlicht|borrador|draft|brouillon|"
                    r"entwurf)\b", 2)],
    "letter": [(r"\b(dear|estimad[oa]s?|querid[oa]s?|cher|ch[èe]re|sehr geehrte[rn]?|liebe[rn]?|"
                r"gentile|prezad[oa]|уважаем\w*)\b", 1),
               (r"\b(sincerely|yours truly|atentamente|cordialmente|saludos cordiales|cordialement|"
                r"mit freundlichen gr[üu](?:ß|ss)en|distinti saluti|atenciosamente|с уважением)\b", 2)],
    "map": [(r"\b(scale|escala|[ée]chelle|ma(?:ß|ss)stab|scala|масштаб)\s*1\s*:\s*[\d.,\s]{3,}", 4),
            (r"\b(map|mapa|carte|karte|carta geografica|карта|cartograf\w*|cartograph\w*|kartograph\w*|"
             r"legend|leyenda|l[ée]gende)\b", 1)],
    "artwork": [(r"\b(oil on canvas|[oó]leo sobre|huile sur toile|[öo]l auf leinwand|olio su tela|"
                 r"watercolou?r|acuarela|aquarelle|aquarell|acquerello|sculpture|escultura|skulptur|scultura|"
                 r"lithograph|litograf[ií]a|lithographie)\b", 3)],
    "case": [(r"\b(supreme court|court of appeals?|suprema corte|tribunal supremo|tribunal colegiado|juzgado|"
              r"cour de cassation|conseil d'[ée]tat|cour d'appel|bundesgerichtshof|bundesverfassungsgericht|"
              r"corte di cassazione|supremo tribunal|верховный суд)\b", 3),
             (r"\b(plaintiff|defendant|appellant|demandante|demandado|quejoso|sentencia|amparo|arr[eê]t|"
              r"urteil|sentenza|ac[óo]rd[ãa]o)\b", 2)],
    "statute": [(r"\b(diario oficial|official journal|bolet[ií]n oficial|gaceta oficial|federal register|"
                 r"journal officiel|bundesgesetzblatt|gazzetta ufficiale|di[áa]rio oficial|dziennik ustaw)\b", 3),
                (r"\b(ley|decreto|reglamento|act|statute|loi|d[ée]cret|gesetz|verordnung|legge|lei|закон)\b", 1),
                (r"\b(art[ií]culo|article|section|artikel|articolo|artigo|статья)\s+\d+", 1),
                (r"\b(se expide|decreta|promulga|enacted|promulgu[ée]|verk[üu]ndet|promulgata)\b", 2)],
    # "score" is not a Zotero type: it triggers the music-score rule (SCORE_ITEM_TYPE + SCORE_EXTRA).
    # No false friends: "partition" (maths in English), "largo"/"lento" (everyday Spanish).
    "score": [(r"\b(partitura|score|sheet music|noten|spartito|op\.\s?\d+|bwv\s?\d+|"
               r"allegro|andante|andantino|moderato|adagio|presto)\b", 2),
              (r"\b(piano|klavier|pianoforte|violin|viol[ií]n|violon|violine|geige|violino|cello|guitar|guitarra|"
               r"guitare|gitarre|orchestra|orquesta|orchestre|orchester|flute|flauta|fl[uû]te|fl[öo]te)\b", 1),
              (r"\b(arr\.|arreglo|bearbeitung|transcription|transcripci[oó]n|imslp)\b", 1)],
}
# Types that only count if their FIRST rule (the word that defines them) appears; the others only add up.
# It keeps a book from becoming a "thesis" because its back cover mentions "Master in…, University of…".
DOCTYPE_NEEDS_FIRST = {"thesis"}
BOOK_MIN_PAGES = 120       # more pages => leans towards book
# Zotero discourages "document": without clear signals, book is proposed, with low confidence.
DEFAULT_DOCTYPE = "book"

# ===================================================== 3. TABLE OF FORM (0...)
# Resolved against the tree's (English) LABELS: the first keyword contained in the label of a form node is
# looked for. Check with:  python -m udc_ai tree --kind form
# An "ordinary" book gets NO form: (02) Books in general says nothing useful in UDC practice.
FORM_BY_DOCTYPE = {          # the shortest notation whose label contains the word is chosen
    "thesis": ["academic theses", "theses"],                 # (043.2)
    "patent": ["patent"],                                    # (088.8)
    "standard": ["standards"],                               # (083.74)
    "statute": ["legal sources"],                            # (094)
    "case": ["courts of justice", "legal sources"],          # (094.8)
    "report": ["report"],                                    # (047)
    "conferencePaper": ["conference", "congress"],
    "journalArticle": ["articles in serials"],               # (045): an article, not the journal (05)
    "magazineArticle": ["articles in serials"],
    "newspaperArticle": ["newspaper articles", "newspaper"],  # (046)
    "letter": ["correspondence"],                            # (044)
    "presentation": ["lectures"],                            # (042)
    "dictionaryEntry": ["dictionar"],
    "encyclopediaArticle": ["encyclop"],
    "map": ["cartographic", "map", "atlas"],                 # (084.3)
}
# Higher-education text: if "educational text" (075) is detected and this appears, (075.8) is used.
FORM_HIGHER_ED = (r"\b(universit\w*|universidad|college|undergraduate|graduate|engineer\w*|ingenier\w*|scientists|"
                  r"cient[ií]ficos|licenciatura|higher education|enseñanza superior|hochschule|\d+(st|nd|rd|th) "
                  r"edition|\d+\s?(a|ª)\.? edici[oó]n|\d+\.\s?auflage|\d+e [ée]dition)\b")
# Evaluated in order on title + file name + abstract; the first match wins.
FORM_BY_TEXT = [
    # component datasheets: a manufacturer's trade publication (085)
    (r"\b(datasheet|data sheet|absolute maximum ratings|electrical characteristics|ordering information|"
     r"typical applications|pin configuration|package information)\b", ["publications of business firms"]),
    (r"\b(schaum'?s|schaum|outline series|solucionario|solutions? manual|problemas resueltos|ejercicios|"
     r"exercises|problem book|aufgaben|"
     r"[üu]bungen|exercices|esercizi|exerc[ií]cios|workbook|cuaderno de|cahier d|упражнения|задачи|"
     r"задачник)\b", ["practical instruction"]),                                            # (076)
    (r"\b(diccionario|dictionary|dictionnaire|w[öo]rterbuch|dizionario|dicion[áa]rio|woordenboek|słownik|"
     r"словарь|glosario|glossary|glossaire|glossar)\b|辞典|词典", ["dictionar", "glossar"]),
    (r"\b(manual|handbook|handbuch|manuale|gu[ií]a pr[aá]ctica|vademecum|prontuario|справочник|"
     r"руководство)\b", ["handbook", "manual"]),                                            # (035)
    (r"\b(enciclopedia|encyclop|enzyklop|энциклопедия)", ["encyclop"]),
    (r"\b(bibliograf[ií]a anotada|annotated bibliography|bibliographie comment[ée]e)\b", ["bibliograph"]),
    (r"\b(atlas|атлас)\b", ["atlas"]),
    (r"\b(ansi|asme|iso|din|astm|nfpa|ieee std|jis|gost|гост)\s?[a-z]?\d", ["normative"]),  # (083)
    (r"\b(libro de texto|textbook|lehrbuch|manuel scolaire|libro di testo|livro did[áa]tico|учебник|"
     r"a first course|first course|introduction to|introducci[oó]n a|introduction [àa]|einf[üu]hrung in|"
     r"introduzione a|introdu[cç][aã]o [àa]|введение в|fundamentals of|fundamentos de|grundlagen der|"
     r"principles of|principios de|principes de|curso de|cours de|corso di|lecciones de|le[cç]ons de|"
     r"\d+(st|nd|rd|th) edition|\d+\s?(a|ª|ra|da|ta|va)\.? edici[oó]n|\d+\.\s?auflage|\d+e [ée]dition)\b",
     ["educational texts"]),                                                                # (075)
    (r"\b(antolog[ií]a|anthology|anthologie|антология)\b", ["anthology"]),
]

# ============================================ 4. LANGUAGES OF THE DOCUMENTS
# The language of the documents is not assumed: it is detected (py3langid, ~140 languages), and the language
# table "=" is resolved with the language's English name (CLDR, babel package) against the tree's labels.
LANG_MIN_CONF = 0.5         # below this, the language is "unknown" (little text or OCR junk)
LANGID_LANGS = None        # None = every language of the detector; or an ISO 639-1 list to restrict it
# Only where the CLDR name does not match the UDC label (checked against the tree). None = no node.
LANG_UDC = {
    "bn": "=214.32", "km": "=612.4", "ky": "=512.154", "si": "=214.61", "ug": "=512.132", "gd": "=152.2",
    "fy": "=112.45", "fo": "=113.2", "nn": "=113.5", "no": "=113.5", "nb": "=113.5", "hbo": "=411.161",
    "ary": "=411.21", "arz": "=411.21", "ace": "=621.252.1", "rw": "=432.846.2", "se": "=511.12",
    "sdh": "=222.5", "ltg": "=174", "mn": "=512.3", "ht": "=133.18", "bs": "=163.4", "id": "=621.25",
    "wuu": "=581", "yue": "=581", "dz": "=584.6", "zxx": None,
}

# ======================== 5. PLACES
# Country and region names come from CLDR in the document's language (+ English) and are mapped to the node of
# the table of place by their English name. Only the exceptions go here, checked against the tree.
TERRITORY_UDC = {            # CLDR code -> UDC notation, when the English name does not match
    "CZ": "(437.3)", "TR": "(560)", "CI": "(666.8)", "CD": "(675)", "CG": "(672.4)", "HK": "(512.317)",
    "MO": "(512.318)", "VA": "(456.31)", "MM": "(591)", "BA": "(497.6)", "AG": "(729.76)", "TT": "(729.87)",
    "LC": "(729.822)", "KN": "(729.73)", "VC": "(729.824)", "ST": "(669.95)", "FO": "(491.2)",
    "CW": "(729.882.1)", "GF": "(882)", "NC": "(932)", "WF": "(961.7)", "SJ": "(984.1)", "SH": "(699.2)",
    "TC": "(729.68)", "VI": "(729.71)", "BL": "(729.743)", "PM": "(718.9)", "CC": "(592.5)", "EA": "(647)",
    "MX": "(720)", "GM": "(665.1)", "IC": "(460.41)",
    "001": "(100)", "002": "(6)", "150": "(4)", "009": "(9)", "029": "(729)", "011": "(66)", "035": "(59)",
    "017": "(674)",
    # No node of their own in the UDC (they span several classes): ignored on purpose.
    "019": None, "419": None, "005": None, "013": None, "021": None, "202": None, "142": None, "QO": None,
}
# Names CLDR does not have (abbreviations, historical or colloquial names), per document language.
# Value: a CLDR code or a UDC notation.
PLACE_ALIASES = {
    "en": {"USA": "US", "U.S.A.": "US", "UK": "GB", "Great Britain": "GB", "Holland": "NL", "Burma": "MM",
           "Ivory Coast": "CI", "West Indies": "(729)", "Antilles": "(729)"},
    "es": {"EE. UU.": "US", "EE.UU.": "US", "EUA": "US", "Gran Bretaña": "GB", "Holanda": "NL",
           "Antillas": "(729)", "Indias Occidentales": "(729)", "Nueva España": "MX"},
    "fr": {"Antilles": "(729)", "Hollande": "NL"},
    "de": {"Holland": "NL", "Antillen": "(729)"},
    "pt": {"Holanda": "NL", "Antilhas": "(729)"},
    "it": {"Olanda": "NL", "Antille": "(729)"},
}

# Words meaning "this is an organisation/heading, not a person".
ORG_HINTS = (r"universi\w*|uniwersytet|университет|hochschule|facultad|faculty|facult[ée]|fakult[äa]t|"
             r"facolt[àa]|faculdade|instituto|institute|institut|istituto|институт|department|departamento|"
             r"d[ée]partement|abteilung|dipartimento|escuela|school|[ée]cole|schule|scuola|escola|centro|center|"
             r"centre|zentrum|laboratorio|laboratory|laboratoire|labor|press|editorial|[ée]ditions|verlag|"
             r"edizioni|editora|journal|revista|revue|zeitschrift|rivista|abstract|resumen|r[ée]sum[ée]|"
             r"zusammenfassung|keywords|palabras|mots|tesis|thesis|th[eè]se|tesi|tese|informe|report|rapport|"
             r"bericht|congreso|conference|conf[ée]rence|konferenz|proceedings|copyright|isbn|issn|derechos|"
             r"droits|rechte|diritti|direitos|rights|licen[cs]e|lizenz|www|http|doi|volume|volumen|band|"
             r"n[úu]mero|number|num[ée]ro|nummer")
