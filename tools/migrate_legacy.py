#!/usr/bin/env python3
"""
ONE-OFF migration: puzzles/YYYY-MM-DD.json  ->  content/crosswords/cw-NNNN.json

* Gives every distinct crossword a stable id (cw-0001, cw-0002 ... in order of first use).
* Merges byte-identical puzzles that were published on more than one date.
* Turns each old "topic" string into a topic record (topics.json).
* Applies ONLY the small, explicitly listed repairs in REPAIRS below, and prints a
  before/after for each. Every other byte of puzzle content is carried over untouched.
* Leaves the original puzzles/ folder exactly as it was (it stays as your untouched backup).
* Writes content/MIGRATION_REPORT.md.

Run from the repository root:  python tools/migrate_legacy.py
It refuses to run if content/crosswords already exists, so it can never overwrite live content.
"""
import copy
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import content as C  # noqa: E402

LEGACY = C.ROOT / "puzzles"

# Verified, mechanical repairs. Each one is justified by the grid itself.
#  renumber_geometry: the clue NUMBER is correct, but its row/col/len disagree with the word
#                     that actually carries that number in the grid; take them from the grid.
#  renumber_from_grid: every clue's row/col/len is a valid grid word, but its displayed NUMBER was not the
#                     grid's number for that cell; take the number from the grid.
#  move_direction:    a clue was filed under the wrong direction; its stated start and length
#                     exactly match the only unclued word in the other direction.
REPAIRS = {
    "2026-03-14": [("renumber_geometry", "down", [7, 9, 15])],
    "2026-03-16": [("renumber_geometry", "down", [7, 9, 15])],  # byte-identical to 03-14
    "2026-04-17": [("move_direction", "across", 1, "down")],
    # Clue numbers (shown to players in the clue bar/list) did not match the numbers drawn in the grid.
    "2026-03-30": [("renumber_from_grid",)],
    "2026-03-31": [("renumber_from_grid",)],
    "2026-05-19": [("renumber_from_grid",)],
}
# Puzzles that cannot be repaired mechanically are kept but NOT published.
NOT_PUBLISHED = {
    "2026-03-17": "The clue list does not fit the grid: clue numbers do not follow the grid numbering and the "
                  "down word MIGRATORY is misaligned in the grid (it reads MIGRASTOR). It needs a human to re-author it.",
}


def compact(obj):
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":"))


def render(p):
    lines = ["{"]
    lines.append(f'  "schema_version": {p["schema_version"]},')
    lines.append(f'  "id": {compact(p["id"])},')
    lines.append(f'  "title": {compact(p["title"])},')
    lines.append(f'  "topics": {compact(p["topics"])},')
    lines.append(f'  "status": {compact(p["status"])},')
    lines.append(f'  "size": {p["size"]},')
    lines.append('  "solution": [')
    lines.append(",\n".join("    " + compact(row) for row in p["solution"]))
    lines.append("  ],")
    lines.append('  "clues": {')
    for i, d in enumerate(("across", "down")):
        lines.append(f'    "{d}": [')
        lines.append(",\n".join("      " + compact(c) for c in p["clues"][d]))
        lines.append("    ]" + ("," if i == 0 else ""))
    lines.append("  },")
    lines.append(f'  "legacy": {json.dumps(p["legacy"], ensure_ascii=False, indent=2).replace(chr(10), chr(10) + "  ")}')
    lines.append("}")
    return "\n".join(lines) + "\n"


