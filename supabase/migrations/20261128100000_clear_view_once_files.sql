-- Deletes view-once photos and voice messages from storage, so they're
-- really gone and not just locked, like WhatsApp.
--
-- Closing a view-once message (the photo viewer, or leaving the chat for a
-- voice message) calls close_chat_view_once: from then on you can't fetch
-- the file at all, and once everyone it was sent to has closed it, it's
-- deleted straight away.
--
-- A cron job catches the rest. A view-once message's file and caption are
-- cleared when:
--   * everyone it was sent to has opened it, and each has closed it or
--     opened it more than five minutes ago (the app was killed before it
--     could say it closed),
--   * it's 14 days old, opened or not, or
--   * it was deleted.
-- Files of view-once messages removed with their chat or their sender's
-- account are queued when the row goes, and cleared the same way.
--
-- Storage files can't be deleted from SQL, so the clear-view-once Edge
-- Function does it, asked on close and every 15 minutes. The function
-- uses the same Vault secrets as the push function (its URL is the push
-- function's with the name swapped), so there's nothing new to set up
-- beyond deploying it.
--
-- The message row stays, with view_once_cleared_at set: the chat still
-- shows "Photo" or "Voice message" and who opened it. Opening one that was
-- cleared before you opened it gives 'expired'.
--
-- Runs after 20261114100000_view_once_captions.sql. Safe to run again.

begin;

alter table public.chat_messages
  add column if not exists view_once_cleared_at timestamptz;

create index if not exists chat_messages_view_once_uncleared_idx
  on public.chat_messages (created_at)
  where view_once and view_once_cleared_at is null;

-- When you closed it. Null while it's open.
alter table public.chat_view_once_opens
  add column if not exists closed_at timestamptz;

-- ---- Files ------------------------------------------------------------------------

-- Same as 20261113100000_view_once.sql, but only until you close it.
create or replace function public.can_read_chat_file(file_name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select not exists (
    select 1 from public.chat_messages m
    where m.view_once
      and (m.image_path = file_name or m.audio_path = file_name)
      and not exists (
        select 1 from public.chat_view_once_opens o
        where o.message_id = m.id
          and o.user_id = auth.uid()
          and o.closed_at is null
          and o.opened_at > now() - interval '5 minutes'
      )
  );
$$;

-- ---- Files whose message is gone ----------------------------------------------------

create schema if not exists private;

create table if not exists private.view_once_file_queue (
  path text primary key,
  bucket text not null check (bucket in ('chat-photos', 'chat-voice')),
  queued_at timestamptz not null default now()
);

revoke all on private.view_once_file_queue from public, anon, authenticated;

create or replace function private.queue_view_once_files()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.view_once and old.view_once_cleared_at is null then
    if coalesce(old.image_path, '') <> '' then
      insert into private.view_once_file_queue (path, bucket)
      values (old.image_path, 'chat-photos')
      on conflict (path) do nothing;
    end if;
    if coalesce(old.audio_path, '') <> '' then
      insert into private.view_once_file_queue (path, bucket)
      values (old.audio_path, 'chat-voice')
      on conflict (path) do nothing;
    end if;
  end if;
  return old;
end;
$$;

revoke all on function private.queue_view_once_files() from public, anon, authenticated;

drop trigger if exists queue_view_once_files on public.chat_messages;
create trigger queue_view_once_files
before delete on public.chat_messages
for each row
when (old.view_once)
execute function private.queue_view_once_files();

-- ---- What to clear ------------------------------------------------------------------

-- Up to [max_rows] view-once messages to clear, and queued files.
-- {"messages": [{id, image_path, audio_path}], "files": [{path, bucket}]}
create or replace function public.view_once_files_to_clear(max_rows integer default 100)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'messages', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', m.id,
        'image_path', m.image_path,
        'audio_path', m.audio_path
      ))
      from (
        select m.id, m.image_path, m.audio_path
        from public.chat_messages m
        where m.view_once
          and m.view_once_cleared_at is null
          and (
            m.deleted_at is not null
            or m.created_at < now() - interval '14 days'
            or (
              -- Everyone it was sent to has opened it...
              not exists (
                select 1 from public.chat_members cm
                where cm.chat_id = m.chat_id
                  and cm.user_id is distinct from m.sender_id
                  and cm.joined_at <= m.created_at
                  and (cm.cleared_at is null or m.created_at > cm.cleared_at)
                  and not exists (
                    select 1 from public.chat_view_once_opens o
                    where o.message_id = m.id and o.user_id = cm.user_id
                  )
              )
              -- ...and none still has it open.
              and not exists (
                select 1 from public.chat_view_once_opens o
                where o.message_id = m.id
                  and o.closed_at is null
                  and o.opened_at > now() - interval '5 minutes'
              )
            )
          )
        order by m.created_at
        limit max_rows
      ) m
    ), '[]'::jsonb),
    'files', coalesce((
      select jsonb_agg(jsonb_build_object('path', q.path, 'bucket', q.bucket))
      from (
        select q.path, q.bucket
        from private.view_once_file_queue q
        order by q.queued_at
        limit max_rows
      ) q
    ), '[]'::jsonb)
  );
$$;

revoke all on function public.view_once_files_to_clear(integer) from public, anon, authenticated;
grant execute on function public.view_once_files_to_clear(integer) to service_role;

