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
      and regexp_replace(coalesce(signed_in_role.driver_key, ''), '[^0-9]', '', 'g') <> ''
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
    left join signed_in_drivers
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
  left join ranked_drivers as ranked on current_driver.phone_digits = ranked.phone_digits;
$$;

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

revoke all on function public.get_current_driver_delivery_rank(integer) from public, anon, authenticated;
revoke all on function public.get_current_driver_delivery_rank() from public, anon, authenticated;
grant execute on function public.get_current_driver_delivery_rank(integer) to authenticated;
grant execute on function public.get_current_driver_delivery_rank() to authenticated;

notify pgrst, 'reload schema';
