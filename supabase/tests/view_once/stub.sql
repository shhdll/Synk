-- Stand-ins for what Supabase and earlier migrations provide, so the
-- view-once cleanup migration can be tested on a plain local Postgres.
-- Not a copy of the real schema: only the parts these tests touch.

create schema auth;
create function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$$;
grant usage on schema auth to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;
grant usage on schema public to anon, authenticated, service_role;
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;

create schema private;
grant usage on schema private to authenticated, service_role;

-- Supabase Vault.
create schema vault;
create table vault.decrypted_secrets (name text primary key, decrypted_secret text);
insert into vault.decrypted_secrets values
  ('waitlist_promotion_function_url', 'https://example.supabase.co/functions/v1/notify-waitlist-promotion'),
  ('waitlist_promotion_webhook_secret', 'test-secret');

-- pg_net: records the requests instead of sending them.
create schema net;
create table net.calls (
  id bigserial primary key,
  url text,
  headers jsonb,
  body jsonb
);
create function net.http_post(
  url text,
  body jsonb default '{}'::jsonb,
  params jsonb default '{}'::jsonb,
  headers jsonb default '{}'::jsonb,
  timeout_milliseconds integer default 5000
) returns bigint language sql as $$
  insert into net.calls (url, headers, body) values (url, headers, body) returning id
$$;

-- pg_cron.
create schema cron;
create table cron.job (jobid bigserial primary key, jobname text unique, schedule text, command text);
create function cron.schedule(job_name text, schedule text, command text)
returns bigint language sql as $$
  insert into cron.job (jobname, schedule, command) values (job_name, schedule, command)
  on conflict (jobname) do update set schedule = excluded.schedule, command = excluded.command
  returning jobid
$$;
create function cron.unschedule(job_name text) returns boolean language sql as $$
  delete from cron.job where jobname = job_name returning true
$$;

-- ---- Chats (20261029120000_chats.sql and later, trimmed) -----------------------------

create table public.users (id uuid primary key);

create table public.chats (id uuid primary key default gen_random_uuid());

create table public.chat_members (
  chat_id uuid not null references public.chats (id) on delete cascade,
  user_id uuid not null references public.users (id) on delete cascade,
  joined_at timestamptz not null default now(),
  cleared_at timestamptz,
  primary key (chat_id, user_id)
);

create table public.chat_messages (
  id uuid primary key default gen_random_uuid(),
  chat_id uuid not null references public.chats (id) on delete cascade,
  sender_id uuid references public.users (id) on delete set null,
  kind text not null default 'text',
  image_path text,
  audio_path text,
  created_at timestamptz not null default now(),
  deleted_at timestamptz,
  -- 20261113100000_view_once.sql and 20261114100000_view_once_captions.sql.
  view_once boolean not null default false,
  view_once_caption bytea
);

create table public.chat_view_once_opens (
  message_id uuid not null references public.chat_messages (id) on delete cascade,
  chat_id uuid not null references public.chats (id) on delete cascade,
  user_id uuid not null references public.users (id) on delete cascade,
  opened_at timestamptz not null default now(),
  primary key (message_id, user_id)
);

create table public.chat_voice_plays (
  message_id uuid not null references public.chat_messages (id) on delete cascade,
  chat_id uuid not null references public.chats (id) on delete cascade,
  user_id uuid not null references public.users (id) on delete cascade,
  primary key (message_id, user_id)
);

create function public.require_signed_in() returns uuid language plpgsql stable as $$
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  return auth.uid();
end;
$$;

create function public.is_chat_member(target_chat_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.chat_members
    where chat_id = target_chat_id and user_id = auth.uid());
$$;

create function public.can_read_chat_message(target_chat_id uuid, sent_at timestamptz)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.chat_members
    where chat_id = target_chat_id and user_id = auth.uid()
      and (cleared_at is null or sent_at > cleared_at));
$$;

create function public.encrypt_chat_body(body text) returns bytea
language sql immutable as $$ select convert_to(body, 'UTF8') $$;
create function public.decrypt_chat_body(body bytea) returns text
language sql immutable as $$ select convert_from(body, 'UTF8') $$;
