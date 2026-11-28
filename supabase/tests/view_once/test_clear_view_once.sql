-- View-once cleanup (20261128100000_clear_view_once_files.sql).
-- Each block raises an error if something's wrong, or notices "ok: ...".

create schema t;

-- Signs in as [who] for what follows.
create function t.as_user(who uuid) returns void language sql as $$
  select set_config('request.jwt.claim.sub', who::text, false);
$$;

-- Ids of the messages the cleanup would clear now.
create function t.due() returns uuid[] language sql as $$
  select coalesce(array_agg((m ->> 'id')::uuid), '{}')
  from jsonb_array_elements(public.view_once_files_to_clear(100) -> 'messages') m;
$$;

create function t.due_files() returns text[] language sql as $$
  select coalesce(array_agg(f ->> 'path'), '{}')
  from jsonb_array_elements(public.view_once_files_to_clear(100) -> 'files') f;
$$;

create function t.result(r jsonb) returns text language sql as $$ select r ->> 'result' $$;

-- Cleanup requests sent to the Edge Function.
create function t.calls() returns bigint language sql as $$ select count(*) from net.calls $$;

-- A chat with these members, all joined an hour ago.
create function t.chat(members uuid[]) returns uuid language plpgsql as $$
declare c uuid;
begin
  insert into public.chats default values returning id into c;
  insert into public.chat_members (chat_id, user_id, joined_at)
  select c, u, now() - interval '1 hour' from unnest(members) u;
  return c;
end;
$$;

-- A view-once photo (or voice message) from [sender].
create function t.send(c uuid, sender uuid, kind text default 'photo') returns uuid
language plpgsql as $$
declare m uuid := gen_random_uuid();
begin
  insert into public.chat_messages (id, chat_id, sender_id, kind, image_path, audio_path, view_once, view_once_caption)
  values (
    m, c, sender, kind,
    case when kind = 'photo' then c || '/' || m || '.jpg' end,
    case when kind = 'voice' then c || '/' || m || '.m4a' end,
    true,
    case when kind = 'photo' then public.encrypt_chat_body('secret caption') end
  );
  return m;
end;
$$;

create table t.people (name text primary key, id uuid not null default gen_random_uuid());
insert into t.people (name) values ('a'), ('b'), ('c'), ('d');
insert into public.users (id) select id from t.people;
create function t.p(who text) returns uuid language sql as $$
  select id from t.people where name = who
$$;

-- ---- One-to-one photo: opened, closed, deleted ----------------------------------------

do $$
declare
  c uuid := t.chat(array[t.p('a'), t.p('b')]);
  m uuid := t.send(c, t.p('a'));
  path text := (select image_path from public.chat_messages where id = m);
  r jsonb;
  call_url text;
  call_secret text;
begin
  delete from net.calls;
  assert not (m = any(t.due())), 'not due before anyone opens it';

  perform t.as_user(t.p('a'));
  assert t.result(public.open_chat_view_once(m)) = 'not_found', 'sender cannot open';

  perform t.as_user(t.p('b'));
  assert not public.can_read_chat_file(path), 'locked before opening';
  r := public.open_chat_view_once(m);
  assert t.result(r) = 'opened', 'opens: ' || r;
  assert r ->> 'caption' = 'secret caption', 'caption handed over';
  assert public.can_read_chat_file(path), 'readable while open';
  assert not (m = any(t.due())), 'not deleted while open';
  assert t.result(public.open_chat_view_once(m)) = 'opened', 'retry while open (loading failed)';
  raise notice 'ok: opening unlocks the file; the sender cannot open it';

  perform public.close_chat_view_once(m);
  assert (select closed_at is not null from public.chat_view_once_opens
          where message_id = m and user_id = t.p('b')), 'closed_at set';
  assert not public.can_read_chat_file(path), 'locked again once closed';
  assert t.result(public.open_chat_view_once(m)) = 'already_opened', 'cannot reopen';
  raise notice 'ok: closing locks it for good';

  assert t.calls() = 1, 'cleanup asked for straight away, calls=' || t.calls();
  select url, headers ->> 'x-waitlist-push-secret' into call_url, call_secret from net.calls;
  assert call_url = 'https://example.supabase.co/functions/v1/clear-view-once', 'url: ' || call_url;
  assert call_secret = 'test-secret', 'secret sent';
  assert m = any(t.due()), 'due once closed';
  raise notice 'ok: closing asks the clear-view-once function to delete it now';

  -- Closing twice doesn't ask twice.
  perform public.close_chat_view_once(m);
  assert t.calls() = 1, 'second close is a no-op';

  -- What the function does once the files are gone.
  perform public.mark_view_once_cleared(array[m], '{}');
  assert (select view_once_cleared_at is not null and view_once_caption is null
          from public.chat_messages where id = m), 'cleared, caption gone';
  assert not (m = any(t.due())), 'not due again';
  assert t.result(public.open_chat_view_once(m)) = 'already_opened', 'still already_opened';
  assert (select count(*) from public.chat_messages where id = m) = 1, 'message row kept';
  raise notice 'ok: marked cleared: caption removed, row kept, not picked again';
