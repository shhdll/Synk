-- Visitor analytics for synk.cc.
--
-- The pages send a small beacon to /api/collect (a Vercel function in
-- landing/api). That function adds the country and city from Vercel's
-- headers, reads the browser from the user agent, drops bots, and calls
-- public.site_collect with the service role key. Raw IP addresses are never
-- stored.
--
-- Every page view is one row in private.site_views. The id is made by the
-- page, so when the visitor leaves, the same page can report how long they
-- stayed and how far they scrolled. Clicks we care about (downloads, links
-- out, email) go to private.site_events.
--
-- The admin dashboard reads them through admin_site_stats, admin_site_visits
-- and admin_site_visit.

begin;

create schema if not exists private;

-- ---- Tables ---------------------------------------------------------------------

create table if not exists private.site_views (
  id uuid primary key,
  created_at timestamptz not null default now(),
  visitor_id uuid not null,
  session_id uuid not null,
  is_new_visitor boolean not null default false,
  path text not null,
  title text,
  referrer_host text,
  referrer_path text,
  utm_source text,
  utm_medium text,
  utm_campaign text,
  country text,
  region text,
  city text,
  browser text,
  os text,
  device text,
  language text,
  timezone text,
  screen text,
  duration_ms integer,
  scroll_pct smallint
);

create index if not exists site_views_created_at_idx on private.site_views (created_at);
create index if not exists site_views_session_idx on private.site_views (session_id, created_at);
create index if not exists site_views_visitor_idx on private.site_views (visitor_id);

create table if not exists private.site_events (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  view_id uuid,
  visitor_id uuid not null,
  session_id uuid not null,
  name text not null,
  target text,
  path text
);

create index if not exists site_events_created_at_idx on private.site_events (created_at);
create index if not exists site_events_session_idx on private.site_events (session_id);

revoke all on private.site_views, private.site_events from public, anon, authenticated;

-- ---- Collect (service role only) -----------------------------------------------

create or replace function private.site_text(value text, max_len integer)
returns text
language sql
immutable
set search_path = ''
as $$
  select nullif(left(btrim(value), max_len), '');
$$;

revoke all on function private.site_text(text, integer) from public, anon, authenticated;

