"""Wikidata: facts about the people and works named in a document, as extra evidence for the classifier.

Two lookups, reusable by any task:
  people(names, year)  -> [{qid, label, description, occupations, country, country_code, born, died}]
  work(titles, lang)   -> {qid, label, kinds, genres, language, people: [...]} for a known creative work
                          (novel, poem, play, opera, musical composition...), or None

Why: some documents say little about their subject in their own text. "El Periquillo Sarniento" is a novel,
but its first pages are a preface and a dedication; knowing that Wikidata lists it as a picaresque novel by a
Mexican writer points to literature (821.134.2(720)). The same for scores: "Le nozze di Figaro" is an opera
buffa (782.7) by an Austrian composer.

Only names and titles are sent, to Wikidata's public API (wbsearchentities, wbgetentities; the SPARQL endpoint
is avoided: it is rate-limited hard). The facts drawn from each answer are cached in data/lookup_cache.json,
like the catalogue lookups of enrich.py. Without network nothing fails: there are simply no facts.
Labels are asked in English, the language of the UDC tree's labels (the embeddings are multilingual anyway).
"""
from __future__ import annotations

import re
import time
import unicodedata

import config
from udc_ai.tasks.metadata.enrich import UA, _cached

API = "https://www.wikidata.org/w/api.php"
HUMAN = "Q5"
# Kinds of item accepted as "the work this document is" (English labels of P31, matched as substrings).
# Generic kinds such as "book", "edition" or "scholarly article" are left out on purpose: titles like
# "Organic Chemistry" would match some random book.
WORK_KINDS = ("literary work", "novel", "poem", "poetry", "short story", "play", "drama", "epic", "fable",
              "opera", "operetta", "musical composition", "musical work", "symphony", "concerto", "sonata",
              "song", "mass", "requiem", "oratorio", "cantata", "ballet", "zarzuela", "chronicle", "codex",
              "sacred text", "religious text")
MIN_INTERVAL = 1.0      # seconds between requests: Wikidata answers 429 (too many requests) to bursts
WORK_SEARCH_LIMIT = 20
_last = [0.0]


# ------------------------------------------------------------------ HTTP
def _get_json(url: str, params: dict) -> dict:
    import httpx
    for attempt in (1, 2):
        wait = _last[0] + MIN_INTERVAL - time.monotonic()
        if wait > 0:
            time.sleep(wait)
        _last[0] = time.monotonic()
        r = httpx.get(url, params=params, headers=UA, timeout=config.ENRICH_TIMEOUT, follow_redirects=True)
        if r.status_code == 429 and attempt == 1:
            time.sleep(min(float(r.headers.get("Retry-After") or 5), 15))
            continue
        r.raise_for_status()
        return r.json()


def _search(text: str, lang: str = "en", limit: int = 7) -> list[str]:
    """Item ids whose label or alias matches `text` (Wikidata's own relevance order)."""
    def fetch():
        d = _get_json(API, {"action": "wbsearchentities", "search": text[:200], "language": lang or "en",
                            "uselang": "en", "type": "item", "limit": limit, "format": "json"})
        return {"ids": [x["id"] for x in d.get("search", [])]}
    r = _cached(f"wd:search:{lang}:{limit}:{text.lower()[:200]}", fetch)
    return r.get("ids", []) if isinstance(r, dict) else []


def _entities(ids: list[str], props: str, langs: str = "en") -> dict:
    """wbgetentities in chunks of 50 (not cached: entities are big; the facts drawn from them are)."""
    out = {}
    ids = [q for q in dict.fromkeys(ids) if re.fullmatch(r"Q\d+", q or "")]
    for i in range(0, len(ids), 50):
        d = _get_json(API, {"action": "wbgetentities", "ids": "|".join(ids[i:i + 50]), "props": props,
                            "languages": langs, "languagefallback": "1", "format": "json"})
        out.update(d.get("entities", {}))
    return out


def _ids(ent: dict, prop: str) -> list[str]:
    out = []
    for c in ent.get("claims", {}).get(prop, []):
        v = c.get("mainsnak", {}).get("datavalue", {}).get("value")
        if isinstance(v, dict) and v.get("id") and c.get("rank") != "deprecated":
            out.append(v["id"])
    return out


def _time_year(ent: dict, prop: str) -> int | None:
    for c in ent.get("claims", {}).get(prop, []):
        v = c.get("mainsnak", {}).get("datavalue", {}).get("value")
        if isinstance(v, dict) and v.get("time"):
            m = re.match(r"^([+-]\d+)-", v["time"])
            if m:
                return int(m.group(1))
    return None


def _label(ent: dict, lang: str = "en") -> str:
    return (ent.get("labels", {}).get(lang) or {}).get("value", "")