end;
$$;

-- ---- Voice message --------------------------------------------------------------------

do $$
declare
  c uuid := t.chat(array[t.p('a'), t.p('b')]);
  m uuid := t.send(c, t.p('a'), 'voice');
begin
  delete from net.calls;
  perform t.as_user(t.p('b'));
  assert t.result(public.open_chat_view_once(m)) = 'opened', 'opens';
  assert exists (select 1 from public.chat_voice_plays where message_id = m and user_id = t.p('b')),
    'opening counts as listening';
  perform public.close_chat_view_once(m);
  assert t.calls() = 1, 'cleanup asked for';
  assert m = any(t.due()), 'due';
  raise notice 'ok: voice message: opened, closed, due for deleting';
end;
$$;

-- ---- App killed before it said it closed -----------------------------------------------

do $$
declare
  c uuid := t.chat(array[t.p('a'), t.p('b')]);
  m uuid := t.send(c, t.p('a'));
  path text := (select image_path from public.chat_messages where id = m);
begin
  perform t.as_user(t.p('b'));
  perform public.open_chat_view_once(m);
  assert not (m = any(t.due())), 'not due while it may still be open';

  update public.chat_view_once_opens set opened_at = now() - interval '6 minutes'
  where message_id = m;
  assert not public.can_read_chat_file(path), 'locked after five minutes';
  assert t.result(public.open_chat_view_once(m)) = 'already_opened', 'cannot reopen';
  assert m = any(t.due()), 'the cron job deletes it';
  raise notice 'ok: never closed: locked and deleted after five minutes';
end;
$$;

-- ---- Group: deleted once everyone has closed it ------------------------------------------

do $$
declare
  c uuid := t.chat(array[t.p('a'), t.p('b'), t.p('c')]);
  m uuid := t.send(c, t.p('a'));
begin
  delete from net.calls;
  -- d joins after it was sent: not waited for.
  insert into public.chat_members (chat_id, user_id, joined_at) values (c, t.p('d'), now() + interval '1 second');

  perform t.as_user(t.p('b'));
  perform public.open_chat_view_once(m);
  perform public.close_chat_view_once(m);
  assert t.calls() = 0, 'c has not opened it yet';
  assert not (m = any(t.due())), 'kept for c';

  perform t.as_user(t.p('c'));
  assert t.result(public.open_chat_view_once(m)) = 'opened', 'c can still open it';
  assert not (m = any(t.due())), 'kept while c has it open';
  perform public.close_chat_view_once(m);
  assert t.calls() = 1, 'cleanup asked for once the last one closes';
  assert m = any(t.due()), 'due';
  raise notice 'ok: group: kept until every member it was sent to has closed it';

  perform public.mark_view_once_cleared(array[m], '{}');
  perform t.as_user(t.p('d'));
  assert t.result(public.open_chat_view_once(m)) = 'expired', 'later joiner: expired';
  raise notice 'ok: group: someone who joined later gets expired';
end;
$$;

-- ---- Never opened: 14 days -------------------------------------------------------------

do $$
declare
  c uuid := t.chat(array[t.p('a'), t.p('b')]);
  m uuid := t.send(c, t.p('a'));
begin
  update public.chat_members set joined_at = now() - interval '30 days' where chat_id = c;
  update public.chat_messages set created_at = now() - interval '13 days' where id = m;
  assert not (m = any(t.due())), 'kept at 13 days';
  update public.chat_messages set created_at = now() - interval '15 days' where id = m;
  assert m = any(t.due()), 'due at 15 days';
  perform public.mark_view_once_cleared(array[m], '{}');

  perform t.as_user(t.p('b'));
  assert t.result(public.open_chat_view_once(m)) = 'expired', 'expired';
  raise notice 'ok: never opened: deleted after 14 days, then expired';
