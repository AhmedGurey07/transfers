create table if not exists public.orders (
  id text primary key,
  data jsonb not null,
  updated_at timestamptz not null default now()
);

create table if not exists public.drivers (
  driver_key text primary key,
  name text not null,
  phone text not null,
  updated_at timestamptz not null default now()
);

create table if not exists public.returned_tile_records (
  id text primary key,
  data jsonb not null,
  updated_at timestamptz not null default now()
);

create table if not exists public.workspace_catalog (
  catalog_key text primary key default 'default',
  data jsonb not null,
  updated_at timestamptz not null default now()
);

create table if not exists public.workspace_locations (
  id text primary key,
  name text not null unique,
  sort_order integer not null default 0
);

insert into public.workspace_locations (id, name, sort_order) values
  ('warehouse-200', 'Warehouse 200', 10),
  ('warehouse-150', 'Warehouse 150', 20),
  ('main-branch-store', 'Main Branch Store', 30),
  ('jjr-store', 'JJR Store', 40),
  ('idc-store', 'IDC Store', 50),
  ('nh-store', 'NH Store', 60),
  ('dum-store', 'Dum Store', 70),
  ('borama-store', 'Borama Store', 80),
  ('elec-store', 'ELEC Store', 90)
on conflict (id) do update set name = excluded.name, sort_order = excluded.sort_order;

create table if not exists public.workspace_order_sequences (
  location_id text primary key references public.workspace_locations(id) on delete cascade,
  next_number bigint not null default 0 check (next_number >= 0)
);

create table if not exists public.workspace_order_number_aliases (
  old_id text primary key,
  new_id text not null,
  location_id text not null references public.workspace_locations(id),
  created_at timestamptz not null default now()
);

create table if not exists public.workspace_order_number_migrations (
  migration_key text primary key,
  completed_at timestamptz not null default now()
);

create table if not exists public.workspace_driver_phone_migrations (
  migration_key text primary key,
  completed_at timestamptz not null default now()
);

alter table public.workspace_order_sequences enable row level security;
alter table public.workspace_order_number_aliases enable row level security;
alter table public.workspace_order_number_migrations enable row level security;
alter table public.workspace_driver_phone_migrations enable row level security;
revoke all on table public.workspace_order_sequences from public, anon, authenticated;
revoke all on table public.workspace_order_number_aliases from public, anon, authenticated;
revoke all on table public.workspace_order_number_migrations from public, anon, authenticated;
revoke all on table public.workspace_driver_phone_migrations from public, anon, authenticated;

create table if not exists public.workspace_user_roles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  role text not null check (role in ('owner', 'admin', 'staff', 'driver')) default 'staff',
  driver_key text,
  updated_at timestamptz not null default now()
);

create table if not exists public.workspace_messages (
  id uuid primary key default gen_random_uuid(),
  send_id uuid not null default gen_random_uuid(),
  sender_id uuid not null references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  body text not null check (char_length(btrim(body)) between 1 and 2000),
  created_at timestamptz not null default now(),
  read_at timestamptz,
  sender_hidden_at timestamptz
);

create index if not exists workspace_messages_recipient_created_idx
  on public.workspace_messages (recipient_id, created_at desc);
create index if not exists workspace_messages_sender_created_idx
  on public.workspace_messages (sender_id, created_at desc);
alter table public.workspace_messages
  add column if not exists sender_hidden_at timestamptz;

alter table public.workspace_user_roles
  add column if not exists driver_key text;
alter table public.workspace_user_roles
  add column if not exists location_id text references public.workspace_locations(id);

alter table public.orders
  add column if not exists location_id text references public.workspace_locations(id);
alter table public.drivers
  add column if not exists location_id text references public.workspace_locations(id);
alter table public.returned_tile_records
  add column if not exists location_id text references public.workspace_locations(id);
alter table public.workspace_catalog
  add column if not exists location_id text references public.workspace_locations(id);

alter table public.workspace_catalog
  alter column location_id set default 'warehouse-200';
update public.workspace_catalog
set location_id = 'warehouse-200'
where location_id is null;
alter table public.workspace_catalog
  alter column location_id set not null;

do $$
declare
  catalog_primary text;
begin
  select conname into catalog_primary
  from pg_constraint
  where conrelid = 'public.workspace_catalog'::regclass
    and contype = 'p';
  if catalog_primary is not null then
    execute format('alter table public.workspace_catalog drop constraint %I', catalog_primary);
  end;
end;
$$;
drop index if exists public.workspace_catalog_location_key;
alter table public.workspace_catalog
  add constraint workspace_catalog_pkey primary key (location_id, catalog_key);

alter table public.workspace_user_roles
  drop constraint if exists workspace_user_roles_role_check;

alter table public.workspace_user_roles
  add constraint workspace_user_roles_role_check
  check (role in ('owner', 'admin', 'staff', 'driver'));

update public.workspace_user_roles
set driver_key = null
where role <> 'driver'
  and driver_key is not null;

update public.workspace_user_roles
set location_id = null
where role = 'owner';

update public.workspace_user_roles
set location_id = 'warehouse-200'
where role = 'admin'
  and location_id is null;

update public.workspace_user_roles
set location_id = 'warehouse-200'
where role in ('staff', 'driver')
  and location_id is null;

alter table public.workspace_user_roles
  drop constraint if exists workspace_user_roles_location_check;

alter table public.workspace_user_roles
  add constraint workspace_user_roles_location_check
  check (
    (role = 'owner' and location_id is null)
    or (role in ('admin', 'staff', 'driver') and location_id is not null)
  );

with ranked_drivers as (
  select driver_key,
    regexp_replace(coalesce(phone, ''), '[^0-9]', '', 'g') as phone_digits,
    row_number() over (
      partition by regexp_replace(coalesce(phone, ''), '[^0-9]', '', 'g')
      order by updated_at desc, driver_key
    ) as duplicate_rank
  from public.drivers
)
delete from public.drivers driver
using ranked_drivers ranked
where driver.driver_key = ranked.driver_key
  and ranked.phone_digits <> ''
  and ranked.duplicate_rank > 1;

