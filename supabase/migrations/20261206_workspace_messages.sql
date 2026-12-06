create table if not exists public.workspace_messages (
  id uuid primary key default gen_random_uuid(),
  sender_id uuid not null references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  body text not null check (char_length(btrim(body)) between 1 and 2000),
  created_at timestamptz not null default now(),
  read_at timestamptz
);

create index if not exists workspace_messages_recipient_created_idx
  on public.workspace_messages (recipient_id, created_at desc);

alter table public.workspace_messages enable row level security;
revoke all on table public.workspace_messages from public, anon, authenticated;
grant select on table public.workspace_messages to authenticated;
grant update (read_at) on table public.workspace_messages to authenticated;

drop policy if exists "Users can read their own messages" on public.workspace_messages;
create policy "Users can read their own messages"
  on public.workspace_messages
  for select
  to authenticated
  using (recipient_id = auth.uid());

drop policy if exists "Users can mark their own messages read" on public.workspace_messages;
create policy "Users can mark their own messages read"
  on public.workspace_messages
  for update
  to authenticated
  using (recipient_id = auth.uid())
  with check (recipient_id = auth.uid());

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

  insert into public.workspace_messages (sender_id, recipient_id, body)
  select caller_id, requested.user_id, message_body
  from unnest(target_ids) as requested(user_id);
  get diagnostics inserted_count = row_count;
  return inserted_count;
end;
$$;

revoke all on function public.send_workspace_message(uuid[], text) from public, anon;
grant execute on function public.send_workspace_message(uuid[], text) to authenticated;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
    and not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime'
        and schemaname = 'public'
        and tablename = 'workspace_messages'
    ) then
    alter publication supabase_realtime add table public.workspace_messages;
  end if;
end;
$$;
