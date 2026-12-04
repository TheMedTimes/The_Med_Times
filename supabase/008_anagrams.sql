-- =====================================================================
-- 008_anagrams.sql   (Phase 7)
-- Daily Anagram: its own content, its own global non-repeating cycle, separate from the crossword history.
-- Answers are private: the browser only ever receives the scrambled letters and the hint, and asks the
-- server "is this right?". Run after 007 (it reuses the admin helpers). SAFE TO RE-RUN.
-- =====================================================================
begin;

create table if not exists public.anagrams (
  id           text primary key check (id ~ '^an-[0-9]{4,}$'),
  answer       text not null check (answer ~ '^[A-Z]{3,20}$'),
  scrambled    text not null,
  hint         text not null default '',
  status       text not null default 'draft' check (status in ('draft', 'published', 'unpublished', 'archived')),
  source_path  text,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  check (length(scrambled) = length(answer) and scrambled <> answer)
);
create unique index if not exists anagrams_answer_unique on public.anagrams (answer);

create table if not exists public.daily_anagram_selections (
  selection_date date primary key,
  anagram_id     text not null references public.anagrams (id) on delete restrict,
  cycle_number   integer not null check (cycle_number >= 1),
  source         text not null default 'auto' check (source in ('auto', 'admin')),
  selected_at    timestamptz not null default now()
);
create index if not exists daily_anagram_cycle_idx on public.daily_anagram_selections (cycle_number, anagram_id);

alter table public.anagrams enable row level security;
alter table public.daily_anagram_selections enable row level security;
revoke all on public.anagrams, public.daily_anagram_selections from anon, authenticated;   -- RPC access only

-- Same cycle rules as the crossword (see 001), tracked independently.
create or replace function public.select_daily_anagram(p_date date) returns public.daily_anagram_selections
language plpgsql security definer set search_path = public, pg_temp as $$
declare r public.daily_anagram_selections; v_cycle integer; v_pick text; v_last text;
begin
  select * into r from public.daily_anagram_selections where selection_date = p_date;
  if found then return r; end if;
  perform pg_advisory_xact_lock(727002);
  select * into r from public.daily_anagram_selections where selection_date = p_date;
  if found then return r; end if;

  select greatest(coalesce(max(cycle_number), 0), 1) into v_cycle from public.daily_anagram_selections;
  select a.id into v_pick from public.anagrams a
   where a.status = 'published'
     and not exists (select 1 from public.daily_anagram_selections s where s.anagram_id = a.id and s.cycle_number = v_cycle)
   order by random() limit 1;
  if v_pick is null then
    v_cycle := v_cycle + 1;
    select s.anagram_id into v_last from public.daily_anagram_selections s where s.selection_date < p_date order by s.selection_date desc limit 1;
    select a.id into v_pick from public.anagrams a where a.status = 'published' and a.id is distinct from v_last order by random() limit 1;
    if v_pick is null then select a.id into v_pick from public.anagrams a where a.status = 'published' order by random() limit 1; end if;
  end if;
  if v_pick is null then return null; end if;
  insert into public.daily_anagram_selections (selection_date, anagram_id, cycle_number, source)
  values (p_date, v_pick, v_cycle, 'auto') returning * into r;
  return r;
end;
$$;

create or replace function public.get_todays_anagram()
returns table (out_date date, out_id text, out_scrambled text, out_hint text, out_length integer, out_next_rollover timestamptz)
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_tz text := public._daily_timezone(); v_date date := public.current_daily_date(); r public.daily_anagram_selections; a public.anagrams;
begin
  r := public.select_daily_anagram(v_date);
  if r.selection_date is null then return; end if;
  select * into a from public.anagrams where id = r.anagram_id;
  return query select r.selection_date, a.id, a.scrambled, a.hint, length(a.answer), ((v_date + 1)::timestamp at time zone v_tz);
end;
$$;

