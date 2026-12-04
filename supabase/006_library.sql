-- =====================================================================
-- 006_library.sql   (Phase 5)
-- One call returns the topic library: every public topic that has at least one PUBLISHED crossword,
-- with those crosswords listed under it. The database (not a static file) decides what is live, so
-- publishing/unpublishing in the admin dashboard takes effect immediately. SAFE TO RE-RUN.
-- =====================================================================
begin;

create or replace function public.get_library() returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(jsonb_agg(x.t order by x.t->>'name'), '[]'::jsonb)
  from (
    select jsonb_build_object(
             'slug', tp.slug, 'name', tp.name, 'description', tp.description,
             'crosswords', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'title', c.title) order by c.id), '[]'::jsonb)
                              from public.crossword_topics ct
                              join public.crosswords c on c.id = ct.crossword_id
                             where ct.topic_slug = tp.slug and c.status = 'published')
           ) as t
      from public.topics tp
     where tp.visibility = 'public'
       and exists (select 1 from public.crossword_topics ct join public.crosswords c on c.id = ct.crossword_id
                    where ct.topic_slug = tp.slug and c.status = 'published')
  ) x;
$$;

revoke all on function public.get_library() from public;
grant execute on function public.get_library() to anon, authenticated;

commit;