create or replace function public.site_collect(p jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  kind text := p->>'kind';
begin
  if kind = 'view' then
    insert into private.site_views (
      id, visitor_id, session_id, is_new_visitor, path, title,
      referrer_host, referrer_path, utm_source, utm_medium, utm_campaign,
      country, region, city, browser, os, device, language, timezone, screen
    ) values (
      (p->>'id')::uuid,
      (p->>'visitor')::uuid,
      (p->>'session')::uuid,
      coalesce((p->>'new_visitor')::boolean, false),
      coalesce(private.site_text(p->>'path', 300), '/'),
      private.site_text(p->>'title', 200),
      lower(private.site_text(p->>'referrer_host', 200)),
      private.site_text(p->>'referrer_path', 300),
      lower(private.site_text(p->>'utm_source', 100)),
      lower(private.site_text(p->>'utm_medium', 100)),
      private.site_text(p->>'utm_campaign', 100),
      upper(private.site_text(p->>'country', 2)),
      private.site_text(p->>'region', 100),
      private.site_text(p->>'city', 100),
      private.site_text(p->>'browser', 40),
      private.site_text(p->>'os', 40),
      private.site_text(p->>'device', 20),
      private.site_text(p->>'language', 20),
      private.site_text(p->>'timezone', 60),
      private.site_text(p->>'screen', 20)
    )
    on conflict (id) do nothing;

  elsif kind = 'leave' then
    -- Sent every time the tab is hidden, with the running total, so keep the
    -- biggest numbers.
    update private.site_views
    set duration_ms = greatest(coalesce(duration_ms, 0),
          least(greatest((p->>'duration_ms')::bigint, 0), 6 * 3600 * 1000)::integer),
        scroll_pct = greatest(coalesce(scroll_pct, 0),
          least(greatest((p->>'scroll_pct')::integer, 0), 100))
    where id = (p->>'id')::uuid
      and visitor_id = (p->>'visitor')::uuid
      and created_at > now() - interval '1 day';

  elsif kind = 'event' then
    insert into private.site_events (view_id, visitor_id, session_id, name, target, path)
    values (
      (p->>'id')::uuid,
      (p->>'visitor')::uuid,
      (p->>'session')::uuid,
      coalesce(private.site_text(p->>'name', 60), 'click'),
      private.site_text(p->>'target', 300),
      private.site_text(p->>'path', 300)
    );
  end if;
end;
$$;

revoke all on function public.site_collect(jsonb) from public, anon, authenticated;
grant execute on function public.site_collect(jsonb) to service_role;

-- ---- Admin: numbers --------------------------------------------------------------

create or replace function public.admin_site_stats(p_days integer default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  today date := (now() at time zone 'Asia/Riyadh')::date;
  first_day date;
  first_ts timestamptz;
  days integer;
  weekly boolean;
  result jsonb;
begin
  perform private.require_admin();

  if p_days is null then
    select (min(created_at) at time zone 'Asia/Riyadh')::date into first_day from private.site_views;
    first_day := coalesce(first_day, today);
  else
    first_day := today - (least(greatest(p_days, 1), 366) - 1);
  end if;
  days := today - first_day + 1;
  weekly := days > 120;
  first_ts := first_day::timestamp at time zone 'Asia/Riyadh';

  with v as (
    select *, (created_at at time zone 'Asia/Riyadh')::date as day
    from private.site_views where created_at >= first_ts
  ),
  s as (
    select session_id,
      count(*) as views,
      sum(coalesce(duration_ms, 0)) as duration_ms
    from v
    group by session_id
  ),
  -- The first page of each visit: where people came from and landed.
  f as (
    select distinct on (session_id) * from v order by session_id, created_at
  ),
  e as (
    select *, (created_at at time zone 'Asia/Riyadh')::date as day
    from private.site_events where created_at >= first_ts
  ),
  b as (
    select x::date as day,
      (x + case when weekly then interval '7 days' else interval '1 day' end)::date as next_day
    from generate_series(first_day::timestamp, today::timestamp,
      case when weekly then interval '7 days' else interval '1 day' end) x
  )
  select jsonb_build_object(
    'days', case when p_days is null then null else days end,
    'bucket', case when weekly then 'week' else 'day' end,
    'live', (select count(distinct visitor_id) from private.site_views
      where created_at > now() - interval '5 minutes'),
    'today', (select count(distinct visitor_id) from private.site_views
      where created_at >= today::timestamp at time zone 'Asia/Riyadh'),
    'visitors', (select count(distinct visitor_id) from v),
    'new_visitors', (select count(distinct visitor_id) from v where is_new_visitor),
    'visits', (select count(*) from s),
    'pageviews', (select count(*) from v),
    'bounce_rate', (select case when count(*) = 0 then null
      else round(100.0 * count(*) filter (where views = 1) / count(*)) end from s),
    'avg_visit_ms', (select round(avg(duration_ms)) from s),
    'views_per_visit', (select round(avg(views), 1) from s),
    'downloads', (select count(*) from e where name in ('download_apk', 'download_ipa')),
    'daily', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'day', b.day,
        'visitors', (select count(distinct visitor_id) from v where v.day >= b.day and v.day < b.next_day),
        'pageviews', (select count(*) from v where v.day >= b.day and v.day < b.next_day),
        'downloads', (select count(*) from e
          where e.name in ('download_apk', 'download_ipa') and e.day >= b.day and e.day < b.next_day)
      ) order by b.day), '[]'::jsonb)
      from b
    ),
    'hours', (
      select coalesce(jsonb_agg(jsonb_build_object('hour', g, 'count', n) order by g), '[]'::jsonb)
      from (
        select g, (select count(*) from v
          where extract(hour from v.created_at at time zone 'Asia/Riyadh') = g) as n
        from generate_series(0, 23) g
      ) t
    ),
    'pages', (
      select coalesce(jsonb_agg(jsonb_build_object('label', path, 'count', n, 'visitors', u) order by n desc, path), '[]'::jsonb)
      from (select path, count(*) n, count(distinct visitor_id) u from v group by path order by n desc limit 15) t
    ),
    'entry_pages', (
      select coalesce(jsonb_agg(jsonb_build_object('label', path, 'count', n) order by n desc, path), '[]'::jsonb)
      from (select path, count(*) n from f group by path order by n desc limit 10) t
    ),
    'referrers', (
      select coalesce(jsonb_agg(jsonb_build_object('label', label, 'count', n) order by n desc, label), '[]'::jsonb)
      from (
        select coalesce(referrer_host, 'Direct') as label, count(*) n
        from f group by 1 order by n desc limit 15
      ) t
    ),
    'campaigns', (
      select coalesce(jsonb_agg(jsonb_build_object('label', label, 'count', n) order by n desc, label), '[]'::jsonb)
      from (
        select concat_ws(' / ', utm_source, utm_medium, utm_campaign) as label, count(*) n
        from f where utm_source is not null or utm_campaign is not null
        group by 1 order by n desc limit 15
      ) t
    ),
    'countries', (
      select coalesce(jsonb_agg(jsonb_build_object('label', label, 'count', n) order by n desc, label), '[]'::jsonb)
      from (
        select coalesce(country, '??') as label, count(distinct visitor_id) n
        from v group by 1 order by n desc limit 20
      ) t
    ),
    'cities', (
      select coalesce(jsonb_agg(jsonb_build_object('label', label, 'country', c, 'count', n) order by n desc, label), '[]'::jsonb)
      from (
        select city as label, max(country) c, count(distinct visitor_id) n
        from v where city is not null group by city order by n desc limit 20
      ) t
    ),
    'devices', (
      select coalesce(jsonb_agg(jsonb_build_object('label', label, 'count', n) order by n desc, label), '[]'::jsonb)
      from (select coalesce(device, 'Unknown') label, count(distinct visitor_id) n from v group by 1 order by n desc) t
    ),
    'browsers', (
      select coalesce(jsonb_agg(jsonb_build_object('label', label, 'count', n) order by n desc, label), '[]'::jsonb)
      from (select coalesce(browser, 'Unknown') label, count(distinct visitor_id) n from v group by 1 order by n desc limit 10) t
    ),
    'systems', (
      select coalesce(jsonb_agg(jsonb_build_object('label', label, 'count', n) order by n desc, label), '[]'::jsonb)
      from (select coalesce(os, 'Unknown') label, count(distinct visitor_id) n from v group by 1 order by n desc limit 10) t
    ),
    'languages', (
      select coalesce(jsonb_agg(jsonb_build_object('label', label, 'count', n) order by n desc, label), '[]'::jsonb)
      from (select coalesce(split_part(language, '-', 1), '??') label, count(distinct visitor_id) n from v group by 1 order by n desc limit 10) t
    ),
    'screens', (
      select coalesce(jsonb_agg(jsonb_build_object('label', label, 'count', n) order by n desc, label), '[]'::jsonb)
      from (select screen label, count(distinct visitor_id) n from v where screen is not null group by 1 order by n desc limit 10) t
    ),
    'events', (
      select coalesce(jsonb_agg(jsonb_build_object('label', name, 'count', n, 'visitors', u) order by n desc, name), '[]'::jsonb)
      from (select name, count(*) n, count(distinct visitor_id) u from e group by name order by n desc) t
    ),
    'links', (
      select coalesce(jsonb_agg(jsonb_build_object('label', target, 'count', n) order by n desc, target), '[]'::jsonb)
      from (select target, count(*) n from e where name in ('outbound', 'email') and target is not null
        group by target order by n desc limit 10) t
    )
  )
  into result;

  return result;
