-- =====================================================================
-- 001_content_and_daily.sql   (Phase 1 + Phase 2)
-- TheMedTimes Crossword
--
-- Creates: topics, crosswords, crossword_topics, daily_selections, app_settings
-- Creates: the global, non-repeating daily-crossword selection function.
--
-- SAFE TO RE-RUN: everything uses "if not exists" / "or replace" and never deletes data.
-- It does not touch your existing profiles or completions tables (see 003 for that).
-- Run order:  001  ->  002 (seed)  ->  003
-- =====================================================================
begin;

-- ---------------------------------------------------------------------
-- Settings (server-side only; no client can read or change these)
-- ---------------------------------------------------------------------
create table if not exists public.app_settings (
  key        text primary key,
  value      text not null,
  updated_at timestamptz not null default now()
);
-- The calendar day rolls over at midnight in this timezone. Change it here if you ever need to:
--   update public.app_settings set value = 'Asia/Kolkata' where key = 'daily_timezone';
insert into public.app_settings (key, value) values ('daily_timezone', 'Asia/Kolkata')
  on conflict (key) do nothing;

-- ---------------------------------------------------------------------
-- Content tables
-- ---------------------------------------------------------------------
create table if not exists public.topics (
  slug        text primary key check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  name        text not null check (length(btrim(name)) > 0),
  description text not null default '',
  visibility  text not null default 'public' check (visibility in ('public', 'hidden')),
  created_at  timestamptz not null default now()
);

-- Metadata about each crossword. The grid and clues live in content/crosswords/<id>.json in the repo;
-- content_hash lets the (Phase 6) sync tooling detect when a file changed.
create table if not exists public.crosswords (
  id           text primary key check (id ~ '^cw-[0-9]{4,}$'),
  title        text not null check (length(btrim(title)) > 0),
  status       text not null default 'draft' check (status in ('draft', 'published', 'unpublished', 'archived')),
  size         integer not null check (size between 5 and 30),
  legacy_dates date[] not null default '{}',
  content_hash text not null,
  source_path  text,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

-- A topic can hold many crosswords, and a crossword can belong to several topics.
create table if not exists public.crossword_topics (
  crossword_id text not null references public.crosswords (id) on delete cascade,
  topic_slug   text not null references public.topics (slug) on delete restrict on update cascade,
  primary key (crossword_id, topic_slug)
);
create index if not exists crossword_topics_topic_idx on public.crossword_topics (topic_slug);

-- One row per calendar day: which crossword was the Daily Crossword.
-- cycle_number 0 = history from before the migration (does not count towards a live cycle).
create table if not exists public.daily_selections (
  selection_date date primary key,
  crossword_id   text not null references public.crosswords (id) on delete restrict,
  cycle_number   integer not null check (cycle_number >= 0),
  source         text not null default 'auto' check (source in ('auto', 'legacy', 'admin')),
  selected_at    timestamptz not null default now()
);
create index if not exists daily_selections_cycle_idx on public.daily_selections (cycle_number, crossword_id);

-- ---------------------------------------------------------------------
-- Row Level Security: the public can READ what it needs; nobody but the server can WRITE.
-- ---------------------------------------------------------------------
alter table public.app_settings     enable row level security;
alter table public.topics           enable row level security;
alter table public.crosswords       enable row level security;
alter table public.crossword_topics enable row level security;
alter table public.daily_selections enable row level security;

drop policy if exists "Public can read public topics" on public.topics;
create policy "Public can read public topics" on public.topics
  for select to anon, authenticated using (visibility = 'public');

drop policy if exists "Public can read published crosswords" on public.crosswords;
create policy "Public can read published crosswords" on public.crosswords
  for select to anon, authenticated using (status = 'published');

drop policy if exists "Public can read crossword topics" on public.crossword_topics;
create policy "Public can read crossword topics" on public.crossword_topics
  for select to anon, authenticated using (true);

drop policy if exists "Public can read daily selections" on public.daily_selections;
create policy "Public can read daily selections" on public.daily_selections
  for select to anon, authenticated using (true);

-- No INSERT/UPDATE/DELETE policies exist for these tables, and we also remove the privileges outright
-- (Supabase grants broad table privileges by default).
revoke all on public.app_settings, public.topics, public.crosswords,
              public.crossword_topics, public.daily_selections from anon, authenticated;
grant select on public.topics, public.crosswords, public.crossword_topics, public.daily_selections
  to anon, authenticated;

-- ---------------------------------------------------------------------
-- Daily selection
-- ---------------------------------------------------------------------
create or replace function public._daily_timezone() returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select value from public.app_settings where key = 'daily_timezone'), 'Asia/Kolkata');
$$;

