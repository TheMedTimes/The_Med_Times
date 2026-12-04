# Admin dashboard guide

Open `https://themedtimes.github.io/The_Med_Times/admin.html` and sign in with your administrator account.
Only accounts in the `user_roles` table can use it; every action is re-checked by the database, so knowing the
page address is not enough.

## Publishing a new crossword (the one workflow)
1. **GitHub:** add a file in `content/crosswords/` (format: `docs/CONTENT_FORMAT.md`) and commit to `main`.
   A GitHub check validates it. A broken file turns the commit red with a list of problems; nothing goes live.
2. Wait about a minute for the site to redeploy.
3. **Sync from GitHub → Check for new content.** New files are listed.
4. **Import** them. They arrive as **drafts** (invisible to players).
5. **Crosswords** tab: check the topics (button **Topics**), set status **published** and press **Apply**.
   It is now in the topic library and in the pool for future daily picks.

## What each status means
| Status | Players see it? | Eligible for the daily pick? |
|---|---|---|
| draft | no | no |
| published | yes (library) | yes |
| unpublished | no | no |
| archived | no | no |

## Rules the system enforces for you
- Sync **never changes a status** and **never deletes** anything.
- A changed file is **never applied automatically**. You approve each one, and only if the puzzle has never been a Daily.
- A puzzle that **has been a Daily Crossword is frozen** (its leaderboard history refers to it). Add fixes under a new id.
- Publishing/unpublishing **never changes a day already selected** and never removes leaderboard results.
- A crossword added mid-cycle joins the remaining pool of the current cycle without resetting it.
- Every change is listed in **Audit log** with who and when.

## Other tabs
- **Topics:** add or rename topics, hide them from the library.
- **Anagrams:** same draft → publish flow, from `content/anagrams.json` (answers visible only to admins).
- **Daily history:** which crossword was picked each day (cycle 0 = before the migration).

## Adding or removing an administrator
```sql
insert into public.user_roles (user_id, role) select id, 'admin' from auth.users where email = 'person@example.com';
delete from public.user_roles where user_id = (select id from auth.users where email = 'person@example.com');
```
