alter table public.workspace_messages
  add column if not exists send_id uuid;

with message_batches as (
  select sender_id, body, created_at, gen_random_uuid() as send_id
  from public.workspace_messages
  where send_id is null
  group by sender_id, body, created_at
)
update public.workspace_messages as message
set send_id = message_batches.send_id
from message_batches
where message.send_id is null
  and message.sender_id = message_batches.sender_id
  and message.body = message_batches.body
  and message.created_at = message_batches.created_at;

alter table public.workspace_messages
  alter column send_id set default gen_random_uuid(),
  alter column send_id set not null;

create index if not exists workspace_messages_sender_created_idx
  on public.workspace_messages (sender_id, created_at desc);

drop policy if exists "Owners can read messages they sent" on public.workspace_messages;
create policy "Owners can read messages they sent"
  on public.workspace_messages
  for select
  to authenticated
  using (
    sender_id = auth.uid()
    and public.current_workspace_role() = 'owner'
  );

create or replace function public.send_workspace_message(
  p_recipient_ids uuid[],
  p_body text
)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  caller_id uuid := auth.uid();
  message_body text := btrim(coalesce(p_body, ''));
  message_send_id uuid := gen_random_uuid();
  target_ids uuid[];
  target_count integer;
  active_count integer;
  inserted_count integer;
begin
  if caller_id is null or public.current_workspace_role() is distinct from 'owner' then
    raise exception 'Only the workspace owner can send messages.'
      using errcode = '42501';
  end if;
  if char_length(message_body) not between 1 and 2000 then
    raise exception 'Enter a message between 1 and 2000 characters.'
      using errcode = '22023';
  end if;
  if p_recipient_ids is null
    or cardinality(p_recipient_ids) = 0
    or cardinality(p_recipient_ids) > 5000 then
    raise exception 'Choose between 1 and 5000 recipients.'
      using errcode = '22023';
  end if;

  select array_agg(distinct requested.user_id order by requested.user_id)
  into target_ids
  from unnest(p_recipient_ids) as requested(user_id)
  where requested.user_id is not null;
  target_count := coalesce(cardinality(target_ids), 0);
  if target_count = 0 then
    raise exception 'Choose at least one recipient.'
      using errcode = '22023';
  end if;

  select count(*)::integer
  into active_count
  from unnest(target_ids) as requested(user_id)
  join public.workspace_user_roles as user_role
    on user_role.user_id = requested.user_id
  join auth.users as auth_user
    on auth_user.id = requested.user_id
  where auth_user.banned_until is null or auth_user.banned_until <= now();

  if active_count <> target_count then
    raise exception 'One or more recipients are inactive or not in this workspace.'
      using errcode = '22023';
  end if;

  insert into public.workspace_messages (sender_id, recipient_id, body, send_id)
  select caller_id, requested.user_id, message_body, message_send_id
  from unnest(target_ids) as requested(user_id);
  get diagnostics inserted_count = row_count;
  return inserted_count;
end;
$$;

revoke all on function public.send_workspace_message(uuid[], text) from public, anon;
grant execute on function public.send_workspace_message(uuid[], text) to authenticated;

create or replace function public.list_sent_workspace_messages(p_limit integer default 100)
returns table (
  send_id uuid,
  body text,
  created_at timestamptz,
  recipient_count integer,
  read_count integer
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  caller_id uuid := auth.uid();
begin
  if caller_id is null or public.current_workspace_role() is distinct from 'owner' then
    raise exception 'Only the workspace owner can view sent messages.'
      using errcode = '42501';
  end if;

  return query
  select message.send_id,
    message.body,
    max(message.created_at),
    count(*)::integer,
    (count(*) filter (where message.read_at is not null))::integer
  from public.workspace_messages as message
  where message.sender_id = caller_id
  group by message.send_id, message.body
  order by max(message.created_at) desc
  limit least(greatest(coalesce(p_limit, 100), 1), 100);
end;
$$;

revoke all on function public.list_sent_workspace_messages(integer) from public, anon;
grant execute on function public.list_sent_workspace_messages(integer) to authenticated;