alter table public.drivers alter column location_id drop not null;
update public.drivers
set driver_key = 'global:' || regexp_replace(coalesce(phone, ''), '[^0-9]', '', 'g'),
    location_id = null
where regexp_replace(coalesce(phone, ''), '[^0-9]', '', 'g') <> '';
update public.drivers set location_id = null where location_id is not null;
create unique index if not exists drivers_phone_global_unique
  on public.drivers (regexp_replace(coalesce(phone, ''), '[^0-9]', '', 'g'))
  where regexp_replace(coalesce(phone, ''), '[^0-9]', '', 'g') <> '';

alter table public.workspace_user_roles
  drop constraint if exists workspace_user_roles_driver_link_check;

alter table public.workspace_user_roles
  add constraint workspace_user_roles_driver_link_check
  check (
    (role = 'driver' and driver_key is not null and btrim(driver_key) <> '')
    or (role <> 'driver' and driver_key is null)
  );

create unique index if not exists workspace_user_roles_single_owner
  on public.workspace_user_roles (role)
  where role = 'owner';

create or replace function public.location_id_from_branch(value text)
returns text
language sql
immutable
strict
as $$
  with normalized as (
    select lower(regexp_replace(coalesce(value, ''), '[^a-z0-9]+', '', 'g')) as v
  )
  select case
    when v = '200' or v like '%warehouse200%' or v like '%wh200%' or v = 'wh2' or v like 'wh2%' then 'warehouse-200'
    when v = '150' or v like '%warehouse150%' or v like '%wh150%' then 'warehouse-150'
    when v in ('mainbranchstore', 'mainbranch', 'mainstore', 'mbs') then 'main-branch-store'
    when v in ('jjrstore', 'jjr') then 'jjr-store'
    when v in ('idcstore', 'idc') then 'idc-store'
    when v in ('nhstore', 'nh') then 'nh-store'
    when v in ('dumstore', 'dum') then 'dum-store'
    when v in ('boramastore', 'borama') then 'borama-store'
    when v in ('elecstore', 'elec') then 'elec-store'
    else null
  end
  from normalized
$$;

update public.orders
set location_id = public.location_id_from_branch(coalesce(data->>'branch', data->>'location', data->>'fromBranch', data->>'warehouse'))
where location_id is null;
create index if not exists orders_location_id_id_idx
  on public.orders (location_id, id);
create index if not exists orders_location_driver_phone_digits_idx
  on public.orders (
    location_id,
    (regexp_replace(coalesce(data->>'driverPhone', ''), '[^0-9]', '', 'g'))
  );
create index if not exists orders_location_driver_name_idx
  on public.orders (location_id, lower(btrim(coalesce(data->>'driver', ''))));
create index if not exists orders_driver_phone_digits_idx
  on public.orders (regexp_replace(coalesce(data->>'driverPhone', ''), '[^0-9]', '', 'g'));
create index if not exists orders_driver_name_idx
  on public.orders (lower(btrim(coalesce(data->>'driver', ''))));

update public.returned_tile_records
set location_id = public.location_id_from_branch(
  coalesce(data->>'branch', data->>'location', data->>'fromLocation')
)
where location_id is null;

alter table public.orders enable row level security;
alter table public.drivers enable row level security;
alter table public.returned_tile_records enable row level security;
alter table public.workspace_catalog enable row level security;
alter table public.workspace_user_roles enable row level security;
alter table public.workspace_messages enable row level security;
revoke all on table public.workspace_messages from public, anon, authenticated;
grant select on table public.workspace_messages to authenticated;
grant update (read_at) on table public.workspace_messages to authenticated;

create or replace function public.current_workspace_role()
returns text
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select role
  from public.workspace_user_roles
  where user_id = auth.uid()
$$;

drop policy if exists "Users can read their own messages" on public.workspace_messages;
create policy "Users can read their own messages"
  on public.workspace_messages
  for select
  to authenticated
  using (recipient_id = auth.uid());

drop policy if exists "Owners can read messages they sent" on public.workspace_messages;
create policy "Owners can read messages they sent"
  on public.workspace_messages
  for select
  to authenticated
  using (
    sender_id = auth.uid()
    and public.current_workspace_role() = 'owner'
  );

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

