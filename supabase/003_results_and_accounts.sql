-- =====================================================================
-- 003_results_and_accounts.sql   (Phase 3 support)
-- TheMedTimes Crossword
--
-- 1. Adds completions.puzzle_id so every leaderboard result is tied to a stable puzzle id
--    (and fills it in for your existing results).
-- 2. Makes sure a user can only have ONE result per day (adds the rule only if it is safe to).
-- 3. Adds delete_my_account(): the old in-app "Delete my account" could not actually delete
--    anything, because no DELETE rules exist on profiles/completions.
--
-- SAFE TO RE-RUN. Never deletes existing results. Run after 001 and 002.
-- =====================================================================
begin;

-- 1 -------------------------------------------------------------------
alter table public.completions
  add column if not exists puzzle_id text references public.crosswords (id);

-- Existing rows: link each old result to the crossword that was the daily puzzle on that date.
update public.completions c
   set puzzle_id = ds.crossword_id
  from public.daily_selections ds
 where ds.selection_date::text = c.puzzle_date
   and c.puzzle_id is null;

create index if not exists completions_date_time_idx on public.completions (puzzle_date, time_seconds);

-- 2 -------------------------------------------------------------------
do $$
begin
  if exists (
    select 1
      from pg_index i
      join pg_class t on t.oid = i.indrelid
      join pg_namespace n on n.oid = t.relnamespace
     where n.nspname = 'public' and t.relname = 'completions'
       and i.indisunique and i.indpred is null
       and (select array_agg(a.attname::text order by a.attname::text)
              from pg_attribute a
             where a.attrelid = t.oid and a.attnum = any (i.indkey)) = array['puzzle_date', 'user_id']
  ) then
    raise notice 'A one-result-per-user-per-day rule already exists. Nothing to do.';
  elsif exists (select 1 from public.completions group by user_id, puzzle_date having count(*) > 1) then
    raise warning 'Some users have more than one result for the same date, so the one-per-day rule was NOT added. '
                  'Use the duplicate-finder query in docs/SETUP.md, clean those rows up, then run this file again.';
  else
    create unique index completions_user_date_unique on public.completions (user_id, puzzle_date);
    raise notice 'Added the one-result-per-user-per-day rule.';
  end if;
end $$;

-- 3 -------------------------------------------------------------------
create or replace function public.delete_my_account() returns void
language plpgsql security definer set search_path = public, auth, pg_temp as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'You must be signed in to delete your account.' using errcode = '28000';
  end if;
  delete from public.completions where user_id = v_uid;
  delete from public.profiles    where id      = v_uid;
  delete from auth.users         where id      = v_uid;
end;
$$;

revoke all on function public.delete_my_account() from public, anon;
grant execute on function public.delete_my_account() to authenticated;

commit;
