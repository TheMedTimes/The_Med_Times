# TheMedTimes Crossword

The daily crossword for MBBS students. Static site (GitHub Pages) + Supabase.

- `index.html`, `sw.js`, `manifest.json` — the app (PWA): daily crossword, leaderboard, topic library, daily anagram
- `admin.html` — admin dashboard (publish content, topics, anagrams, audit log)
- `content/` — crossword files, topics, anagrams, generated index/manifest (`docs/CONTENT_FORMAT.md`)
- `supabase/` — database migrations 001–009, run in order (`docs/SETUP.md`, `docs/SETUP_PHASES_4-7.md`)
- `tools/content.py` — validate / index / seed tooling; `tools/migrate_legacy.py`, `tools/make_starter_anagrams.py` — one-off scripts already used
- `docs/ADMIN.md` — how to publish content
- `puzzles/` — the original dated puzzle files, kept untouched as a backup
