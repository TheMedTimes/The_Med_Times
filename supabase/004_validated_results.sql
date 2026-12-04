-- =====================================================================
-- 004_validated_results.sql   (Phase 4)
-- TheMedTimes Crossword — server-validated Daily Crossword results
--
-- After this file, the browser can no longer insert into `completions` directly.
-- The ONLY way to appear on the leaderboard is submit_daily_result(), which the server checks:
--   * you must be signed in
--   * the puzzle and date are the SERVER's (you cannot post for another day or puzzle)
--   * the grid you send must exactly match the stored solution
--   * you can only have one result per day
--   * the time must be plausible, and the server must have seen you START the puzzle
-- Run order: after 001-003, then 005 (generated solutions seed). SAFE TO RE-RUN.
-- =====================================================================
begin;

-- Answer key, kept private on the server (no client policies, no privileges).
create table if not exists public.crossword_solutions (
  crossword_id text primary key references public.crosswords (id) on delete cascade,
  solution     text[] not null,          -- one string per row, '#' = black cell
  letter_count integer not null check (letter_count > 0),
  updated_at   timestamptz not null default now()
);
alter table public.crossword_solutions enable row level security;
revoke all on public.crossword_solutions from anon, authenticated;

-- When did this person start today's puzzle? (server clock, so it cannot be faked by the browser)
create table if not exists public.daily_attempts (
  user_id        uuid not null references auth.users (id) on delete cascade,
  selection_date date not null,
  started_at     timestamptz not null default now(),
  primary key (user_id, selection_date)
);
alter table public.daily_attempts enable row level security;
revoke all on public.daily_attempts from anon, authenticated;

-- Called by the app when a signed-in player starts the Daily puzzle. Idempotent.
create or replace function public.start_daily_attempt() returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'not_signed_in' using errcode = '28000'; end if;
  insert into public.daily_attempts (user_id, selection_date)
  values (v_uid, public.current_daily_date())
  on conflict do nothing;
end;
$$;

-- p_date: the day the player was solving (normally today; yesterday is accepted for 6 hours after midnight
--         so someone who started before the rollover can still finish).
-- p_grid: one string per row, '#' for black cells, capital letters otherwise.
create or replace function public.submit_daily_result(p_date date, p_grid text[], p_time_seconds integer, p_revealed boolean default false)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_uid     uuid := auth.uid();
  v_today   date := public.current_daily_date();
  v_sel     public.daily_selections;
  v_sol     text[];
  v_letters integer;
  v_started timestamptz;
  v_elapsed numeric;
  v_floor   integer;
  v_prev    integer;
  v_roll    timestamptz;
begin
  if v_uid is null then raise exception 'not_signed_in' using errcode = '28000'; end if;
  if p_date is null or p_time_seconds is null or p_grid is null then raise exception 'bad_request'; end if;

  if p_date <> v_today then
    -- yesterday is only accepted shortly after the rollover
    v_roll := (v_today::timestamp at time zone public._daily_timezone());
    if not (p_date = v_today - 1 and now() < v_roll + interval '6 hours') then
      raise exception 'wrong_day';
    end if;
  end if;

  select * into v_sel from public.daily_selections where selection_date = p_date;
  if v_sel.selection_date is null then raise exception 'wrong_day'; end if;

  -- Already submitted? Return the stored result (safe to retry).
  select time_seconds into v_prev from public.completions
   where user_id = v_uid and puzzle_date = p_date::text;
  if found then return jsonb_build_object('status', 'already_submitted', 'time_seconds', v_prev); end if;

  select solution, letter_count into v_sol, v_letters
    from public.crossword_solutions where crossword_id = v_sel.crossword_id;
  if not found then raise exception 'solution_missing'; end if;
  if p_grid is distinct from v_sol then raise exception 'incorrect_grid'; end if;

  select started_at into v_started from public.daily_attempts
   where user_id = v_uid and selection_date = p_date;
  if not found then raise exception 'no_attempt'; end if;

  -- Plausibility. 0.15 seconds per letter is far faster than any human can actually solve a puzzle.
  v_floor   := greatest(10, ceil(v_letters * 0.15)::integer);
  v_elapsed := extract(epoch from (now() - v_started));
  if p_time_seconds < v_floor or p_time_seconds > 172800 then raise exception 'implausible_time'; end if;
  if v_elapsed < v_floor then
    raise exception 'too_fast' using hint = ceil(v_floor - v_elapsed)::text;   -- the app waits and retries
  end if;

  begin
    insert into public.completions (user_id, puzzle_date, puzzle_id, time_seconds, revealed)
    values (v_uid, p_date::text, v_sel.crossword_id, p_time_seconds, coalesce(p_revealed, false));
  exception when unique_violation then
    return jsonb_build_object('status', 'already_submitted');
  end;
  return jsonb_build_object('status', 'ok', 'time_seconds', p_time_seconds);
end;
$$;

revoke all on function public.start_daily_attempt() from public, anon;
revoke all on function public.submit_daily_result(date, text[], integer, boolean) from public, anon;
grant execute on function public.start_daily_attempt() to authenticated;
grant execute on function public.submit_daily_result(date, text[], integer, boolean) to authenticated;

-- Close the old door: no more direct writes from the browser.
drop policy if exists "Users can insert own completions" on public.completions;
revoke insert, update, delete on public.completions from anon, authenticated;

commit;
