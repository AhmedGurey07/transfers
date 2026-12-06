create table if not exists public.workspace_driver_phone_migrations (
  migration_key text primary key,
  completed_at timestamptz not null default now()
);

alter table public.workspace_driver_phone_migrations enable row level security;
revoke all on table public.workspace_driver_phone_migrations from public, anon, authenticated;

create or replace function public.normalize_saved_order_numbers_once(p_known_old_ids text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  known_id_map jsonb;
begin
  if auth.uid() is null or public.current_workspace_role() is distinct from 'owner' then
    raise exception 'Only the workspace owner can normalize order numbers.'
      using errcode = '42501';
  end if;

  perform pg_advisory_xact_lock(hashtext('workspace-order-number-migration-v1'));

  if not exists (
    select 1
    from public.workspace_order_number_migrations
    where migration_key = 'branch-prefix-sequence-v1'
  ) then
    return public.normalize_saved_order_numbers(p_known_old_ids);
  end if;

  select coalesce(jsonb_object_agg(alias.old_id, alias.new_id), '{}'::jsonb)
  into known_id_map
  from public.workspace_order_number_aliases as alias
  where p_known_old_ids is not null
    and alias.old_id = any(p_known_old_ids);

  return jsonb_build_object(
    'renamedCount', 0,
    'unassignedCount', 0,
    'idMap', known_id_map
  );
end
$$;

create or replace function public.normalize_saved_driver_phones_063_once()
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  updated_count integer;
begin
  if auth.uid() is null or public.current_workspace_role() is distinct from 'owner' then
    raise exception 'Only the workspace owner can normalize saved driver phone numbers.'
      using errcode = '42501';
  end if;

  perform pg_advisory_xact_lock(hashtext('workspace-driver-phone-migration-063-v1'));

  if exists (
    select 1
    from public.workspace_driver_phone_migrations
    where migration_key = 'driver-phone-063-v1'
  ) then
    return 0;
  end if;

  updated_count := public.normalize_saved_driver_phones_063();

  insert into public.workspace_driver_phone_migrations (migration_key)
  values ('driver-phone-063-v1')
  on conflict (migration_key) do nothing;

  return updated_count;
end
$$;

revoke all on function public.normalize_saved_order_numbers_once(text[]) from public, anon;
revoke all on function public.normalize_saved_driver_phones_063_once() from public, anon;
grant execute on function public.normalize_saved_order_numbers_once(text[]) to authenticated;
grant execute on function public.normalize_saved_driver_phones_063_once() to authenticated;