def _labels(ids: list[str]) -> dict[str, str]:
    return {q: _label(e) for q, e in _entities(ids, "labels").items() if _label(e)}


def _norm(s: str) -> str:
    s = unicodedata.normalize("NFKD", s or "").encode("ascii", "ignore").decode().lower()
    return " ".join(re.findall(r"[a-z0-9]+", s))


def _country_code(name: str) -> str:
    """English country name (Wikidata label) -> CLDR code, with the same CLDR names the place table uses."""
    from udc_ai.documents import locales
    return locales.territory_names("en").get(name, "") if name else ""


# ------------------------------------------------------------------ people
def _facts_uncached(qids: list[str]) -> dict:
    ents = _entities(qids, "claims|labels|descriptions")
    humans = {q: e for q, e in ents.items() if HUMAN in _ids(e, "P31")}
    names = _labels([x for e in humans.values() for x in _ids(e, "P106")[:8] + _ids(e, "P27")[:3]])
    out = {}
    for q, e in humans.items():
        countries = [names.get(c, "") for c in _ids(e, "P27")[:3]]
        country = next((c for c in countries if _country_code(c)), "")
        if not country:
            # old states (New Spain, Holy Roman Empire...) have no CLDR code: today's country of the birthplace
            bp = _entities(_ids(e, "P19")[:1], "claims")
            cids = [c for b in bp.values() for c in _ids(b, "P17")[:1]]
            country = next((c for c in _labels(cids).values() if _country_code(c)),
                           next((c for c in countries if c), ""))
        out[q] = {"qid": q, "label": _label(e),
                  "description": (e.get("descriptions", {}).get("en") or {}).get("value", ""),
                  "occupations": sorted({names[o] for o in _ids(e, "P106") if o in names})[:8],
                  "country": country, "country_code": _country_code(country),
                  "born": _time_year(e, "P569"), "died": _time_year(e, "P570")}
    return {"people": out}


def facts(qids: list[str]) -> dict[str, dict]:
    """{qid: person facts} for the ids that are humans."""
    qids = [q for q in dict.fromkeys(qids) if re.fullmatch(r"Q\d+", q or "")]
    if not qids:
        return {}
    r = _cached("wd:people:" + ",".join(sorted(qids)), lambda: _facts_uncached(qids))
    return r.get("people", {}) if isinstance(r, dict) else {}


def candidates(name: str, year: int | None = None, lang: str = "en") -> list[dict]:
    """Humans called `name` whose life fits the document's year (not born after it), in Wikidata's relevance
    order. Namesakes are common (James Stewart: the actor comes before the calculus author)."""
    name = " ".join((name or "").split())
    if len(_norm(name)) < 4 or not config.WIKIDATA_ENABLED:
        return []
    ids = _search(name, lang)
    found = facts(ids) if ids else {}
    return [found[q] for q in ids if q in found and not (year and found[q]["born"] and found[q]["born"] > year)]


def person(name: str, year: int | None = None, lang: str = "en", choose=None) -> dict | None:
    """The person called `name` most likely meant. choose(candidates) -> one of them or None: the caller picks
    among namesakes with what it knows about the document (the classifier compares meanings). Without it,
    the first candidate."""
    cands = candidates(name, year, lang)
    if not cands:
        return None
    return choose(cands) if choose else cands[0]


def people(names: list[str], year: int | None = None, lang: str = "en", choose=None) -> list[dict]:
    out = []
    for n in names[:config.WIKIDATA_MAX_PEOPLE]:
        p = person(n, year, lang, choose)
        if p and all(p["qid"] != x["qid"] for x in out):
            out.append(p)
    return out


def creator_names(creators) -> list[str]:
    """'First Last' from Zotero creators [{firstName, lastName} | {name}]."""
    out = []
    for c in creators or []:
        n = c.get("name") or " ".join(x for x in (c.get("firstName"), c.get("lastName")) if x)
        if n.strip():
            out.append(n.strip())
    return out


# ------------------------------------------------------------------ works
_TITLE_NOISE = re.compile(r"\b(tomo|vol(?:ume|umen)?|band|book|libro|act|acto|part|parte)\b\.?\s*[\divxlc]+\b.*$"
                          r"|\(\d{4}\).*$|\b\d+(st|nd|rd|th|a|ª)?\s*(ed\.?|edition|edici[oó]n)\b.*$", re.I)


def clean_title(t: str) -> str:
    """'El periquillo sarniento Tomo 4 (1830)' -> 'El periquillo sarniento'."""
    t = _TITLE_NOISE.sub("", " ".join((t or "").replace("_", " ").split()))
    return re.sub(r"[\s\-–:,.;(]+$", "", t).strip()


