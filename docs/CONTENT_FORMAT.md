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

## Adding a crossword (current workflow)
1. Copy an existing file, rename it to the next id, change the content.
2. `python3 tools/content.py check` — fix every `ERROR` it lists (or push and let GitHub's check do it; a failing check stops the publish).
3. Commit to `main`. GitHub regenerates `content/index.json` (the website's practice list) and `supabase/002_seed_content.sql`.
4. Run the new `002_seed_content.sql` in the Supabase SQL editor. The new crossword joins the library and the remaining daily pool.

Errors are reported for: malformed JSON, bad grid cells, clues that don't line up with the grid, unclued or duplicated
words, wrong numbering, unknown topics, id/file-name mismatch, duplicate ids, and identical duplicate puzzles.
Problems in a `draft` are shown as warnings so unfinished work never blocks a deploy.

See `content/MIGRATION_REPORT.md` for exactly what was changed during the migration.
