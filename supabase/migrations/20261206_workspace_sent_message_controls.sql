alter table public.workspace_messages
  add column if not exists sender_hidden_at timestamptz;

drop function if exists public.list_sent_workspace_messages(integer);

create function public.list_sent_workspace_messages(p_limit integer default 100)
returns table (
  send_id uuid,
  body text,
  created_at timestamptz,
  recipient_count integer,
  read_count integer,
  recipient_names text[]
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
    (count(*) filter (where message.read_at is not null))::integer,
    array_agg(recipient_name.display_name order by lower(recipient_name.display_name), message.recipient_id)
  from public.workspace_messages as message
  join auth.users as recipient on recipient.id = message.recipient_id
  cross join lateral (
    select coalesce(
      nullif(btrim(recipient.raw_user_meta_data ->> 'display_name'), ''),
      nullif(btrim(recipient.raw_user_meta_data ->> 'username'), ''),
      nullif(btrim(split_part(coalesce(recipient.email, ''), '@', 1)), ''),
      'Workspace user'
    ) as display_name
  ) as recipient_name
  where message.sender_id = caller_id
    and message.sender_hidden_at is null
  group by message.send_id, message.body
  order by max(message.created_at) desc
  limit least(greatest(coalesce(p_limit, 100), 1), 100);
end;
$$;

revoke all on function public.list_sent_workspace_messages(integer) from public, anon;
grant execute on function public.list_sent_workspace_messages(integer) to authenticated;

create or replace function public.hide_sent_workspace_message(p_send_id uuid)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  caller_id uuid := auth.uid();
  hidden_count integer;
begin
  if caller_id is null or public.current_workspace_role() is distinct from 'owner' then
    raise exception 'Only the workspace owner can manage sent messages.'
      using errcode = '42501';
  end if;
  if p_send_id is null then
    raise exception 'Choose a sent message to remove.'
      using errcode = '22023';
  end if;

  update public.workspace_messages
  set sender_hidden_at = now()
  where sender_id = caller_id
    and send_id = p_send_id
    and sender_hidden_at is null;
  get diagnostics hidden_count = row_count;
  if hidden_count = 0 then
    raise exception 'Sent message is unavailable or has already been removed.'
      using errcode = 'P0002';
  end if;
  return hidden_count;
end;
$$;

revoke all on function public.hide_sent_workspace_message(uuid) from public, anon;
grant execute on function public.hide_sent_workspace_message(uuid) to authenticated;
