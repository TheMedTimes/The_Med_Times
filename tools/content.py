#!/usr/bin/env python3
"""
TheMedTimes Crossword - content tooling (standard library only).

Usage (run from the repository root):
    python tools/content.py check        # validate every file in content/; exit 1 on errors
    python tools/content.py build-index  # regenerate content/index.json (runs check first)
    python tools/content.py next-id      # print the next free crossword id
    python tools/content.py seed-sql     # regenerate supabase/002_seed_content.sql
    python tools/content.py build-all    # index + manifest + every generated seed file (used by GitHub Actions)

The format is documented in docs/CONTENT_FORMAT.md.
"""
import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CONTENT = ROOT / "content"
CROSSWORDS = CONTENT / "crosswords"
TOPICS_FILE = CONTENT / "topics.json"
INDEX_FILE = CONTENT / "index.json"
SEED_FILE = ROOT / "supabase" / "002_seed_content.sql"
SOLUTIONS_FILE = ROOT / "supabase" / "005_seed_solutions.sql"
ANAGRAM_SEED_FILE = ROOT / "supabase" / "009_seed_anagrams.sql"
MANIFEST_FILE = CONTENT / "manifest.json"
ANAGRAMS_FILE = CONTENT / "anagrams.json"
AN_ID_RE = re.compile(r"^an-(\d{4,})$")
ANSWER_RE = re.compile(r"^[A-Z]{3,20}$")

SCHEMA_VERSION = 1
STATUSES = ("draft", "published", "unpublished", "archived")
VISIBILITIES = ("public", "hidden")
ID_RE = re.compile(r"^cw-(\d{4,})$")
SLUG_RE = re.compile(r"^[a-z0-9]+(-[a-z0-9]+)*$")


# --------------------------------------------------------------------------- helpers
def slugify(name):
    s = name.lower().replace("&", " and ")
    s = re.sub(r"[^a-z0-9]+", "-", s).strip("-")
    return s