end;
$$;

-- ---- Deleted for everyone ------------------------------------------------------------------

do $$
declare
  c uuid := t.chat(array[t.p('a'), t.p('b')]);
  m uuid := t.send(c, t.p('a'));
begin
  update public.chat_messages set deleted_at = now() where id = m;
  assert m = any(t.due()), 'deleted message: due';
  raise notice 'ok: deleted message: file due for deleting';
end;
$$;

-- ---- Row removed (chat deleted, account deleted) -------------------------------------------

do $$
declare
  c uuid := t.chat(array[t.p('a'), t.p('b')]);
  m uuid := t.send(c, t.p('a'), 'voice');
  path text := (select audio_path from public.chat_messages where id = m);
  m2 uuid := t.send(c, t.p('a'));
  path2 text := (select image_path from public.chat_messages where id = m2);
  queued jsonb;
begin
  delete from public.chats where id = c;
  assert path = any(t.due_files()) and path2 = any(t.due_files()), 'both files queued';
  select f into queued from jsonb_array_elements(public.view_once_files_to_clear(100) -> 'files') f
  where f ->> 'path' = path;
  assert queued ->> 'bucket' = 'chat-voice', 'voice in chat-voice';
  select f into queued from jsonb_array_elements(public.view_once_files_to_clear(100) -> 'files') f
  where f ->> 'path' = path2;
  assert queued ->> 'bucket' = 'chat-photos', 'photo in chat-photos';

  perform public.mark_view_once_cleared('{}', array[path, path2]);
  assert not (path = any(t.due_files())), 'queue emptied';
  raise notice 'ok: chat deleted: its view-once files are queued, then removed';
end;
$$;

do $$
declare
  c uuid := t.chat(array[t.p('a'), t.p('b')]);
  m uuid := t.send(c, t.p('a'));
  cleared_path text;
begin
  -- Already cleared ones aren't queued again.
  perform public.mark_view_once_cleared(array[m], '{}');
  select image_path into cleared_path from public.chat_messages where id = m;
  delete from public.chat_messages where id = m;
  assert not (cleared_path = any(t.due_files())), 'not queued when already cleared';

  -- Ordinary messages aren't touched.
  insert into public.chat_messages (chat_id, sender_id, kind, image_path)
  values (c, t.p('a'), 'photo', c || '/normal.jpg');
  delete from public.chat_messages where chat_id = c;
  assert not ((c || '/normal.jpg') = any(t.due_files())), 'ordinary photo not queued';
  raise notice 'ok: only uncleared view-once files are queued';
end;
$$;

-- ---- Who can call what ----------------------------------------------------------------

do $$
begin
  assert has_function_privilege('authenticated', 'public.close_chat_view_once(uuid)', 'execute'),
    'app can close';
  assert has_function_privilege('authenticated', 'public.open_chat_view_once(uuid)', 'execute'),
    'app can open';
  assert not has_function_privilege('authenticated', 'public.view_once_files_to_clear(integer)', 'execute'),
    'app cannot list what to clear';
  assert not has_function_privilege('authenticated', 'public.mark_view_once_cleared(uuid[], text[])', 'execute'),
    'app cannot mark cleared';
  assert not has_function_privilege('authenticated', 'public.request_view_once_cleanup()', 'execute'),
    'app cannot trigger the cleanup directly';
  assert not has_function_privilege('anon', 'public.close_chat_view_once(uuid)', 'execute'),
    'signed out cannot close';
  assert has_function_privilege('service_role', 'public.view_once_files_to_clear(integer)', 'execute'),
    'function can list';
  assert has_function_privilege('service_role', 'public.mark_view_once_cleared(uuid[], text[])', 'execute'),
    'function can mark';
  assert not has_table_privilege('authenticated', 'private.view_once_file_queue', 'select'),
    'queue hidden from the app';

  -- Someone who never opened it can't close it (or start a cleanup).
  delete from net.calls;
  perform t.as_user(t.p('c'));
  perform public.close_chat_view_once(gen_random_uuid());
  assert t.calls() = 0, 'no cleanup for a stranger';
  raise notice 'ok: permissions';
end;
$$;

do $$
begin
  assert (select schedule from cron.job where jobname = 'clear-view-once-files') = '*/15 * * * *',
    'cron job every 15 minutes';
  assert (select count(*) from cron.job where jobname = 'clear-view-once-files') = 1, 'one job';
  raise notice 'ok: cron job scheduled once';
end;
$$;
