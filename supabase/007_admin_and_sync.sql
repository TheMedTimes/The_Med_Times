-- =====================================================================
-- 007_admin_and_sync.sql   (Phase 6)
-- Admin role, audit log, and the controlled publish/import workflow used by admin.html.
--
-- WORKFLOW (one predictable path):
--   1. You add/edit crossword files in GitHub (content/crosswords/*.json) and merge to main.
--   2. GitHub validates them and rebuilds content/manifest.json; GitHub Pages deploys.
--   3. In admin.html you press "Check for new content". New files are imported as DRAFTS.
--   4. You review and press Publish. Only then do they enter the topic library and the daily pool.
--   Sync never overwrites a live puzzle, never changes a status, and never touches a puzzle that has
--   already been used as a Daily Crossword.
-- BOOTSTRAP: make yourself an admin (replace the email):
--   insert into public.user_roles (user_id, role) select id, 'admin' from auth.users where email = 'you@example.com';
-- SAFE TO RE-RUN.
-- =====================================================================
begin;

create table if not exists public.user_roles (
  user_id    uuid primary key references auth.users (id) on delete cascade,
  role       text not null check (role in ('admin')),
  created_at timestamptz not null default now()
);
alter table public.user_roles enable row level security;
revoke all on public.user_roles from anon, authenticated;
grant select on public.user_roles to authenticated;
drop policy if exists "Users can read their own role" on public.user_roles;
create policy "Users can read their own role" on public.user_roles for select to authenticated using (user_id = auth.uid());

create table if not exists public.admin_audit_log (
  id       bigserial primary key,
  at       timestamptz not null default now(),
  admin_id uuid,
  action   text not null,
  target   text,
  details  jsonb
);
alter table public.admin_audit_log enable row level security;
revoke all on public.admin_audit_log from anon, authenticated;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from public.user_roles where user_id = auth.uid() and role = 'admin');
$$;

create or replace function public._require_admin() returns void
language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'forbidden' using errcode = '42501';
  end if;
end;
$$;

create or replace function public._audit(p_action text, p_target text, p_details jsonb default null) returns void
language sql security definer set search_path = public, pg_temp as $$
  insert into public.admin_audit_log (admin_id, action, target, details) values (auth.uid(), p_action, p_target, p_details);
$$;

-- ---------- reading ----------
create or replace function public.admin_list_crosswords() returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  perform public._require_admin();
  return (select coalesce(jsonb_agg(jsonb_build_object(
      'id', c.id, 'title', c.title, 'status', c.status, 'size', c.size, 'legacy_dates', c.legacy_dates,
      'content_hash', c.content_hash,
      'topics', (select coalesce(jsonb_agg(ct.topic_slug order by ct.topic_slug), '[]'::jsonb) from public.crossword_topics ct where ct.crossword_id = c.id),
      'times_used', (select count(*) from public.daily_selections ds where ds.crossword_id = c.id),
      'last_used', (select max(selection_date) from public.daily_selections ds where ds.crossword_id = c.id),
      'has_solution', exists (select 1 from public.crossword_solutions s where s.crossword_id = c.id)
    ) order by c.id), '[]'::jsonb) from public.crosswords c);
end;
$$;

create or replace function public.admin_list_topics() returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  perform public._require_admin();
  return (select coalesce(jsonb_agg(jsonb_build_object('slug', slug, 'name', name, 'description', description, 'visibility', visibility,
          'crossword_count', (select count(*) from public.crossword_topics ct where ct.topic_slug = t.slug)) order by name), '[]'::jsonb) from public.topics t);
end;
$$;

create or replace function public.admin_daily_history(p_limit integer default 60) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  perform public._require_admin();
  return (select coalesce(jsonb_agg(r order by r->>'date' desc), '[]'::jsonb) from (
    select jsonb_build_object('date', ds.selection_date, 'crossword_id', ds.crossword_id, 'title', c.title,
                              'cycle', ds.cycle_number, 'source', ds.source) as r
      from public.daily_selections ds join public.crosswords c on c.id = ds.crossword_id
     order by ds.selection_date desc limit greatest(1, least(p_limit, 500))) q);
end;
$$;

create or replace function public.admin_get_audit_log(p_limit integer default 100) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  perform public._require_admin();
  return (select coalesce(jsonb_agg(r order by (r->>'id')::bigint desc), '[]'::jsonb) from (
    select jsonb_build_object('id', a.id, 'at', a.at, 'admin', coalesce(u.email, a.admin_id::text), 'action', a.action, 'target', a.target, 'details', a.details) as r
      from public.admin_audit_log a left join auth.users u on u.id = a.admin_id
     order by a.id desc limit greatest(1, least(p_limit, 500))) q);
end;
$$;

-- ---------- changing things ----------
create or replace function public.admin_set_crossword_status(p_id text, p_status text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_old text;
begin
  perform public._require_admin();
  if p_status not in ('draft', 'published', 'unpublished', 'archived') then raise exception 'bad_status'; end if;
  select status into v_old from public.crosswords where id = p_id for update;
  if not found then raise exception 'not_found'; end if;
  if p_status = 'published' then
    if not exists (select 1 from public.crossword_solutions where crossword_id = p_id) then raise exception 'cannot_publish: no answer key loaded'; end if;
    if not exists (select 1 from public.crossword_topics where crossword_id = p_id) then raise exception 'cannot_publish: assign at least one topic first'; end if;
  end if;
  update public.crosswords set status = p_status, updated_at = now() where id = p_id;
  perform public._audit('set_crossword_status', p_id, jsonb_build_object('from', v_old, 'to', p_status));
  return jsonb_build_object('id', p_id, 'status', p_status);
end;
$$;

create or replace function public.admin_set_crossword_topics(p_id text, p_slugs text[]) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_slug text;
begin
  perform public._require_admin();
  if not exists (select 1 from public.crosswords where id = p_id) then raise exception 'not_found'; end if;
  foreach v_slug in array coalesce(p_slugs, '{}') loop
    if not exists (select 1 from public.topics where slug = v_slug) then raise exception 'unknown_topic: %', v_slug; end if;
  end loop;
  if (select status from public.crosswords where id = p_id) = 'published' and coalesce(array_length(p_slugs, 1), 0) = 0 then
    raise exception 'a published crossword needs at least one topic';
  end if;
  delete from public.crossword_topics where crossword_id = p_id;
  insert into public.crossword_topics (crossword_id, topic_slug) select p_id, unnest(coalesce(p_slugs, '{}')) on conflict do nothing;
  perform public._audit('set_crossword_topics', p_id, to_jsonb(p_slugs));
end;
$$;

create or replace function public.admin_upsert_topic(p_slug text, p_name text, p_description text default '', p_visibility text default 'public') returns void
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform public._require_admin();
  if p_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$' then raise exception 'bad_slug'; end if;
  if p_visibility not in ('public', 'hidden') then raise exception 'bad_visibility'; end if;
  if btrim(coalesce(p_name, '')) = '' then raise exception 'name_required'; end if;
  insert into public.topics (slug, name, description, visibility) values (p_slug, btrim(p_name), coalesce(p_description, ''), p_visibility)
  on conflict (slug) do update set name = excluded.name, description = excluded.description, visibility = excluded.visibility;
  perform public._audit('upsert_topic', p_slug, jsonb_build_object('name', p_name, 'visibility', p_visibility));
end;
$$;

-- Topics from content/topics.json: adds NEW topics only; reports (never applies) name differences.
create or replace function public.admin_import_topics(p_topics jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare t jsonb; v_res jsonb := '[]'::jsonb; v_name text; v_slug text;
begin
  perform public._require_admin();
  for t in select * from jsonb_array_elements(p_topics) loop
    v_slug := t->>'slug';
    if v_slug is null or v_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$' or btrim(coalesce(t->>'name', '')) = '' then
      v_res := v_res || jsonb_build_object('slug', v_slug, 'result', 'invalid'); continue;
    end if;
    select name into v_name from public.topics where slug = v_slug;
    if not found then
      insert into public.topics (slug, name, description, visibility)
      values (v_slug, btrim(t->>'name'), coalesce(t->>'description', ''), coalesce(nullif(t->>'visibility', ''), 'public'));
      v_res := v_res || jsonb_build_object('slug', v_slug, 'result', 'added');
    elsif v_name <> btrim(t->>'name') then
      v_res := v_res || jsonb_build_object('slug', v_slug, 'result', 'name_differs', 'detail', v_name);
    else
      v_res := v_res || jsonb_build_object('slug', v_slug, 'result', 'unchanged');
    end if;
  end loop;
  perform public._audit('import_topics', null, v_res);
  return v_res;
end;
$$;

-- Items: [{id, title, size, topics:[slug], solution:[row strings], content_hash}]
create or replace function public.admin_import_crosswords(p_items jsonb, p_allow_update boolean default false) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  it jsonb; v_id text; v_size int; v_rows text[]; v_row text; v_slugs text[]; v_slug text; v_hash text; v_old_hash text;
  v_letters int; v_res jsonb := '[]'::jsonb; v_err text;
begin
  perform public._require_admin();
  for it in select * from jsonb_array_elements(p_items) loop
    v_id := it->>'id'; v_err := null;
    begin
      v_size := (it->>'size')::int; v_hash := it->>'content_hash';
      v_rows := array(select jsonb_array_elements_text(it->'solution'));
      v_slugs := array(select jsonb_array_elements_text(it->'topics'));
      if v_id is null or v_id !~ '^cw-[0-9]{4,}$' then v_err := 'invalid id';
      elsif btrim(coalesce(it->>'title', '')) = '' then v_err := 'title is required';
      elsif v_size is null or v_size not between 5 and 30 then v_err := 'invalid size';
      elsif coalesce(array_length(v_rows, 1), 0) <> v_size then v_err := 'solution must have one row per size';
      elsif coalesce(v_hash, '') = '' then v_err := 'content_hash missing';
      elsif coalesce(array_length(v_slugs, 1), 0) = 0 then v_err := 'at least one topic is required';
      end if;
      if v_err is null then
        foreach v_row in array v_rows loop
          if length(v_row) <> v_size or v_row !~ '^[A-Z#]+$' then v_err := 'solution rows must be size characters of A-Z or #'; exit; end if;
        end loop;
      end if;
      if v_err is null then
        foreach v_slug in array v_slugs loop
          if not exists (select 1 from public.topics where slug = v_slug) then v_err := 'unknown topic ' || v_slug; exit; end if;
        end loop;
      end if;
    exception when others then v_err := 'malformed item';
    end;
    if v_err is not null then v_res := v_res || jsonb_build_object('id', v_id, 'result', 'invalid', 'detail', v_err); continue; end if;

    v_letters := (select count(*) from regexp_split_to_table(array_to_string(v_rows, ''), '') ch where ch <> '#');
    select content_hash into v_old_hash from public.crosswords where id = v_id;
    if not found then
      insert into public.crosswords (id, title, status, size, content_hash, source_path)
      values (v_id, btrim(it->>'title'), 'draft', v_size, v_hash, 'content/crosswords/' || v_id || '.json');
      insert into public.crossword_solutions (crossword_id, solution, letter_count) values (v_id, v_rows, v_letters);
      insert into public.crossword_topics (crossword_id, topic_slug) select v_id, unnest(v_slugs) on conflict do nothing;
      perform public._audit('import_crossword', v_id, jsonb_build_object('result', 'added_as_draft'));
      v_res := v_res || jsonb_build_object('id', v_id, 'result', 'added_as_draft');
    elsif v_old_hash = v_hash then
      v_res := v_res || jsonb_build_object('id', v_id, 'result', 'unchanged');
    elsif exists (select 1 from public.daily_selections where crossword_id = v_id) then
      v_res := v_res || jsonb_build_object('id', v_id, 'result', 'blocked_already_used_daily',
                'detail', 'This puzzle has been a Daily Crossword, so its content is frozen. Add the changed version as a new id.');
    elsif p_allow_update then
      update public.crosswords set title = btrim(it->>'title'), size = v_size, content_hash = v_hash, updated_at = now() where id = v_id;
      insert into public.crossword_solutions (crossword_id, solution, letter_count) values (v_id, v_rows, v_letters)
        on conflict (crossword_id) do update set solution = excluded.solution, letter_count = excluded.letter_count, updated_at = now();
      perform public._audit('update_crossword_content', v_id, jsonb_build_object('old_hash', v_old_hash, 'new_hash', v_hash));
      v_res := v_res || jsonb_build_object('id', v_id, 'result', 'updated');
    else
      v_res := v_res || jsonb_build_object('id', v_id, 'result', 'changed_needs_approval');
    end if;
  end loop;
  return v_res;
end;
$$;

revoke all on function public.is_admin() from public;
grant execute on function public.is_admin() to anon, authenticated;
revoke all on function public._require_admin(), public._audit(text, text, jsonb) from public, anon, authenticated;
do $$
declare f text;
begin
  foreach f in array array[
    'admin_list_crosswords()', 'admin_list_topics()', 'admin_daily_history(integer)', 'admin_get_audit_log(integer)',
    'admin_set_crossword_status(text,text)', 'admin_set_crossword_topics(text,text[])',
    'admin_upsert_topic(text,text,text,text)', 'admin_import_topics(jsonb)', 'admin_import_crosswords(jsonb,boolean)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

commit;