def content_hash(puzzle):
    """Hash of the playable content only (not status/topics/title), used by sync tooling
    to detect when a file's grid or clues changed."""
    core = {"size": puzzle["size"], "solution": puzzle["solution"], "clues": puzzle["clues"]}
    blob = json.dumps(core, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    return hashlib.sha256(blob.encode("utf-8")).hexdigest()


def numbering(grid, size):
    """Standard crossword numbering, identical to computeNumbers() in index.html:
    a cell gets a number if it starts an across or down word of length >= 2."""
    nums, n = {}, 1
    for r in range(size):
        for c in range(size):
            if grid[r][c] == "#":
                continue
            starts_across = (c == 0 or grid[r][c - 1] == "#") and c + 1 < size and grid[r][c + 1] != "#"
            starts_down = (r == 0 or grid[r - 1][c] == "#") and r + 1 < size and grid[r + 1][c] != "#"
            if starts_across or starts_down:
                nums[(r, c)] = {"number": n, "across": starts_across, "down": starts_down}
                n += 1
    return nums


def word_len(grid, size, r, c, direction):
    n = 0
    while r < size and c < size and grid[r][c] != "#":
        n += 1
        if direction == "across":
            c += 1
        else:
            r += 1
    return n


def word_text(grid, r, c, length, direction):
    out = []
    for i in range(length):
        rr, cc = (r, c + i) if direction == "across" else (r + i, c)
        out.append(grid[rr][cc])
    return "".join(out)


def load_json(path):
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


# --------------------------------------------------------------------------- validation
class Report:
    def __init__(self):
        self.errors = []
        self.warnings = []

    def add(self, level, where, msg):
        (self.errors if level == "error" else self.warnings).append(f"{where}: {msg}")


def validate_topics(report):
    if not TOPICS_FILE.exists():
        report.add("error", "content/topics.json", "file is missing")
        return {}
    try:
        data = load_json(TOPICS_FILE)
    except ValueError as exc:
        report.add("error", "content/topics.json", f"invalid JSON ({exc})")
        return {}
    topics = {}
    if not isinstance(data, dict) or not isinstance(data.get("topics"), list):
        report.add("error", "content/topics.json", 'must be an object with a "topics" list')
        return {}
    for i, t in enumerate(data["topics"]):
        where = f"content/topics.json topic #{i + 1}"
        if not isinstance(t, dict):
            report.add("error", where, "must be an object")
            continue
        slug, name = t.get("slug"), t.get("name")
        if not isinstance(slug, str) or not SLUG_RE.match(slug):
            report.add("error", where, f"invalid slug {slug!r} (lowercase letters, digits and hyphens only)")
            continue
        if slug in topics:
            report.add("error", where, f"duplicate topic slug {slug!r}")
        if not isinstance(name, str) or not name.strip():
            report.add("error", where, "name is required")
        if t.get("visibility", "public") not in VISIBILITIES:
            report.add("error", where, f"visibility must be one of {VISIBILITIES}")
        topics[slug] = t
    return topics


def validate_crossword(path, puzzle, topics, report):
    where = f"content/crosswords/{path.name}"
    status = puzzle.get("status") if isinstance(puzzle, dict) else None
    # Problems in unfinished content are warnings, so a work-in-progress draft never blocks
    # a deploy. Anything that is (or could be made) live must be error-free.
    level = "error" if status in ("published", "unpublished", None) or status not in STATUSES else "warning"
    if status == "archived":
        level = "warning"

    def err(msg):
        report.add(level, where, msg)

    def hard(msg):
        report.add("error", where, msg)

    if not isinstance(puzzle, dict):
        hard("top level must be an object")
        return
    if puzzle.get("schema_version") != SCHEMA_VERSION:
        hard(f"schema_version must be {SCHEMA_VERSION}")
    pid = puzzle.get("id")
    m = ID_RE.match(pid) if isinstance(pid, str) else None
    if not m:
        hard(f"id {pid!r} must look like cw-0001")
    elif pid != path.stem:
        hard(f"id {pid!r} does not match the file name {path.name!r}")
    if status not in STATUSES:
        hard(f"status {status!r} must be one of {STATUSES}")
    title = puzzle.get("title")
    if not isinstance(title, str) or not title.strip():
        hard("title is required")

    tlist = puzzle.get("topics")
    if not isinstance(tlist, list) or (status == "published" and not tlist):
        hard("a published crossword needs a non-empty topics list")
    else:
        for slug in tlist:
            if slug not in topics:
                hard(f"unknown topic {slug!r} (add it to content/topics.json first)")

    size, grid = puzzle.get("size"), puzzle.get("solution")
    if not isinstance(size, int) or not 5 <= size <= 30:
        err(f"size {size!r} must be an integer between 5 and 30")
        return
    if not isinstance(grid, list) or len(grid) != size or any(not isinstance(r, list) or len(r) != size for r in grid):
        err(f"solution must be a {size}x{size} grid")
        return
    for r in range(size):
        for c in range(size):
            v = grid[r][c]
            if not (isinstance(v, str) and (v == "#" or re.fullmatch(r"[A-Z]", v))):
                err(f"cell ({r},{c}) is {v!r}; cells must be '#' or a single capital letter A-Z")
                return

    clues = puzzle.get("clues")
    if not isinstance(clues, dict) or not all(isinstance(clues.get(d), list) for d in ("across", "down")):
        err('clues must contain "across" and "down" lists')
        return

    nums = numbering(grid, size)
    for direction in ("across", "down"):
        seen_starts = {}
        for clue in clues[direction]:
            tag = f"{direction} clue #{clue.get('number')!r}" if isinstance(clue, dict) else f"{direction} clue"
            if not isinstance(clue, dict):
                err(f"{tag} must be an object")
                continue
            ok = all(isinstance(clue.get(k), int) and not isinstance(clue.get(k), bool) for k in ("number", "row", "col", "len"))
            if not ok:
                err(f"{tag}: number, row, col and len must all be integers")
                continue
            if not isinstance(clue.get("clue"), str) or not clue["clue"].strip():
                err(f"{tag}: clue text is empty")
            r, c, ln = clue["row"], clue["col"], clue["len"]
            if not (0 <= r < size and 0 <= c < size):
                err(f"{tag}: starts outside the grid at ({r},{c})")
                continue
            actual = word_len(grid, size, r, c, direction)
            before_ok = (c == 0 or grid[r][c - 1] == "#") if direction == "across" else (r == 0 or grid[r - 1][c] == "#")
            if grid[r][c] == "#" or not before_ok or actual < 2:
                err(f"{tag}: ({r},{c}) is not the start of a {direction} word in the grid")
                continue
            if ln != actual:
                err(f"{tag}: len is {ln} but the {direction} word at ({r},{c}) is {actual} letters "
                    f"({word_text(grid, r, c, actual, direction)})")
            info = nums.get((r, c))
            if not info or info["number"] != clue["number"]:
                want = info["number"] if info else "none"
                err(f"{tag}: number does not match the grid numbering at ({r},{c}) (grid says {want})")
            if (r, c) in seen_starts:
                err(f"{tag}: duplicate clue for the word at ({r},{c})")
            seen_starts[(r, c)] = True
        # every word needs a clue
        for (r, c), info in nums.items():
            if info[direction] and (r, c) not in seen_starts:
                ln = word_len(grid, size, r, c, direction)
                err(f"unclued {direction} word at ({r},{c}) ({word_text(grid, r, c, ln, direction)}), grid number {info['number']}")


def load_all(report):
    """Return (topics, crosswords) where crosswords is {id: puzzle}. Fills report."""
    topics = validate_topics(report)
    crosswords, hashes = {}, {}
    files = sorted(CROSSWORDS.glob("*.json")) if CROSSWORDS.exists() else []
    if not files:
        report.add("warning", "content/crosswords", "no crossword files found")
    for path in files:
        try:
            puzzle = load_json(path)
        except ValueError as exc:
            report.add("error", f"content/crosswords/{path.name}", f"invalid JSON ({exc})")
            continue
        validate_crossword(path, puzzle, topics, report)
        if isinstance(puzzle, dict):
            pid = puzzle.get("id")
            if pid in crosswords:
                report.add("error", f"content/crosswords/{path.name}", f"duplicate id {pid!r}")
            crosswords[pid] = puzzle
            try:
                h = content_hash(puzzle)
                if puzzle.get("status") != "archived":
                    if h in hashes:
                        report.add("error", f"content/crosswords/{path.name}",
                                   f"has identical grid and clues to {hashes[h]} (duplicate content)")
                    else:
                        hashes[h] = path.name
            except (KeyError, TypeError):
                pass
    return topics, crosswords


# --------------------------------------------------------------------------- outputs
def build_index(topics, crosswords):
    published = {pid: p for pid, p in crosswords.items() if p.get("status") == "published"}
    used = {s for p in published.values() for s in p.get("topics", [])}
    return {
        "schema_version": SCHEMA_VERSION,
        "generated_by": "tools/content.py build-index (do not edit by hand)",
        "topics": [
            {"slug": s, "name": t["name"], "description": t.get("description", "")}
            for s, t in sorted(topics.items(), key=lambda kv: kv[1]["name"].lower())
            if s in used and t.get("visibility", "public") == "public"
        ],
        "crosswords": [
            {"id": pid, "title": p["title"], "topics": p["topics"], "size": p["size"]}
            for pid, p in sorted(published.items())
        ],
    }


def sql_lit(value):
    if value is None:
        return "null"
    return "'" + str(value).replace("'", "''") + "'"


def build_seed_sql(topics, crosswords):
    out = [
        "-- =====================================================================",
        "-- 002_seed_content.sql  (GENERATED by tools/content.py seed-sql - do not edit)",
        "-- Loads crossword metadata, topics and legacy daily history into Supabase.",
        "-- Safe to run more than once: existing rows are never overwritten.",
        "-- Run AFTER 001_content_and_daily.sql.",
        "-- =====================================================================",
        "begin;",
        "",
        "-- Topics",
    ]
    for slug, t in sorted(topics.items()):
        out.append(
            "insert into public.topics (slug, name, description, visibility) values "
            f"({sql_lit(slug)}, {sql_lit(t['name'])}, {sql_lit(t.get('description', ''))}, "
            f"{sql_lit(t.get('visibility', 'public'))}) on conflict (slug) do nothing;"
        )
    out += ["", "-- Crosswords (metadata only; the grid and clues stay in content/crosswords/*.json)"]
    for pid, p in sorted(crosswords.items()):
        legacy = p.get("legacy", {}) or {}
        dates = legacy.get("dates", [])
        arr = "array[" + ",".join(sql_lit(d) + "::date" for d in dates) + "]::date[]" if dates else "'{}'::date[]"
        out.append(
            "insert into public.crosswords (id, title, status, size, legacy_dates, content_hash, source_path) values "
            f"({sql_lit(pid)}, {sql_lit(p['title'])}, {sql_lit(p['status'])}, {p['size']}, {arr}, "
            f"{sql_lit(content_hash(p))}, {sql_lit('content/crosswords/' + pid + '.json')}) on conflict (id) do nothing;"
        )
    out += ["", "-- Crossword <-> topic links"]
    for pid, p in sorted(crosswords.items()):
        for slug in p.get("topics", []):
            out.append(
                "insert into public.crossword_topics (crossword_id, topic_slug) values "
                f"({sql_lit(pid)}, {sql_lit(slug)}) on conflict do nothing;"
            )
    out += [
        "",
        "-- Legacy daily history: which crossword was the daily puzzle on each past date.",
        "-- cycle_number 0 = pre-migration history; it does not count as 'used' in live cycles.",
    ]
    rows = []
    for pid, p in crosswords.items():
        for d in (p.get("legacy", {}) or {}).get("dates", []):
            rows.append((d, pid))
    for d, pid in sorted(rows):
        out.append(
            "insert into public.daily_selections (selection_date, crossword_id, cycle_number, source) values "
            f"({sql_lit(d)}::date, {sql_lit(pid)}, 0, 'legacy') on conflict (selection_date) do nothing;"
        )
    out += ["", "commit;", ""]
    return "\n".join(out)


def next_id(crosswords):
    nums = [int(ID_RE.match(i).group(1)) for i in crosswords if isinstance(i, str) and ID_RE.match(i)]
    return f"cw-{(max(nums) + 1 if nums else 1):04d}"


# --------------------------------------------------------------------------- anagrams
def load_anagrams(report):
    if not ANAGRAMS_FILE.exists():
        return {}
    try:
        data = load_json(ANAGRAMS_FILE)
    except ValueError as exc:
        report.add("error", "content/anagrams.json", f"invalid JSON ({exc})")
        return {}
    items = data.get("anagrams") if isinstance(data, dict) else None
    if not isinstance(items, list):
        report.add("error", "content/anagrams.json", 'must be an object with an "anagrams" list')
        return {}
    out, answers = {}, {}
    for i, a in enumerate(items):
        where = f"content/anagrams.json item #{i + 1}"
        if not isinstance(a, dict):
            report.add("error", where, "must be an object")
            continue
        aid, ans, scr, status = a.get("id"), a.get("answer"), a.get("scrambled"), a.get("status", "draft")
        if not isinstance(aid, str) or not AN_ID_RE.match(aid):
            report.add("error", where, f"id {aid!r} must look like an-0001")
            continue
        where = f"content/anagrams.json {aid}"
        if aid in out:
            report.add("error", where, "duplicate id")
        if not isinstance(ans, str) or not ANSWER_RE.match(ans):
            report.add("error", where, f"answer {ans!r} must be 3-20 capital letters A-Z, no spaces")
        elif not isinstance(scr, str) or sorted(scr) != sorted(ans):
            report.add("error", where, "scrambled must use exactly the same letters as the answer")
        elif scr == ans:
            report.add("error", where, "scrambled is identical to the answer")
        if isinstance(ans, str) and ans in answers:
            report.add("error", where, f"same answer as {answers[ans]}")
        elif isinstance(ans, str):
            answers[ans] = aid
        if status not in STATUSES:
            report.add("error", where, f"status {status!r} must be one of {STATUSES}")
        if not isinstance(a.get("hint", ""), str):
            report.add("error", where, "hint must be text")
        out[aid] = a
    return out


def build_manifest(crosswords):
    return {
        "schema_version": SCHEMA_VERSION,
        "generated_by": "tools/content.py build-index (do not edit by hand)",
        "crosswords": [
            {"id": pid, "title": p["title"], "status": p["status"], "topics": p.get("topics", []),
             "size": p["size"], "content_hash": content_hash(p), "path": f"content/crosswords/{pid}.json"}
            for pid, p in sorted(crosswords.items())
        ],
    }


def build_solutions_sql(crosswords):
    out = ["-- =====================================================================",
           "-- 005_seed_solutions.sql  (GENERATED by tools/content.py seed-solutions - do not edit)",
           "-- Loads the private answer keys used to validate leaderboard results. Never overwrites.",
           "-- Run AFTER 004_validated_results.sql.", "-- =====================================================================", "begin;"]
    for pid, p in sorted(crosswords.items()):
        rows = ["".join(r) for r in p["solution"]]
        letters = sum(1 for r in rows for ch in r if ch != "#")
        arr = "array[" + ",".join(sql_lit(r) for r in rows) + "]::text[]"
        out.append("insert into public.crossword_solutions (crossword_id, solution, letter_count) values "
                   f"({sql_lit(pid)}, {arr}, {letters}) on conflict (crossword_id) do nothing;")
    out += ["commit;", ""]
    return "\n".join(out)


def build_anagram_sql(anagrams):
    out = ["-- =====================================================================",
           "-- 009_seed_anagrams.sql  (GENERATED by tools/content.py seed-anagrams - do not edit)",
           "-- Loads the daily-anagram content. Never overwrites. Run AFTER 008_anagrams.sql.",
           "-- =====================================================================", "begin;"]
    for aid, a in sorted(anagrams.items()):
        out.append("insert into public.anagrams (id, answer, scrambled, hint, status, source_path) values "
                   f"({sql_lit(aid)}, {sql_lit(a['answer'])}, {sql_lit(a['scrambled'])}, {sql_lit(a.get('hint', ''))}, "
                   f"{sql_lit(a.get('status', 'draft'))}, 'content/anagrams.json') on conflict (id) do nothing;")
    out += ["commit;", ""]
    return "\n".join(out)


# --------------------------------------------------------------------------- CLI
def main(argv):
    cmd = argv[1] if len(argv) > 1 else "check"
    if cmd not in ("check", "build-index", "next-id", "seed-sql", "seed-solutions", "seed-anagrams", "build-all"):
        print(__doc__)
        return 2
    report = Report()
    topics, crosswords = load_all(report)
    anagrams = load_anagrams(report)
    shown = {}
    for w in report.warnings:
        key = w.split(":", 1)[0]
        shown[key] = shown.get(key, 0) + 1
        if shown[key] <= 3:
            print("WARNING  " + w)
    for key, n in shown.items():
        if n > 3:
            print(f"WARNING  {key}: ...and {n - 3} more warning(s) (this file is not published)")
    for e in report.errors:
        print("ERROR    " + e)
    if cmd == "next-id":
        print(next_id(crosswords))
        return 1 if report.errors else 0
    if report.errors:
        print(f"\n{len(report.errors)} error(s) found - fix them and run again. Nothing was written.")
        return 1
    if cmd == "check":
        pub = sum(1 for p in crosswords.values() if p.get("status") == "published")
        apub = sum(1 for a in anagrams.values() if a.get("status") == "published")
        print(f"OK: {len(crosswords)} crosswords ({pub} published), {len(topics)} topics, "
              f"{len(anagrams)} anagrams ({apub} published), {len(report.warnings)} warning(s).")
    elif cmd == "build-index":
        INDEX_FILE.write_text(json.dumps(build_index(topics, crosswords), indent=1, ensure_ascii=False) + "\n", encoding="utf-8")
        MANIFEST_FILE.write_text(json.dumps(build_manifest(crosswords), indent=1, ensure_ascii=False) + "\n", encoding="utf-8")
        print(f"Wrote {INDEX_FILE.relative_to(ROOT)} and {MANIFEST_FILE.relative_to(ROOT)}")
    elif cmd == "seed-solutions":
        SOLUTIONS_FILE.write_text(build_solutions_sql(crosswords), encoding="utf-8")
        print(f"Wrote {SOLUTIONS_FILE.relative_to(ROOT)}")
    elif cmd == "seed-anagrams":
        ANAGRAM_SEED_FILE.write_text(build_anagram_sql(anagrams), encoding="utf-8")
        print(f"Wrote {ANAGRAM_SEED_FILE.relative_to(ROOT)}")
    elif cmd == "build-all":
        INDEX_FILE.write_text(json.dumps(build_index(topics, crosswords), indent=1, ensure_ascii=False) + "\n", encoding="utf-8")
        MANIFEST_FILE.write_text(json.dumps(build_manifest(crosswords), indent=1, ensure_ascii=False) + "\n", encoding="utf-8")
        SEED_FILE.write_text(build_seed_sql(topics, crosswords), encoding="utf-8")
        SOLUTIONS_FILE.write_text(build_solutions_sql(crosswords), encoding="utf-8")
        ANAGRAM_SEED_FILE.write_text(build_anagram_sql(anagrams), encoding="utf-8")
        print("Wrote index, manifest and all seed files")
    elif cmd == "seed-sql":
        SEED_FILE.parent.mkdir(exist_ok=True)
        SEED_FILE.write_text(build_seed_sql(topics, crosswords), encoding="utf-8")
        print(f"Wrote {SEED_FILE.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