create or replace function public.normalize_saved_driver_phones_063()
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

  drop table if exists pg_temp.driver_phone_merge_map;
  create temporary table driver_phone_merge_map (
    old_driver_key text primary key,
    old_phone text not null,
    old_digits text not null,
    new_phone text not null,
    driver_name text not null,
    winner_driver_key text not null,
    winner_name text not null
  ) on commit drop;

  insert into pg_temp.driver_phone_merge_map (
    old_driver_key, old_phone, old_digits, new_phone, driver_name, winner_driver_key, winner_name
  )
  with driver_stats as (
    select driver.driver_key as old_driver_key,
      driver.phone as old_phone,
      digits.old_digits,
      case
        when digits.old_digits like '063%' then digits.old_digits
        else '063' || digits.old_digits
      end as new_phone,
      driver.name as driver_name,
      (
        select count(*)
        from public.orders order_record
        where order_record.location_id is not null
          and case
            when coalesce(order_record.data->>'deletedAt', '') ~ '^[0-9]+(\.[0-9]+)?$'
              then (order_record.data->>'deletedAt')::numeric
            else 0
          end = 0
          and lower(trim(coalesce(order_record.data->>'driver', ''))) = lower(trim(driver.name))
      ) as name_order_count,
      (
        select count(*)
        from public.orders order_record
        cross join lateral (
          select regexp_replace(coalesce(order_record.data->>'driverPhone', ''), '[^0-9]', '', 'g') as order_digits
        ) order_phone
        where order_record.location_id is not null
          and case
            when coalesce(order_record.data->>'deletedAt', '') ~ '^[0-9]+(\.[0-9]+)?$'
              then (order_record.data->>'deletedAt')::numeric
            else 0
          end = 0
          and case
            when order_phone.order_digits like '063%' then order_phone.order_digits
            else '063' || order_phone.order_digits
          end = case
            when digits.old_digits like '063%' then digits.old_digits
            else '063' || digits.old_digits
          end
      ) as phone_order_count
    from public.drivers driver
    cross join lateral (
      select regexp_replace(coalesce(driver.phone, ''), '[^0-9]', '', 'g') as old_digits
    ) digits
    where digits.old_digits <> ''
  ), ranked_drivers as (
    select driver_stats.*,
      first_value(old_driver_key) over (
        partition by new_phone
        order by name_order_count desc, phone_order_count desc,
          (old_digits like '063%') desc, lower(driver_name), old_driver_key
      ) as winner_driver_key,
      first_value(driver_name) over (
        partition by new_phone
        order by name_order_count desc, phone_order_count desc,
          (old_digits like '063%') desc, lower(driver_name), old_driver_key
      ) as winner_name
    from driver_stats
  )
  select old_driver_key, old_phone, old_digits, new_phone, driver_name, winner_driver_key, winner_name
  from ranked_drivers;

  select count(*)::integer
  into updated_count
  from pg_temp.driver_phone_merge_map
  where old_driver_key <> winner_driver_key
    or old_phone <> new_phone
    or old_driver_key <> 'global:' || new_phone;

  update public.workspace_user_roles as user_role
  set driver_key = driver_map.new_phone,
      updated_at = now()
  from pg_temp.driver_phone_merge_map driver_map
  where user_role.role = 'driver'
    and driver_map.new_phone <> driver_map.old_phone
    and (
      user_role.driver_key = driver_map.old_phone
      or regexp_replace(coalesce(user_role.driver_key, ''), '[^0-9]', '', 'g') = driver_map.old_digits
    );

  with order_phones as (
    select order_record.id,
      digits.old_digits,
      case
        when digits.old_digits like '063%' then digits.old_digits
        else '063' || digits.old_digits
      end as new_phone
    from public.orders order_record
    cross join lateral (
      select regexp_replace(coalesce(order_record.data->>'driverPhone', ''), '[^0-9]', '', 'g') as old_digits
    ) digits
    where digits.old_digits <> ''
  )
  update public.orders as order_record
  set data = jsonb_set(order_record.data, '{driverPhone}', to_jsonb(order_phones.new_phone), true),
      updated_at = now()
  from order_phones
  where order_record.id = order_phones.id
    and order_record.data->>'driverPhone' <> order_phones.new_phone
    and exists (
      select 1
      from pg_temp.driver_phone_merge_map driver_map
      where driver_map.new_phone = order_phones.new_phone
    );

  delete from public.drivers as driver
  using pg_temp.driver_phone_merge_map as driver_map
  where driver.driver_key = driver_map.old_driver_key
    and driver_map.old_driver_key <> driver_map.winner_driver_key;

  update public.drivers as driver
  set name = driver_map.winner_name,
      phone = driver_map.new_phone,
      driver_key = 'global:' || driver_map.new_phone,
      updated_at = now()
  from pg_temp.driver_phone_merge_map driver_map
  where driver.driver_key = driver_map.winner_driver_key
    and driver_map.old_driver_key = driver_map.winner_driver_key
    and (
      driver.name <> driver_map.winner_name
      or driver.phone <> driver_map.new_phone
      or driver.driver_key <> 'global:' || driver_map.new_phone
    );

  return updated_count;
end
$$;

revoke all on function public.normalize_saved_driver_phones_063() from public, anon;
grant execute on function public.normalize_saved_driver_phones_063() to authenticated;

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

revoke all on function public.normalize_saved_driver_phones_063_once() from public, anon;
grant execute on function public.normalize_saved_driver_phones_063_once() to authenticated;

create or replace function public.current_workspace_driver_key()
returns text
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select driver_key
  from public.workspace_user_roles
  where user_id = auth.uid()
    and role = 'driver'
$$;

create or replace function public.current_workspace_driver_name()
returns text
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select driver.name
  from public.workspace_user_roles as user_role
  join public.drivers as driver
    on regexp_replace(coalesce(driver.phone, ''), '[^0-9]', '', 'g')
      = regexp_replace(coalesce(user_role.driver_key, ''), '[^0-9]', '', 'g')
  where user_role.user_id = auth.uid()
    and user_role.role = 'driver'
    and driver.location_id is null
  limit 1
$$;

drop function if exists public.get_current_driver_delivery_rank(integer);
drop function if exists public.get_current_driver_delivery_rank();