create or replace function public.check_todays_anagram(p_guess text) returns boolean
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v_answer text;
begin
  select a.answer into v_answer from public.daily_anagram_selections s join public.anagrams a on a.id = s.anagram_id
   where s.selection_date = public.current_daily_date();
  if v_answer is null then return false; end if;
  return upper(regexp_replace(coalesce(p_guess, ''), '[^A-Za-z]', '', 'g')) = v_answer;
end;
$$;

create or replace function public.reveal_todays_anagram() returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select a.answer from public.daily_anagram_selections s join public.anagrams a on a.id = s.anagram_id
   where s.selection_date = public.current_daily_date();
$$;

-- ---------- admin ----------
create or replace function public.admin_list_anagrams() returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  perform public._require_admin();
  return (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'answer', a.answer, 'scrambled', a.scrambled, 'hint', a.hint, 'status', a.status,
      'times_used', (select count(*) from public.daily_anagram_selections s where s.anagram_id = a.id),
      'last_used', (select max(selection_date) from public.daily_anagram_selections s where s.anagram_id = a.id)) order by a.id), '[]'::jsonb) from public.anagrams a);
end;
$$;

create or replace function public.admin_set_anagram_status(p_id text, p_status text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_old text;
begin
  perform public._require_admin();
  if p_status not in ('draft', 'published', 'unpublished', 'archived') then raise exception 'bad_status'; end if;
  select status into v_old from public.anagrams where id = p_id for update;
  if not found then raise exception 'not_found'; end if;
  update public.anagrams set status = p_status, updated_at = now() where id = p_id;
  perform public._audit('set_anagram_status', p_id, jsonb_build_object('from', v_old, 'to', p_status));
  return jsonb_build_object('id', p_id, 'status', p_status);
end;
$$;

-- Items: [{id, answer, scrambled, hint}]. New ids become drafts; existing ids are never overwritten.
create or replace function public.admin_import_anagrams(p_items jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare it jsonb; v_id text; v_ans text; v_scr text; v_res jsonb := '[]'::jsonb; v_old record;
begin
  perform public._require_admin();
  for it in select * from jsonb_array_elements(p_items) loop
    v_id := it->>'id'; v_ans := it->>'answer'; v_scr := it->>'scrambled';
    if v_id is null or v_id !~ '^an-[0-9]{4,}$' or v_ans is null or v_ans !~ '^[A-Z]{3,20}$' or v_scr is null
       or length(v_scr) <> length(v_ans) or v_scr = v_ans
       or (select array_agg(c order by c) from regexp_split_to_table(v_scr, '') c) is distinct from (select array_agg(c order by c) from regexp_split_to_table(v_ans, '') c) then
      v_res := v_res || jsonb_build_object('id', v_id, 'result', 'invalid'); continue;
    end if;
    select answer, scrambled, hint into v_old from public.anagrams where id = v_id;
    if not found then
      if exists (select 1 from public.anagrams where answer = v_ans) then
        v_res := v_res || jsonb_build_object('id', v_id, 'result', 'invalid', 'detail', 'same answer already exists');
      else
        insert into public.anagrams (id, answer, scrambled, hint, status, source_path) values (v_id, v_ans, v_scr, coalesce(it->>'hint', ''), 'draft', 'content/anagrams.json');
        perform public._audit('import_anagram', v_id, null);
        v_res := v_res || jsonb_build_object('id', v_id, 'result', 'added_as_draft');
      end if;
    elsif v_old.answer = v_ans and v_old.scrambled = v_scr and v_old.hint = coalesce(it->>'hint', '') then
      v_res := v_res || jsonb_build_object('id', v_id, 'result', 'unchanged');
    else
      v_res := v_res || jsonb_build_object('id', v_id, 'result', 'changed_not_applied');
    end if;
  end loop;
  return v_res;
end;
$$;

revoke all on function public.select_daily_anagram(date) from public, anon, authenticated;
grant execute on function public.select_daily_anagram(date) to service_role;
do $$
declare f text;
begin
  foreach f in array array['get_todays_anagram()', 'check_todays_anagram(text)', 'reveal_todays_anagram()'] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
  foreach f in array array['admin_list_anagrams()', 'admin_set_anagram_status(text,text)', 'admin_import_anagrams(jsonb)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

commit;