def _work_uncached(raw: str, lang: str) -> dict:
    # more hits than for people: a short title ("Estrellita") shares its name with places, ships, films...
    ids = _search(raw, lang, limit=WORK_SEARCH_LIMIT)
    if not ids:
        return {"work": None}
    ents = _entities(ids, "claims|labels|aliases", "en" if lang == "en" else f"en|{lang}")
    kind_names = _labels([k for e in ents.values() for k in _ids(e, "P31")])
    t = _norm(raw)
    for q in ids:
        e = ents.get(q)
        if not e:
            continue
        kinds = [kind_names.get(k, "") for k in _ids(e, "P31")]
        if not any(k in kind.lower() for kind in kinds for k in WORK_KINDS):
            continue
        names = {_norm(v.get("value", "")) for v in e.get("labels", {}).values()}
        names |= {_norm(a.get("value", "")) for al in e.get("aliases", {}).values() for a in al}
        names.discard("")
        # the title is the work's name, or starts with it ("Le nozze di Figaro K 492 Act I-II")
        if not any(t == x or t.startswith(x + " ") for x in names):
            continue
        extra = _labels(_ids(e, "P136")[:5] + _ids(e, "P407")[:2])
        who = _ids(e, "P50") + _ids(e, "P86") + _ids(e, "P170")
        return {"work": {"qid": q, "label": _label(e) or _label(e, lang), "kinds": [k for k in kinds if k][:5],
                         "genres": [extra[g] for g in _ids(e, "P136")[:5] if g in extra],
                         "language": [extra[g] for g in _ids(e, "P407")[:2] if g in extra],
                         "people_ids": who[:3]}}
    return {"work": None}


def work(titles: list[str], lang: str = "en") -> dict | None:
    """The creative work the document is, when one of its titles names it almost exactly: a kind in WORK_KINDS
    and a label or alias (English or the document's language) equal to the title once normalised."""
    if not config.WIKIDATA_ENABLED:
        return None
    lg = re.sub(r"[^a-z]", "", (lang or "en").lower())[:3] or "en"
    # each title, its part before " - " or ":" ("Le Nozze di Figaro - K 492", "Popol Vuh: traducción...") and
    # its part after a comma ("Ponce-Klages, Estrellita": IMSLP's "Composer, Title")
    tries = []
    for t in titles:
        c = clean_title(t)
        tries += [c, clean_title(re.split(r"\s+[-–]\s+|:\s", c)[0])]
        if "," in c:
            tries.append(clean_title(c.rsplit(",", 1)[1]))
    for raw in dict.fromkeys(x for x in tries if x):
        if len(_norm(raw)) < 6:
            continue
        r = _cached(f"wd:work:{lg}:{_norm(raw)}", lambda raw=raw: _work_uncached(raw, lg))
        w = r.get("work") if isinstance(r, dict) else None
        if w:
            return {**{k: v for k, v in w.items() if k != "people_ids"},
                    "people": list(facts(w.get("people_ids", [])).values())}
    return None


# ------------------------------------------------------------------ text for the classifier
def person_text(p: dict) -> str:
    life = "–".join(str(x) for x in (p.get("born"), p.get("died")) if x)
    parts = [p.get("description", ""), ", ".join(p.get("occupations", [])), p.get("country", ""), life]
    return f"{p.get('label', '')}: " + "; ".join(x for x in parts if x)


def view(found_people: list[dict], found_work: dict | None) -> str:
    """The "authors" view: what Wikidata says about the work and its people, as plain text to embed."""
    lines = []
    if found_work:
        w = found_work
        lines.append("; ".join(x for x in (w["label"], ", ".join(w["kinds"]), ", ".join(w["genres"]),
                                           ", ".join(w["language"])) if x))
    seen = set()
    for p in (found_work or {}).get("people", []) + list(found_people):
        if p["qid"] not in seen:
            seen.add(p["qid"])
            lines.append(person_text(p))
    return "\n".join(lines)


def lookup(creators, titles: list[str], year: int | None, lang: str | None, choose=None) -> dict | None:
    """Everything for one document: {'people', 'work', 'view'}; None when Wikidata knows nothing.
    choose: picks among namesakes (see person)."""
    if not config.WIKIDATA_ENABLED:
        return None
    wk = work(titles, lang or "en")
    ppl = people(creator_names(creators), year, lang or "en", choose)
    if not ppl and not wk:
        return None
    # the work's own people (its author or composer, as Wikidata knows them) come first
    every = list({p["qid"]: p for p in (wk or {}).get("people", []) + ppl}.values())
    return {"people": every, "work": wk, "view": view(ppl, wk)}