create function public.get_current_driver_delivery_rank(p_year integer)
returns table (
  driver_rank integer,
  total_drivers integer,
  is_top boolean,
  other_top_drivers jsonb,
  all_drivers jsonb
)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  with current_driver as (
    select regexp_replace(coalesce(user_role.driver_key, ''), '[^0-9]', '', 'g') as phone_digits
    from public.workspace_user_roles as user_role
    join auth.users as auth_user on auth_user.id = user_role.user_id
    where user_role.user_id = auth.uid()
      and user_role.role = 'driver'
      and (auth_user.banned_until is null or auth_user.banned_until <= now())
  ),
  signed_in_drivers as (
    select regexp_replace(coalesce(signed_in_role.driver_key, ''), '[^0-9]', '', 'g') as phone_digits,
      min(signed_in_user.raw_user_meta_data->>'avatar_path') as profile_photo_path
    from public.workspace_user_roles as signed_in_role
    join auth.users as signed_in_user on signed_in_user.id = signed_in_role.user_id
    where signed_in_role.role = 'driver'
      and (signed_in_user.banned_until is null or signed_in_user.banned_until <= now())
    group by regexp_replace(coalesce(signed_in_role.driver_key, ''), '[^0-9]', '', 'g')
  ),
  driver_counts as (
    select regexp_replace(coalesce(driver.phone, ''), '[^0-9]', '', 'g') as phone_digits,
      min(btrim(driver.name)) as driver_name,
      signed_in_drivers.profile_photo_path,
      count(distinct order_record.id)::bigint as assigned_orders,
      (count(distinct order_record.id) filter (
        where lower(btrim(coalesce(order_record.data->>'status', ''))) in ('delivered', 'completed')
          or order_record.data->>'deliveryConfirmationStatus' = 'approved'
      ))::bigint as delivered_orders
    from public.drivers as driver
    join signed_in_drivers
      on signed_in_drivers.phone_digits = regexp_replace(coalesce(driver.phone, ''), '[^0-9]', '', 'g')
    left join public.orders as order_record
      on order_record.location_id in (select location.id from public.workspace_locations as location)
      and case
        when coalesce(order_record.data->>'deletedAt', '') ~ '^-?[0-9]+([.][0-9]+)?$'
          then (order_record.data->>'deletedAt')::numeric <= 0
        else true
      end
      and (
        p_year is null
        or case
          when coalesce(order_record.data->>'date', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}'
            then left(order_record.data->>'date', 4)::integer
          when coalesce(order_record.data->>'createdAt', '') ~ '^[0-9]+([.][0-9]+)?$'
            then extract(year from to_timestamp((order_record.data->>'createdAt')::double precision / 1000))::integer
          else null
        end = p_year
      )
      and (
        (
          regexp_replace(coalesce(order_record.data->>'driverPhone', ''), '[^0-9]', '', 'g') <> ''
          and regexp_replace(coalesce(order_record.data->>'driverPhone', ''), '[^0-9]', '', 'g')
            = regexp_replace(coalesce(driver.phone, ''), '[^0-9]', '', 'g')
        )
        or (
          btrim(coalesce(order_record.data->>'driver', '')) <> ''
          and lower(btrim(order_record.data->>'driver')) = lower(btrim(driver.name))
        )
      )
    where driver.location_id is null
      and regexp_replace(coalesce(driver.phone, ''), '[^0-9]', '', 'g') <> ''
    group by regexp_replace(coalesce(driver.phone, ''), '[^0-9]', '', 'g'),
      signed_in_drivers.profile_photo_path
  ),
  ranked_drivers as (
    select driver_counts.phone_digits,
      driver_counts.driver_name,
      driver_counts.profile_photo_path,
      row_number() over (
        order by driver_counts.assigned_orders desc, lower(driver_counts.driver_name) asc, driver_counts.phone_digits asc
      )::integer as driver_rank
    from driver_counts
    where driver_counts.assigned_orders > 0
  ),
  ranked_driver_total as (
    select count(*)::integer as total_drivers
    from ranked_drivers
  ),
  other_top_drivers as (
    select coalesce(
      jsonb_agg(
        jsonb_build_object(
          'driver_rank', ranked.driver_rank,
          'driver_name', ranked.driver_name,
          'profile_photo_path', ranked.profile_photo_path
        )
        order by ranked.driver_rank
      ),
      '[]'::jsonb
    ) as peers
    from ranked_drivers as ranked
    cross join current_driver
    where ranked.driver_rank <= 4
      and ranked.phone_digits <> current_driver.phone_digits
  ),
  all_drivers as (
    select coalesce(
      jsonb_agg(
        jsonb_build_object(
          'driver_rank', ranked.driver_rank,
          'driver_name', ranked.driver_name,
          'profile_photo_path', ranked.profile_photo_path,
          'delivered_orders', ranked.delivered_orders
        )
        order by ranked.driver_rank
      ),
      '[]'::jsonb
    ) as drivers
    from (
      select row_number() over (
        order by driver_counts.delivered_orders desc,
          lower(driver_counts.driver_name) asc,
          driver_counts.phone_digits asc
      )::integer as driver_rank,
        driver_counts.driver_name,
        driver_counts.profile_photo_path,
        driver_counts.delivered_orders
      from driver_counts
    ) as ranked
  )
  select ranked.driver_rank,
    ranked_driver_total.total_drivers,
    coalesce(ranked.driver_rank = 1, false),
    other_top_drivers.peers,
    all_drivers.drivers
  from current_driver
  cross join ranked_driver_total
  cross join other_top_drivers
  cross join all_drivers
  left join ranked_drivers as ranked on current_driver.phone_digits = ranked.phone_digits
$$;

create or replace function public.current_workspace_location_id()
returns text
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select location_id
  from public.workspace_user_roles
  where user_id = auth.uid()
$$;

create or replace function public.can_access_workspace_location(target_location_id text)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select case
  when public.current_workspace_role() = 'owner' then true
  when public.current_workspace_role() in ('admin', 'staff', 'driver')
      then public.current_workspace_location_id() is not null
        and public.current_workspace_location_id() = target_location_id
    else false
  end
$$;

revoke all on function public.current_workspace_role() from public, anon, authenticated;
revoke all on function public.current_workspace_driver_key() from public, anon, authenticated;
revoke all on function public.current_workspace_driver_name() from public, anon, authenticated;
revoke all on function public.get_current_driver_delivery_rank(integer) from public, anon, authenticated;
revoke all on function public.current_workspace_location_id() from public, anon, authenticated;
revoke all on function public.can_access_workspace_location(text) from public, anon, authenticated;
grant execute on function public.current_workspace_role() to authenticated;
grant execute on function public.current_workspace_driver_key() to authenticated;
grant execute on function public.current_workspace_driver_name() to authenticated;
grant execute on function public.get_current_driver_delivery_rank(integer) to authenticated;
grant execute on function public.current_workspace_location_id() to authenticated;
grant execute on function public.can_access_workspace_location(text) to authenticated;