-- "Today" for the whole product, in the configured timezone.
create or replace function public.current_daily_date() returns date
language sql stable security definer set search_path = public, pg_temp as $$
  select (now() at time zone public._daily_timezone())::date;
$$;

-- Core logic (server-only). Returns the selection for p_date, creating it on first call.
--
-- THE CYCLE RULES
--  * A "cycle" is one pass through the published crosswords in random order.
--  * A crossword is eligible if it is published and has not been used in the current cycle.
--  * When nothing is eligible, a new cycle starts with every published crossword eligible again.
--  * A crossword added (or re-published) mid-cycle simply joins the remaining pool of the current cycle:
--    the cycle is not reset and days that were already selected never change.
--  * A crossword that is unpublished/archived is skipped from then on; past selections keep their history.
--  * At the start of a new cycle, yesterday's puzzle is avoided so you never get the same one twice in a row
--    (unless it is the only published crossword).
--  * Practice/topic play never calls this function, so it cannot affect the cycle.
create or replace function public.select_daily_crossword(p_date date)
returns public.daily_selections
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  r        public.daily_selections;
  v_cycle  integer;
  v_pick   text;
  v_last   text;
begin
  select * into r from public.daily_selections where selection_date = p_date;
  if found then return r; end if;

  -- One selection at a time, so simultaneous first visitors of the day cannot pick different puzzles.
  perform pg_advisory_xact_lock(727001);

  select * into r from public.daily_selections where selection_date = p_date;
  if found then return r; end if;

  select greatest(coalesce(max(cycle_number), 0), 1) into v_cycle from public.daily_selections;

  select c.id into v_pick
  from public.crosswords c
  where c.status = 'published'
    and not exists (select 1 from public.daily_selections ds
                    where ds.crossword_id = c.id and ds.cycle_number = v_cycle)
  order by random() limit 1;

  if v_pick is null then
    -- Every published crossword has been used in this cycle: start the next one.
    v_cycle := v_cycle + 1;
    select ds.crossword_id into v_last from public.daily_selections ds
      where ds.selection_date < p_date order by ds.selection_date desc limit 1;
    select c.id into v_pick from public.crosswords c
      where c.status = 'published' and c.id is distinct from v_last
      order by random() limit 1;
    if v_pick is null then
      select c.id into v_pick from public.crosswords c where c.status = 'published' order by random() limit 1;
    end if;
  end if;

  if v_pick is null then
    return null;  -- nothing is published yet
  end if;

  insert into public.daily_selections (selection_date, crossword_id, cycle_number, source)
  values (p_date, v_pick, v_cycle, 'auto')
  returning * into r;
  return r;
end;
$$;

-- What the app calls. It takes NO arguments, so a client can never ask for another date.
create or replace function public.get_todays_crossword()
returns table (out_date date, out_crossword_id text, out_cycle integer, out_next_rollover timestamptz)
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_tz   text := public._daily_timezone();
  v_date date := (now() at time zone public._daily_timezone())::date;
  r      public.daily_selections;
begin
  r := public.select_daily_crossword(v_date);
  if r.selection_date is null then
    return;  -- zero rows: no published crossword exists
  end if;
  return query select r.selection_date, r.crossword_id, r.cycle_number,
                      ((v_date + 1)::timestamp at time zone v_tz);
end;
$$;

revoke all on function public._daily_timezone()            from public, anon, authenticated;
revoke all on function public.select_daily_crossword(date) from public, anon, authenticated;
revoke all on function public.get_todays_crossword()       from public;
revoke all on function public.current_daily_date()         from public;
grant execute on function public.get_todays_crossword() to anon, authenticated;
grant execute on function public.current_daily_date()   to anon, authenticated;
-- select_daily_crossword is for the server / admin tooling only (Supabase's service_role key).
grant execute on function public.select_daily_crossword(date) to service_role;

commit;
