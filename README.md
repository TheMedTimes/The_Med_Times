# TheMedTimes Crossword

The daily crossword for MBBS students. Static site (GitHub Pages) + Supabase.

- `index.html`, `sw.js`, `manifest.json` — the app (PWA)
- `content/` — crossword files, topics, generated index (see `docs/CONTENT_FORMAT.md`)
- `supabase/` — database migrations, run in order (see `docs/SETUP.md`)
- `tools/content.py` — validate / index / seed-SQL tooling; `tools/migrate_legacy.py` — the one-off migration that was used
- `puzzles/` — the original dated puzzle files, kept untouched as a backup