-- Called once the files are deleted from storage.
create or replace function public.mark_view_once_cleared(
  message_ids uuid[] default '{}',
  file_paths text[] default '{}'
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.chat_messages
  set view_once_cleared_at = now(),
      view_once_caption = null
  where id = any(message_ids)
    and view_once
    and view_once_cleared_at is null;

  delete from private.view_once_file_queue
  where path = any(file_paths);
end;
$$;

revoke all on function public.mark_view_once_cleared(uuid[], text[]) from public, anon, authenticated;
grant execute on function public.mark_view_once_cleared(uuid[], text[]) to service_role;

-- ---- Opening ------------------------------------------------------------------------

-- Same as 20261114100000_view_once_captions.sql, plus 'expired' when it
-- was cleared before you opened it, and 'already_opened' once you've
-- closed it.
create or replace function public.open_chat_view_once(target_message_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := public.require_signed_in();
  msg public.chat_messages;
  opened timestamptz;
  closed timestamptz;
begin
  select * into msg
  from public.chat_messages
  where id = target_message_id and view_once and deleted_at is null;

  if not found
     or not public.is_chat_member(msg.chat_id)
     or not public.can_read_chat_message(msg.chat_id, msg.created_at)
     or msg.sender_id is not distinct from me then
    return jsonb_build_object('result', 'not_found');
  end if;

  select o.opened_at, o.closed_at into opened, closed
  from public.chat_view_once_opens o
  where o.message_id = msg.id and o.user_id = me;

  if closed is not null then
    return jsonb_build_object('result', 'already_opened');
  end if;

  if msg.view_once_cleared_at is not null then
    return jsonb_build_object(
      'result', case when opened is null then 'expired' else 'already_opened' end
    );
  end if;

  if opened is null then
    insert into public.chat_view_once_opens (message_id, chat_id, user_id)
    values (msg.id, msg.chat_id, me);
    if msg.kind = 'voice' then
      insert into public.chat_voice_plays (message_id, chat_id, user_id)
      values (msg.id, msg.chat_id, me)
      on conflict (message_id, user_id) do nothing;
    end if;
  elsif opened <= now() - interval '5 minutes' then
    return jsonb_build_object('result', 'already_opened');
  end if;

  return jsonb_build_object(
    'result', 'opened',
    'caption', coalesce(public.decrypt_chat_body(msg.view_once_caption), '')
  );
end;
$$;

-- ---- Closing ------------------------------------------------------------------------

-- You've closed a view-once message you opened: no more fetching it, and
-- if everyone it was sent to has now closed it, delete it now.
create or replace function public.close_chat_view_once(target_message_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := public.require_signed_in();
  msg public.chat_messages;
begin
  update public.chat_view_once_opens
  set closed_at = now()
  where message_id = target_message_id
    and user_id = me
    and closed_at is null;
  if not found then
    return;
  end if;

  select * into msg
  from public.chat_messages
  where id = target_message_id and view_once and view_once_cleared_at is null;
  if not found then
    return;
  end if;

  if not exists (
    select 1 from public.chat_members cm
    where cm.chat_id = msg.chat_id
      and cm.user_id is distinct from msg.sender_id
      and cm.joined_at <= msg.created_at
      and (cm.cleared_at is null or msg.created_at > cm.cleared_at)
      and not exists (
        select 1 from public.chat_view_once_opens o
        where o.message_id = msg.id
          and o.user_id = cm.user_id
          and o.closed_at is not null
      )
  ) then
    perform public.request_view_once_cleanup();
  end if;
end;
$$;

revoke all on function public.close_chat_view_once(uuid) from public, anon;
grant execute on function public.close_chat_view_once(uuid) to authenticated;

-- ---- Schedule -----------------------------------------------------------------------

create extension if not exists pg_net;
create extension if not exists pg_cron with schema pg_catalog;

-- Asks the clear-view-once function to delete what's due.
create or replace function public.request_view_once_cleanup()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  function_url text;
  webhook_secret text;
begin
  select decrypted_secret into function_url
  from vault.decrypted_secrets
  where name = 'waitlist_promotion_function_url'
  limit 1;

  select decrypted_secret into webhook_secret
  from vault.decrypted_secrets
  where name = 'waitlist_promotion_webhook_secret'
  limit 1;

  if function_url is null or webhook_secret is null then
    raise warning 'View-once cleanup endpoint or webhook secret is not configured.';
    return;
  end if;

  -- .../functions/v1/notify-waitlist-promotion -> .../functions/v1/clear-view-once
  function_url := regexp_replace(function_url, '[^/]+/?$', 'clear-view-once');

  perform net.http_post(
    url := function_url,
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-waitlist-push-secret', webhook_secret
    ),
    body := '{}'::jsonb,
    timeout_milliseconds := 60000
  );
end;
$$;

revoke all on function public.request_view_once_cleanup() from public, anon, authenticated;

do $$
begin
  if exists (select 1 from cron.job where jobname = 'clear-view-once-files') then
    perform cron.unschedule('clear-view-once-files');
  end if;
end;
$$;

select cron.schedule(
  'clear-view-once-files',
  '*/15 * * * *',
  $cron$select public.request_view_once_cleanup();$cron$
);

commit;
