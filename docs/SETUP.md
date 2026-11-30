# TheMedTimes Crossword — Setup guide (Phases 1–3)

Do these steps **in this order**. The database changes must go in **before** the new website files, because the new
site asks the database which crossword is today's.

Estimated time: 20–30 minutes. Everything here is additive: your old `puzzles/` folder, your `profiles` table and
your existing results are never deleted.

---

## Step 0 — Backup (2 min)
Supabase → **Table Editor** → open `profiles`, then `completions` → **Export → CSV**. Keep the files somewhere safe.
(Your original puzzle files stay in the `puzzles/` folder of the repo as a backup too.)

## Step 1 — Run the three SQL files (5 min)
Supabase → **SQL Editor** → **New query**. For each file below, open it from the repo, copy everything, paste, and
press **Run**. Run them in this order:

| # | File | What it does | Expected result |
|---|------|--------------|-----------------|
| 1 | `supabase/001_content_and_daily.sql` | Creates the content tables, security rules and the daily-selection function | "Success. No rows returned" |
| 2 | `supabase/002_seed_content.sql` | Loads the 50 crosswords, 49 topics and your daily history | "Success. No rows returned" |
| 3 | `supabase/003_results_and_accounts.sql` | Links old results to puzzle IDs, adds one-result-per-day rule, adds real account deletion | A notice: "Added the one-result-per-user-per-day rule" (or "already exists") |

All three are safe to run again.

**If file 3 says "Some users have more than one result for the same date"** the one-per-day rule was skipped (nothing
was deleted). Find the duplicates with:
```sql
select user_id, puzzle_date, count(*) from public.completions group by 1,2 having count(*) > 1;
```
Delete the extra rows you don't want to keep, then run file 3 again.

**Check it worked.** Run this; you should get one row with today's date and a crossword id:
```sql
select * from public.get_todays_crossword();
```
Run it twice: the answer must be identical. (From now on, the first visitor of each day triggers the pick and
everyone else gets the same one.)

## Step 2 — Supabase Authentication settings (3 min)
Supabase → **Authentication**:
1. **Providers → Email**: enabled (you confirmed this). Turn **on** "Confirm email" so people can't register with
   addresses that aren't theirs. Set **Minimum password length** to **8**.
2. **URL Configuration**: set **Site URL** to `https://themedtimes.github.io/The_Med_Times/` and add the same
   address under **Redirect URLs**. Without this, the confirmation email, password-reset email and Google sign-in
   can send people to the wrong place.
3. Do **not** enable magic links / email OTP. The app has no UI for them and the brief rules them out.

## Step 3 — Put the new files on GitHub (5 min)
Unzip the delivery zip and copy everything into your repo, keeping the folder structure
(GitHub → **Add file → Upload files**, drag the folders in, commit to `main`). Also delete
`.github/workflows/update-puzzle-index.yml` (it is replaced by `content-check.yml`).
Leave the `puzzles/` folder exactly as it is.

## Step 4 — Test (5 min)
Open the live site in a private/incognito window:
- [ ] The home screen appears with **no login wall**, shows "Playing as Guest" and a Sign in button.
- [ ] You can play. Finishing shows "This result wasn't recorded".
- [ ] **Sign in** → create an email account → confirmation email arrives → after confirming you get the "About You" screen.
- [ ] After setup, finish the puzzle on a **different** browser profile signed in: result appears on **Today's Leaderboard**.
- [ ] "Forgot password?" sends an email and the link lets you set a new password.
- [ ] Practice (book icon) opens a puzzle and finishing it does **not** add a leaderboard row.
- [ ] Open the site on a phone and on a laptop: both show the **same** topic today.
- [ ] Previously installed home-screen app updates after a refresh or two (service worker is now `v26`).

## Rolling back
Re-upload the old versions of `index.html` and `sw.js` (or revert the commit). The database changes are additive
and don't affect the old site: the old site keeps working because `puzzles/` and the old columns are untouched.

---

## Day-to-day

**Change the day-rollover timezone** (default India Standard Time):
```sql
update public.app_settings set value = 'Asia/Kolkata' where key = 'daily_timezone';
```

**See what was picked recently:**
```sql
select selection_date, crossword_id, cycle_number from public.daily_selections order by selection_date desc limit 20;
```

**Add a new crossword** — see `docs/CONTENT_FORMAT.md`. Until the Phase 6 admin dashboard exists, registering a new
file with the database is one paste: after your commit, the GitHub Action rebuilds `supabase/002_seed_content.sql`;
open it and run it in the SQL editor again (it only adds what's missing and never overwrites).

**The daily rules, in one paragraph.** A "cycle" is one pass through all published crosswords in random order. A
crossword can't repeat until every published one has been used in the cycle; then a new shuffled cycle starts (and
yesterday's puzzle is never repeated back-to-back). A crossword added mid-cycle joins the remaining pool of the current
cycle without resetting anything. Unpublishing a crossword removes it from future picks; past days never change.
Practice and topic play never touch any of this.
