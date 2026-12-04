# Crossword content format

Every crossword is one file: `content/crosswords/cw-NNNN.json`. The file name **is** the permanent id.
Dates are never used as identity.

```json
{
  "schema_version": 1,
  "id": "cw-0051",
  "title": "Heart Failure Drugs",
  "topics": ["cardiovascular-pharmacology"],
  "status": "published",
  "size": 15,
  "solution": [["#","H","E","A","R","T", "..."], "... 15 rows of 15 cells ..."],
  "clues": {
    "across": [{"number": 1, "row": 0, "col": 1, "len": 5, "clue": "Organ that pumps blood"}],
    "down":   [{"number": 1, "row": 0, "col": 1, "len": 6, "clue": "..."}]
  }
}
```

| Field | Rules |
|---|---|
| `id` | `cw-` + at least 4 digits, equal to the file name. Get the next free one with `python3 tools/content.py next-id`. |
| `title` | Shown to players. |
| `topics` | Topic slugs from `content/topics.json`. A published crossword needs at least one. One topic can have many crosswords. |
| `status` | `draft` (work in progress, not shown), `published`, `unpublished` (hidden again), `archived`. Only `published` is shown or picked as the daily puzzle. |
| `solution` | `size` × `size` grid; each cell is `"#"` (black) or one capital letter. |
| `clues` | Each word of 2+ letters needs exactly one clue. `row`/`col` is where the word starts (0-based), `len` its length, `number` the grid number (reading order, one number per start cell, shared by across and down). |
| `legacy` | Optional. Used by the migrated puzzles to keep their old dates. |

**To add a new topic**, add `{"slug": "cardiovascular-pharmacology", "name": "Cardiovascular Pharmacology", "description": "", "visibility": "public"}` to `content/topics.json`.

## Adding a crossword
1. Copy an existing file, rename it to the next id (`python3 tools/content.py next-id`), change the content.
2. Optionally check locally: `python3 tools/content.py check`. GitHub runs the same check on every commit.
3. Commit to `main`. GitHub rebuilds `content/index.json` and `content/manifest.json`.
4. In the admin dashboard: **Sync from GitHub → Import → Publish** (see `docs/ADMIN.md`).

Errors are reported for: malformed JSON, bad grid cells, clues that don't line up with the grid, unclued or duplicated
words, wrong numbering, unknown topics, id/file-name mismatch, duplicate ids, and identical duplicate puzzles.
Problems in a `draft` are shown as warnings so unfinished work never blocks a deploy.

## Anagrams: `content/anagrams.json`
```json
{"id": "an-0041", "answer": "ANEURYSM", "scrambled": "MYSANURE", "hint": "Localized dilation of a blood vessel", "status": "published"}
```
`answer`: 3-20 capital letters, no spaces. `scrambled`: the same letters in a different order. Each answer may appear once.
Import and publish them from the dashboard's **Anagrams** tab.

See `content/MIGRATION_REPORT.md` for exactly what was changed during the migration.