def apply_repairs(puzzle, date, log):
    g, S = puzzle["solution"], puzzle["size"]
    nums = C.numbering(g, S)
    inv = {v["number"]: k for k, v in nums.items()}
    for rep in REPAIRS.get(date, []):
        if rep[0] == "renumber_geometry":
            _, direction, numbers = rep
            for n in numbers:
                clue = next(c for c in puzzle["clues"][direction] if c["number"] == n)
                r, c = inv[n]
                assert nums[(r, c)][direction], (date, direction, n)
                length = C.word_len(g, S, r, c, direction)
                before = dict(clue)
                clue.update(row=r, col=c, len=length)
                log.append(f"- {date} {direction} clue {n} ({clue['clue']!r}): "
                           f"row/col/len {before['row']},{before['col']},{before['len']} -> {r},{c},{length}; "
                           f"the grid word is now `{C.word_text(g, r, c, length, direction)}`")
        elif rep[0] == "renumber_from_grid":
            changed = []
            for direction in ("across", "down"):
                for clue in puzzle["clues"][direction]:
                    info = nums[(clue["row"], clue["col"])]
                    assert info[direction] and C.word_len(g, S, clue["row"], clue["col"], direction) == clue["len"]
                    if clue["number"] != info["number"]:
                        changed.append(f"{direction} {clue['number']}->{info['number']}")
                        clue["number"] = info["number"]
                puzzle["clues"][direction].sort(key=lambda x: x["number"])
            log.append(f"- {date}: {len(changed)} clue numbers corrected to match the grid numbering "
                       f"(row/col/len were already correct): " + ", ".join(changed))
        elif rep[0] == "move_direction":
            _, frm, number, to = rep
            clue = next(c for c in puzzle["clues"][frm] if c["number"] == number)
            r, c, ln = clue["row"], clue["col"], clue["len"]
            assert C.word_len(g, S, r, c, to) == ln, "length does not match the word in the other direction"
            assert not any((x["row"], x["col"]) == (r, c) for x in puzzle["clues"][to]), "word already clued"
            puzzle["clues"][frm].remove(clue)
            moved = dict(clue, number=nums[(r, c)]["number"])
            puzzle["clues"][to].append(moved)
            puzzle["clues"][to].sort(key=lambda x: x["number"])
            log.append(f"- {date} clue {number} ({clue['clue']!r}) moved from {frm} to {to}; "
                       f"its answer in the grid is `{C.word_text(g, r, c, ln, to)}`")
    return puzzle


def main():
    if C.CROSSWORDS.exists() and any(C.CROSSWORDS.glob("*.json")):
        sys.exit("content/crosswords already contains files - refusing to overwrite. Nothing was changed.")
    files = sorted(p for p in LEGACY.glob("2*.json"))
    raw = [(f.stem, C.load_json(f)) for f in files]
    log, topics, by_hash, order = [], {}, {}, []

    for date, d in raw:
        key = C.content_hash({"size": d["size"], "solution": d["solution"], "clues": d["clues"]})
        if key in by_hash:
            by_hash[key]["legacy"]["dates"].append(date)
            assert by_hash[key]["title"] == d["topic"].strip(), "merged puzzles must share a topic"
            log.append(f"- {date} is identical to {by_hash[key]['legacy']['dates'][0]}; merged into {by_hash[key]['id']} "
                       f"(both dates are kept in `legacy.dates`)")
            continue
        pid = f"cw-{len(order) + 1:04d}"
        name = d["topic"].strip()
        slug = C.slugify(name)
        if slug in topics and topics[slug]["name"] != name:
            sys.exit(f"topic slug collision: {name!r} vs {topics[slug]['name']!r}")
        topics.setdefault(slug, {"slug": slug, "name": name, "description": "", "visibility": "public"})
        nxt = d.get("next_topic")
        p = {
            "schema_version": C.SCHEMA_VERSION, "id": pid, "title": name, "topics": [slug],
            "status": "published", "size": d["size"],
            "solution": copy.deepcopy(d["solution"]), "clues": copy.deepcopy(d["clues"]),
            "legacy": {"dates": [date]},
        }
        if nxt not in (None, "", "null", "TBD"):
            p["legacy"]["next_topic"] = nxt
        by_hash[key] = p
        order.append(p)

    for p in order:
        first = p["legacy"]["dates"][0]
        apply_repairs(p, first, log)
        if first in NOT_PUBLISHED:
            p["status"] = "draft"
            p["legacy"]["notes"] = [NOT_PUBLISHED[first]]
            log.append(f"- {first} -> {p['id']} set to **draft** (not published): {NOT_PUBLISHED[first]}")

    C.CROSSWORDS.mkdir(parents=True, exist_ok=True)
    for p in order:
        (C.CROSSWORDS / f"{p['id']}.json").write_text(render(p), encoding="utf-8")
    C.TOPICS_FILE.write_text(json.dumps({"schema_version": 1, "topics": list(topics.values())},
                                        indent=1, ensure_ascii=False) + "\n", encoding="utf-8")

    rows = ["| id | title | legacy date(s) | status |", "|---|---|---|---|"]
    for p in order:
        rows.append(f"| {p['id']} | {p['title']} | {', '.join(p['legacy']['dates'])} | {p['status']} |")
    report = [
        "# Migration report", "",
        f"Source: `puzzles/` ({len(raw)} dated files).  Result: {len(order)} crosswords, {len(topics)} topics.", "",
        "Original files in `puzzles/` were not modified or deleted - they remain as the backup.", "",
        "## Changes made to puzzle data", "", *log, "",
        "## Crossword list", "", *rows, "",
    ]
    (C.CONTENT / "MIGRATION_REPORT.md").write_text("\n".join(report), encoding="utf-8")
    print(f"Wrote {len(order)} crosswords, {len(topics)} topics.")
    print("\n".join(log))


if __name__ == "__main__":
    main()