drop function if exists public.get_current_driver_delivery_rank();

create function public.get_current_driver_delivery_rank()
returns table (
  driver_rank integer,
  total_drivers integer,
  is_top boolean,
  other_top_drivers jsonb,
  all_drivers jsonb
)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select * from public.get_current_driver_delivery_rank(null);
$$;

revoke all on function public.get_current_driver_delivery_rank() from public, anon, authenticated;
grant execute on function public.get_current_driver_delivery_rank() to authenticated;

create or replace function public.normalize_saved_order_numbers(p_known_old_ids text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  renamed_count integer;
  unassigned_count integer;
  known_id_map jsonb;
begin
  if auth.uid() is null or public.current_workspace_role() is distinct from 'owner' then
    raise exception 'Only the workspace owner can normalize order numbers.'
      using errcode = '42501';
  end if;

  drop table if exists pg_temp.order_number_migration_map;
  create temporary table order_number_migration_map (
    old_id text primary key,
    new_id text not null,
    staging_id text not null unique,
    location_id text not null
  ) on commit drop;

  insert into pg_temp.order_number_migration_map (old_id, new_id, staging_id, location_id)
  with branch_prefixes(location_id, prefix) as (
    values
      ('warehouse-200', 'WH2'),
      ('warehouse-150', 'WH1'),
      ('main-branch-store', 'MBS'),
      ('jjr-store', 'JJS'),
      ('idc-store', 'IDS'),
      ('nh-store', 'NHS'),
      ('dum-store', 'DMS'),
      ('borama-store', 'BRS'),
      ('elec-store', 'ELS')
  ),
  bases as (
    select branch.location_id,
      branch.prefix,
      greatest(
        coalesce((
          select max((regexp_match(order_record.id, '^' || branch.prefix || '-([0-9]+)$'))[1]::bigint)
          from public.orders order_record
        ), 0),
        coalesce((
          select sequence.next_number
          from public.workspace_order_sequences sequence
          where sequence.location_id = branch.location_id
        ), 0)
      ) as base_number
    from branch_prefixes branch
  ),
  legacy as (
    select order_record.id,
      order_record.location_id,
      row_number() over (
        partition by order_record.location_id
        order by
          case
            when coalesce(order_record.data->>'createdAt', '') ~ '^[0-9]+([.][0-9]+)?$'
              then (order_record.data->>'createdAt')::numeric
          else 0
        end,
        order_record.id
      ) as row_number
    from public.orders order_record
    join bases base on base.location_id = order_record.location_id
    where order_record.id !~ ('^' || base.prefix || '-[0-9]+$')
  )
  select legacy.id,
    base.prefix || '-' || lpad((base.base_number + legacy.row_number)::text, 3, '0'),
    '__order_number_migration__' || md5(legacy.id || clock_timestamp()::text || random()::text),
    legacy.location_id
  from legacy
  join bases base on base.location_id = legacy.location_id;

  select count(*)::integer
  into renamed_count
  from pg_temp.order_number_migration_map;

  insert into public.workspace_order_number_aliases (old_id, new_id, location_id)
  select old_id, new_id, location_id
  from pg_temp.order_number_migration_map
  on conflict (old_id) do update
  set new_id = excluded.new_id,
      location_id = excluded.location_id;

  update public.orders as order_record
  set id = order_map.staging_id,
      data = jsonb_set(order_record.data, '{id}', to_jsonb(order_map.staging_id), true),
      updated_at = now()
  from pg_temp.order_number_migration_map order_map
  where order_record.id = order_map.old_id;

  update public.orders as order_record
  set id = order_map.new_id,
      data = jsonb_set(order_record.data, '{id}', to_jsonb(order_map.new_id), true),
      updated_at = now()
  from pg_temp.order_number_migration_map order_map
  where order_record.id = order_map.staging_id;

  update public.orders as order_record
  set data = jsonb_set(order_record.data, '{id}', to_jsonb(order_record.id), true),
      updated_at = now()
  where order_record.location_id is not null
    and order_record.data->>'id' is distinct from order_record.id;

  insert into public.workspace_order_sequences as order_sequence (location_id, next_number)
  with branch_prefixes(location_id, prefix) as (
    values
      ('warehouse-200', 'WH2'),
      ('warehouse-150', 'WH1'),
      ('main-branch-store', 'MBS'),
      ('jjr-store', 'JJS'),
      ('idc-store', 'IDS'),
      ('nh-store', 'NHS'),
      ('dum-store', 'DMS'),
      ('borama-store', 'BRS'),
      ('elec-store', 'ELS')
  )
  select branch.location_id,
    coalesce(max((regexp_match(order_record.id, '^' || branch.prefix || '-([0-9]+)$'))[1]::bigint), 0)
  from branch_prefixes branch
  left join public.orders order_record on order_record.location_id = branch.location_id
  group by branch.location_id
  on conflict (location_id) do update
  set next_number = greatest(order_sequence.next_number, excluded.next_number);

  insert into public.workspace_order_number_migrations (migration_key)
  values ('branch-prefix-sequence-v1')
  on conflict (migration_key) do update
  set completed_at = now();

  select count(*)::integer
  into unassigned_count
  from public.orders
  where location_id is null;

  select coalesce(jsonb_object_agg(alias.old_id, alias.new_id), '{}'::jsonb)
  into known_id_map
  from public.workspace_order_number_aliases alias
  where p_known_old_ids is not null
    and alias.old_id = any(p_known_old_ids);

  return jsonb_build_object(
    'renamedCount', renamed_count,
    'unassignedCount', unassigned_count,
    'idMap', known_id_map
  );
end
$$;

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

create or replace function public.allocate_order_numbers(p_location_id text, p_count integer default 1)
returns bigint[]
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  actor_role text;
  actor_location_id text;
  branch_prefix text;
  current_max bigint;
  allocated_through bigint;
  allocated_numbers bigint[];
begin
  if auth.uid() is null then
    raise exception 'Sign in before creating an order number.'
      using errcode = '42501';
  end if;

  select role, location_id
  into actor_role, actor_location_id
  from public.workspace_user_roles
  where user_id = auth.uid();

  if actor_role is null or actor_role not in ('owner', 'admin', 'staff') then
    raise exception 'This account cannot create orders.'
      using errcode = '42501';
  end if;

  if actor_role <> 'owner' and actor_location_id is distinct from p_location_id then
    raise exception 'Orders can only be created for the assigned branch.'
      using errcode = '42501';
  end if;

  branch_prefix := case p_location_id
    when 'warehouse-200' then 'WH2'
    when 'warehouse-150' then 'WH1'
    when 'main-branch-store' then 'MBS'
    when 'jjr-store' then 'JJS'
    when 'idc-store' then 'IDS'
    when 'nh-store' then 'NHS'
    when 'dum-store' then 'DMS'
    when 'borama-store' then 'BRS'
    when 'elec-store' then 'ELS'
    else null
  end;
  if branch_prefix is null or not exists (
    select 1 from public.workspace_locations where id = p_location_id
  ) then
    raise exception 'Choose a valid branch for this order.'
      using errcode = '22023';
  end if;

  if p_count is null or p_count < 1 or p_count > 10000 then
    raise exception 'The number of order numbers requested is invalid.'
      using errcode = '22023';
  end if;

  if not exists (
    select 1 from public.workspace_order_number_migrations
    where migration_key = 'branch-prefix-sequence-v1'
  ) then
    raise exception 'The workspace owner must first apply the order-number migration.'
      using errcode = '55000';
  end if;

  select coalesce(max((regexp_match(id, '^' || branch_prefix || '-([0-9]+)$'))[1]::bigint), 0)
  into current_max
  from public.orders
  where location_id = p_location_id;

  insert into public.workspace_order_sequences as order_sequence (location_id, next_number)
  values (p_location_id, current_max + p_count)
  on conflict (location_id) do update
  set next_number = greatest(order_sequence.next_number, current_max) + p_count
  returning next_number into allocated_through;

  select array_agg(number_value order by number_value)
  into allocated_numbers
  from generate_series(allocated_through - p_count + 1, allocated_through) as numbers(number_value);

  return allocated_numbers;
end
$$;

create or replace function public.resolve_order_number_aliases(p_known_old_ids text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  actor_role text;
  actor_location_id text;
  known_id_map jsonb;
begin
  if auth.uid() is null then
    raise exception 'Sign in before resolving order numbers.'
      using errcode = '42501';
  end if;

  select role, location_id
  into actor_role, actor_location_id
  from public.workspace_user_roles
  where user_id = auth.uid();

  if actor_role is null or actor_role not in ('owner', 'admin', 'staff') then
    raise exception 'This account cannot resolve order numbers.'
      using errcode = '42501';
  end if;

  select coalesce(jsonb_object_agg(alias.old_id, alias.new_id), '{}'::jsonb)
  into known_id_map
  from public.workspace_order_number_aliases alias
  where p_known_old_ids is not null
    and alias.old_id = any(p_known_old_ids)
    and (actor_role = 'owner' or alias.location_id = actor_location_id);

  return known_id_map;
end
$$;

revoke all on function public.normalize_saved_order_numbers(text[]) from public, anon;
revoke all on function public.normalize_saved_order_numbers_once(text[]) from public, anon;
revoke all on function public.allocate_order_numbers(text, integer) from public, anon;
revoke all on function public.resolve_order_number_aliases(text[]) from public, anon;
grant execute on function public.normalize_saved_order_numbers(text[]) to authenticated;
grant execute on function public.normalize_saved_order_numbers_once(text[]) to authenticated;
grant execute on function public.allocate_order_numbers(text, integer) to authenticated;
grant execute on function public.resolve_order_number_aliases(text[]) to authenticated;

drop policy if exists "Authenticated workspace access" on public.orders;
drop policy if exists "Workspace staff can manage orders" on public.orders;
drop policy if exists "Drivers can read assigned orders" on public.orders;
create policy "Workspace staff can manage orders"
  on public.orders
  for all
  to authenticated
  using (
    (select public.current_workspace_role()) in ('owner', 'admin')
    or (
      (select public.current_workspace_role()) = 'staff'
      and location_id = (select public.current_workspace_location_id())
    )
  )
  with check (
    (select public.current_workspace_role()) in ('owner', 'admin')
    or (
      (select public.current_workspace_role()) = 'staff'
      and location_id = (select public.current_workspace_location_id())
    )
  );

create policy "Drivers can read assigned orders"
  on public.orders
  for select
  to authenticated
  using (
    (select public.current_workspace_role()) = 'driver'
    and (select public.current_workspace_driver_key()) is not null
    and location_id = (select public.current_workspace_location_id())
    and (
      (
        regexp_replace(coalesce(data->>'driverPhone', ''), '[^0-9]', '', 'g') <> ''
        and regexp_replace(coalesce(data->>'driverPhone', ''), '[^0-9]', '', 'g')
          = regexp_replace((select public.current_workspace_driver_key()), '[^0-9]', '', 'g')
      )
      or (
        btrim(coalesce(data->>'driver', '')) <> ''
        and lower(btrim(data->>'driver'))
          = lower(btrim((select public.current_workspace_driver_name())))
      )
    )
  );

drop policy if exists "Authenticated workspace access" on public.drivers;
drop policy if exists "Workspace staff can manage drivers" on public.drivers;
drop policy if exists "Drivers can read their linked driver record" on public.drivers;
drop policy if exists "Workspace users can read shared drivers" on public.drivers;
drop policy if exists "Workspace staff can add shared drivers" on public.drivers;
drop policy if exists "Workspace owner can update shared drivers" on public.drivers;
drop policy if exists "Workspace owner can delete shared drivers" on public.drivers;
create policy "Workspace users can read shared drivers"
  on public.drivers
  for select
  to authenticated
  using (
    public.current_workspace_role() in ('owner', 'admin', 'staff')
  );
create policy "Workspace staff can add shared drivers"
  on public.drivers
  for insert
  to authenticated
  with check (
    public.current_workspace_role() in ('owner', 'admin', 'staff')
  );
create policy "Workspace owner can update shared drivers"
  on public.drivers
  for update
  to authenticated
  using (public.current_workspace_role() = 'owner')
  with check (public.current_workspace_role() = 'owner');
create policy "Workspace owner can delete shared drivers"
  on public.drivers
  for delete
  to authenticated
  using (public.current_workspace_role() = 'owner');

create policy "Drivers can read their linked driver record"
  on public.drivers
  for select
  to authenticated
  using (
    public.current_workspace_role() = 'driver'
    and public.current_workspace_driver_key() is not null
    and regexp_replace(coalesce(phone, ''), '[^0-9]', '', 'g') <> ''
    and regexp_replace(coalesce(phone, ''), '[^0-9]', '', 'g')
      = regexp_replace(public.current_workspace_driver_key(), '[^0-9]', '', 'g')
  );

drop policy if exists "Authenticated workspace access" on public.returned_tile_records;
drop policy if exists "Workspace staff can manage returned tiles" on public.returned_tile_records;
create policy "Workspace staff can manage returned tiles"
  on public.returned_tile_records
  for all
  to authenticated
  using (
    public.current_workspace_role() = 'owner'
    or (
      public.current_workspace_role() in ('admin', 'staff')
      and public.can_access_workspace_location(location_id)
    )
  )
  with check (
    public.current_workspace_role() = 'owner'
    or (
      public.current_workspace_role() in ('admin', 'staff')
      and public.can_access_workspace_location(location_id)
    )
  );

drop policy if exists "Authenticated workspace access" on public.workspace_catalog;
drop policy if exists "Workspace staff can manage the catalog" on public.workspace_catalog;
create policy "Workspace staff can manage the catalog"
  on public.workspace_catalog
  for all
  to authenticated
  using (
    public.current_workspace_role() = 'owner'
    or (
      public.current_workspace_role() in ('admin', 'staff')
      and public.can_access_workspace_location(location_id)
    )
  )
  with check (
    public.current_workspace_role() = 'owner'
    or (
      public.current_workspace_role() in ('admin', 'staff')
      and public.can_access_workspace_location(location_id)
    )
  );

grant select, insert, update, delete on public.orders to authenticated;
grant select, insert, update, delete on public.drivers to authenticated;
grant select, insert, update, delete on public.returned_tile_records to authenticated;
grant select, insert, update, delete on public.workspace_catalog to authenticated;
grant select on public.workspace_user_roles to authenticated;
alter table public.workspace_locations enable row level security;
grant select on public.workspace_locations to authenticated;
drop policy if exists "Authenticated users can read locations" on public.workspace_locations;
create policy "Authenticated users can read locations"
  on public.workspace_locations
  for select
  to authenticated
  using (public.current_workspace_role() in ('owner', 'admin', 'staff', 'driver'));

create or replace function public.is_workspace_approval_admin()
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  caller_role text;
begin
  if auth.role() = 'service_role' then
    return true;
  end if;
  select role into caller_role
  from public.workspace_user_roles
  where user_id = auth.uid();
  return caller_role in ('owner', 'admin');
end;
$$;

create or replace function public.enforce_workflow_approval_permissions()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  previous_request jsonb;
  next_request jsonb;
  previous_requests jsonb;
  next_requests jsonb;
begin
  if public.is_workspace_approval_admin() then
    return new;
  end if;

  if tg_table_name = 'orders' then
    if tg_op = 'INSERT' then
      if coalesce(new.data->>'approvalStatus', '') in ('approved', 'rejected') then
        raise exception 'Only a workspace admin can decide order approvals.';
      end if;
      if coalesce(new.data->>'deliveryConfirmationStatus', '') in ('pending', 'approved', 'rejected') then
        raise exception 'Only the assigned driver and workspace admins can manage delivery confirmations.';
      end if;
      if new.data->>'approvalStatus' = 'pending'
        and new.data->>'approvalRequestedById' is distinct from auth.uid()::text then
        raise exception 'Staff can only submit their own order approval requests.';
      end if;
      return new;
    end if;

    if old.data->>'approvalStatus' = 'pending'
      and (
        old.data->>'approvalRequestedById' is distinct from new.data->>'approvalRequestedById'
        or old.data->>'approvalRequestedAt' is distinct from new.data->>'approvalRequestedAt'
      ) then
      raise exception 'Staff cannot change the requester of a pending order approval.';
    end if;
    if old.data->>'approvalStatus' is distinct from new.data->>'approvalStatus' then
      if old.data->>'approvalStatus' = 'pending'
        or new.data->>'approvalStatus' in ('approved', 'rejected')
        or old.data->>'approvalStatus' = 'approved' then
        raise exception 'Only a workspace admin can decide order approvals.';
      end if;
      if new.data->>'approvalStatus' = 'pending'
        and new.data->>'approvalRequestedById' is distinct from auth.uid()::text then
        raise exception 'Staff can only submit their own order approval requests.';
      end if;
    end if;
    if jsonb_build_object(
      'deliveryConfirmationStatus', new.data->'deliveryConfirmationStatus',
      'deliveryConfirmationRequestedBy', new.data->'deliveryConfirmationRequestedBy',
      'deliveryConfirmationRequestedById', new.data->'deliveryConfirmationRequestedById',
      'deliveryConfirmationRequestedAt', new.data->'deliveryConfirmationRequestedAt',
      'deliveryConfirmationDecidedBy', new.data->'deliveryConfirmationDecidedBy',
      'deliveryConfirmationDecidedAt', new.data->'deliveryConfirmationDecidedAt',
      'deliveredTo', new.data->'deliveredTo',
      'deliveredToPhone', new.data->'deliveredToPhone',
      'deliveryNote', new.data->'deliveryNote',
      'deliveredAt', new.data->'deliveredAt',
      'takenAt', new.data->'takenAt'
    ) is distinct from jsonb_build_object(
      'deliveryConfirmationStatus', old.data->'deliveryConfirmationStatus',
      'deliveryConfirmationRequestedBy', old.data->'deliveryConfirmationRequestedBy',
      'deliveryConfirmationRequestedById', old.data->'deliveryConfirmationRequestedById',
      'deliveryConfirmationRequestedAt', old.data->'deliveryConfirmationRequestedAt',
      'deliveryConfirmationDecidedBy', old.data->'deliveryConfirmationDecidedBy',
      'deliveryConfirmationDecidedAt', old.data->'deliveryConfirmationDecidedAt',
      'deliveredTo', old.data->'deliveredTo',
      'deliveredToPhone', old.data->'deliveredToPhone',
      'deliveryNote', old.data->'deliveryNote',
      'deliveredAt', old.data->'deliveredAt',
      'takenAt', old.data->'takenAt'
    ) then
      raise exception 'Only the assigned driver and workspace admins can manage delivery confirmations.';
    end if;
    return new;
  end if;

  next_requests := coalesce(new.data->'catalogApprovals', '[]'::jsonb);
  if tg_op = 'INSERT' then
    for next_request in select value from jsonb_array_elements(next_requests)
    loop
      if next_request->>'status' <> 'pending'
        or next_request->>'requestedById' is distinct from auth.uid()::text then
        raise exception 'Staff can only submit their own pending stock approval requests.';
      end if;
    end loop;
    return new;
  end if;

  previous_requests := coalesce(old.data->'catalogApprovals', '[]'::jsonb);

  for previous_request in select value from jsonb_array_elements(previous_requests)
  loop
    if not exists (
      select 1
      from jsonb_array_elements(next_requests) as candidate(value)
      where candidate.value = previous_request
    ) then
      raise exception 'Only a workspace admin can change or remove stock approval requests.';
    end if;
  end loop;

  for next_request in select value from jsonb_array_elements(next_requests)
  loop
    if not exists (
      select 1
      from jsonb_array_elements(previous_requests) as candidate(value)
      where candidate.value = next_request
    ) and (
      next_request->>'status' <> 'pending'
      or next_request->>'requestedById' is distinct from auth.uid()::text
    ) then
      raise exception 'Staff can only submit their own pending stock approval requests.';
    end if;
  end loop;
  return new;
end;
$$;

revoke all on function public.is_workspace_approval_admin() from public, anon, authenticated;
revoke all on function public.enforce_workflow_approval_permissions() from public, anon, authenticated;

drop trigger if exists orders_workflow_approval_permissions on public.orders;
create trigger orders_workflow_approval_permissions
  before insert or update on public.orders
  for each row execute function public.enforce_workflow_approval_permissions();

drop trigger if exists catalog_workflow_approval_permissions on public.workspace_catalog;
create trigger catalog_workflow_approval_permissions
  before insert or update on public.workspace_catalog
  for each row execute function public.enforce_workflow_approval_permissions();

drop policy if exists "Users can read their own workspace role" on public.workspace_user_roles;
create policy "Users can read their own workspace role"
  on public.workspace_user_roles
  for select
  to authenticated
  using (auth.uid() = user_id);

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'profile-photos',
  'profile-photos',
  true,
  2097152,
  array['image/png', 'image/jpeg', 'image/webp']
)
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Users can upload their own profile photo" on storage.objects;
create policy "Users can upload their own profile photo"
  on storage.objects
  for insert
  to authenticated
  with check (
    bucket_id = 'profile-photos'
    and public.current_workspace_role() in ('owner', 'admin', 'staff', 'driver')
    and (storage.foldername(name))[1] = auth.uid()::text
  );

drop policy if exists "Users can read their own profile photo" on storage.objects;
create policy "Users can read their own profile photo"
  on storage.objects
  for select
  to authenticated
  using (
    bucket_id = 'profile-photos'
    and public.current_workspace_role() in ('owner', 'admin', 'staff', 'driver')
    and (storage.foldername(name))[1] = auth.uid()::text
  );

drop policy if exists "Users can update their own profile photo" on storage.objects;
create policy "Users can update their own profile photo"
  on storage.objects
  for update
  to authenticated
  using (
    bucket_id = 'profile-photos'
    and public.current_workspace_role() in ('owner', 'admin', 'staff', 'driver')
    and (storage.foldername(name))[1] = auth.uid()::text
  )
  with check (
    bucket_id = 'profile-photos'
    and public.current_workspace_role() in ('owner', 'admin', 'staff', 'driver')
    and (storage.foldername(name))[1] = auth.uid()::text
  );

insert into public.workspace_user_roles (user_id, role)
select id, 'owner'
from auth.users
where lower(email) = 'engahmedgurey@gmail.com'
on conflict (user_id) do update
set role = 'owner',
    driver_key = null,
    location_id = null,
    updated_at = now();

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'orders'
  ) then
    alter publication supabase_realtime add table public.orders;
  end if;
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'drivers'
  ) then
    alter publication supabase_realtime add table public.drivers;
  end if;
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'returned_tile_records'
  ) then
    alter publication supabase_realtime add table public.returned_tile_records;
  end if;
  if not exists (
    select 1 from pg_publication_tables
      where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'workspace_catalog'
  ) then
    alter publication supabase_realtime add table public.workspace_catalog;
  end if;
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'workspace_messages'
  ) then
    alter publication supabase_realtime add table public.workspace_messages;
  end if;
end
$$;