end;
$$;

revoke all on function public.admin_site_stats(integer) from public, anon;
grant execute on function public.admin_site_stats(integer) to authenticated;

-- ---- Admin: visit log ------------------------------------------------------------

-- One row per visit (session), newest first.
create or replace function public.admin_site_visits(
  p_limit integer default 50,
  p_offset integer default 0,
  p_filter text default 'all'
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  result jsonb;
begin
  perform private.require_admin();

  with s as (
    select
      session_id,
      min(created_at) as started_at,
      max(created_at) as last_at,
      count(*) as views,
      sum(coalesce(duration_ms, 0)) as duration_ms,
      (array_agg(visitor_id order by created_at))[1] as visitor_id,
      bool_or(is_new_visitor) as is_new_visitor,
      (array_agg(path order by created_at))[1] as entry_path,
      (array_agg(path order by created_at desc))[1] as exit_path,
      (array_agg(referrer_host order by created_at))[1] as referrer_host,
      (array_agg(utm_source order by created_at))[1] as utm_source,
      (array_agg(country order by created_at))[1] as country,
      (array_agg(city order by created_at))[1] as city,
      (array_agg(device order by created_at))[1] as device,
      (array_agg(browser order by created_at))[1] as browser,
      (array_agg(os order by created_at))[1] as os,
      (array_agg(language order by created_at))[1] as language
    from private.site_views
    group by session_id
  ),
  f as (
    select s.*,
      (select coalesce(jsonb_agg(distinct e.name), '[]'::jsonb)
        from private.site_events e where e.session_id = s.session_id) as events
    from s
  ),
  picked as (
    select * from f
    where coalesce(p_filter, 'all') = 'all'
      or (p_filter = 'new' and is_new_visitor)
      or (p_filter = 'returning' and not is_new_visitor)
      or (p_filter = 'downloads' and (events ? 'download_apk' or events ? 'download_ipa'))
  )
  select jsonb_build_object(
    'total', (select count(*) from picked),
    'rows', coalesce((
      select jsonb_agg(to_jsonb(r) order by r.started_at desc)
      from (
        select * from picked
        order by started_at desc
        limit private.clamp_limit(p_limit) offset greatest(coalesce(p_offset, 0), 0)
      ) r
    ), '[]'::jsonb)
  )
  into result;

  return result;
end;
$$;

revoke all on function public.admin_site_visits(integer, integer, text) from public, anon;
grant execute on function public.admin_site_visits(integer, integer, text) to authenticated;

-- Every page and click in one visit, plus how often this visitor has come.
create or replace function public.admin_site_visit(p_session_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  visitor uuid;
begin
  perform private.require_admin();

  select visitor_id into visitor from private.site_views
  where session_id = p_session_id order by created_at limit 1;
  if visitor is null then
    raise exception 'Visit not found.' using errcode = 'P0002';
  end if;

  return jsonb_build_object(
    'visitor_id', visitor,
    'visitor_visits', (select count(distinct session_id) from private.site_views where visitor_id = visitor),
    'visitor_first_seen', (select min(created_at) from private.site_views where visitor_id = visitor),
    'views', (
      select coalesce(jsonb_agg(to_jsonb(v) - 'visitor_id' - 'session_id' order by v.created_at), '[]'::jsonb)
      from private.site_views v where v.session_id = p_session_id
    ),
    'events', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'created_at', e.created_at, 'name', e.name, 'target', e.target, 'path', e.path
      ) order by e.created_at), '[]'::jsonb)
      from private.site_events e where e.session_id = p_session_id
    )
  );
end;
$$;

revoke all on function public.admin_site_visit(uuid) from public, anon;
grant execute on function public.admin_site_visit(uuid) to authenticated;

commit;
