CREATE OR REPLACE FUNCTION public.find_nearby_drivers(p_ride_id uuid, p_pickup_ewkt text, p_pincode_id bigint, p_vehicle_category_id bigint, p_radius_m integer, p_limit integer DEFAULT 25)
 RETURNS TABLE(driver_id uuid, distance_m numeric, geohash_7 text, location_recorded_at timestamp with time zone)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_pickup extensions.geography;
  v_location_max_age integer;
  v_business_model text;
begin
  if p_radius_m is null or p_radius_m<100 or p_radius_m>100000 then
    raise exception 'Invalid search radius' using errcode='22023';
  end if;
  if p_vehicle_category_id is null or p_pincode_id is null or p_ride_id is null then
    raise exception 'Ride, pincode and vehicle category are required' using errcode='22023';
  end if;
  v_pickup:=extensions.st_geogfromtext(p_pickup_ewkt);

  select c.business_model into v_business_model
  from public.service_area_pincodes p
  join public.service_areas a on a.id=p.service_area_id and a.is_active
  join lateral (
    select cc.business_model from public.service_area_commercial_configs cc
    where cc.pincode_id=p.id and cc.is_active and cc.valid_from<=now()
      and (cc.valid_until is null or cc.valid_until>now())
    order by cc.valid_from desc limit 1
  ) c on true
  where p.id=p_pincode_id and p.is_active;
  if v_business_model is null then
    raise exception 'Pincode is inactive or has no current commercial configuration' using errcode='P0001';
  end if;

  select coalesce(dc.location_max_age_seconds,45) into v_location_max_age
  from (select 1) seed
  left join public.service_area_dispatch_configs dc on dc.pincode_id=p_pincode_id;

  return query
  select dp.user_id,
    extensions.st_distance(dl.location,v_pickup)::numeric,
    dl.geohash_7,
    dl.recorded_at
  from public.driver_profiles dp
  join public.driver_locations dl on dl.driver_id=dp.user_id
  join public.driver_service_pincodes dsp
    on dsp.driver_id=dp.user_id and dsp.pincode_id=p_pincode_id and dsp.status='active'
  where dp.verification_status='approved'
    and dp.vehicle_category_id=p_vehicle_category_id
    and (
      (dp.availability_status='online' and dp.active_pincode_id=p_pincode_id
        and dl.recorded_at>=now()-make_interval(secs=>v_location_max_age))
      or
      (dp.availability_status='offline' and dl.accuracy_m between 0 and 100
        and dl.recorded_at>=now()-interval '15 minutes')
    )
    and extensions.st_dwithin(dl.location,v_pickup,p_radius_m)
    and not exists (
      select 1 from public.rides r where r.driver_id=dp.user_id
        and r.status in ('accepted','driver_arriving','arrived','in_progress')
    )

    and not exists (
      select 1 from public.ride_chain_offers co where co.driver_id=dp.user_id
        and co.status in ('offered','preaccepted') and co.expires_at>now()
    )
    and not exists (
      select 1 from public.ride_offers previous
      where previous.ride_id=p_ride_id and previous.driver_id=dp.user_id
    )
    and (
      v_business_model='commission'
      or exists (
        select 1 from public.driver_subscriptions ds
        where ds.driver_id=dp.user_id and ds.pincode_id=p_pincode_id
          and ds.status='active' and ds.period_start<=now() and ds.period_end>now()
      )
    )
  order by (dp.availability_status='online') desc, extensions.st_distance(dl.location,v_pickup), dp.user_id
  limit greatest(1,least(coalesce(p_limit,25),100));
end;
$function$;

CREATE OR REPLACE FUNCTION public.create_ride_offer_batch(p_ride_id uuid, p_radius_m integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_ride public.rides%rowtype;
  v_context jsonb;
  v_batch_size integer;

  v_candidate record;
  v_created jsonb:='[]'::jsonb;
  v_count integer:=0;

begin
  select * into v_ride from public.rides where id=p_ride_id for update;
  if not found then raise exception 'Ride not found' using errcode='P0002'; end if;

  if v_ride.driver_id is not null then
    insert into public.ride_dispatch_attempts(ride_id,search_radius_m,offered_driver_count,result)
    values(p_ride_id,greatest(100,coalesce(p_radius_m,100)),0,'ride_assigned');
    return jsonb_build_object('status','ride_assigned','offers',v_created);
  end if;
  if v_ride.status not in ('requested','searching','offered') then
    insert into public.ride_dispatch_attempts(ride_id,search_radius_m,offered_driver_count,result)
    values(p_ride_id,greatest(100,coalesce(p_radius_m,100)),0,'ride_closed');
    return jsonb_build_object('status','ride_closed','offers',v_created);
  end if;

  if v_ride.created_at + interval '5 minutes' <= clock_timestamp() then
    return jsonb_build_object('status','ride_closed','offers',v_created);
  end if;
  select coalesce(dc.offer_batch_size,5) into v_batch_size
  from (select 1) seed
  left join public.service_area_dispatch_configs dc on dc.pincode_id=v_ride.pincode_id;

  v_context:=public.get_ride_dispatch_context(p_ride_id);
  update public.rides set status='searching' where id=p_ride_id and status='requested';

  for v_candidate in
    select * from public.find_nearby_drivers(
      p_ride_id,
      v_context->>'pickup_ewkt',
      v_ride.pincode_id,
      v_ride.vehicle_category_id,
      p_radius_m,
      v_batch_size
    )
  loop
    if not pg_try_advisory_xact_lock(hashtextextended(v_candidate.driver_id::text,9812)) then continue; end if;
    insert into public.ride_offers(ride_id,driver_id,status,offered_at,expires_at)
    values(p_ride_id,v_candidate.driver_id,'pending',now(),v_ride.created_at+interval '5 minutes')
    on conflict(ride_id,driver_id) do nothing;
    if found then
      v_count:=v_count+1;
      v_created:=v_created||jsonb_build_array(jsonb_build_object(
        'driver_id',v_candidate.driver_id,'distance_m',v_candidate.distance_m,
        'geohash_7',v_candidate.geohash_7,'expires_in_seconds',ceil(extract(epoch from v_ride.created_at+interval '5 minutes'-now()))
      ));
    end if;
  end loop;

  if v_count>0 then
    update public.rides set status='offered' where id=p_ride_id and driver_id is null;
    insert into public.ride_events(ride_id,event_type,previous_status,new_status,details)
    values(p_ride_id,'dispatch_offers_created','searching','offered',
      jsonb_build_object('radius_m',p_radius_m,'offer_count',v_count));
    insert into public.ride_dispatch_attempts(ride_id,search_radius_m,offered_driver_count,result)
    values(p_ride_id,p_radius_m,v_count,'offers_created');
  else
    insert into public.ride_dispatch_attempts(ride_id,search_radius_m,offered_driver_count,result)
    values(p_ride_id,p_radius_m,0,'no_drivers');
  end if;
  return jsonb_build_object('status',case when v_count>0 then 'offers_created' else 'no_drivers' end,'offers',v_created);
end;
$function$;

CREATE OR REPLACE FUNCTION public.advance_ride_search(p_ride_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  ride public.rides%rowtype;
  last_attempt public.ride_dispatch_attempts%rowtype;
  config jsonb;
  radius integer;
begin
  select * into ride from public.rides where id=p_ride_id for update skip locked;
  if not found or ride.driver_id is not null or ride.status not in ('requested','searching','offered') then
    return jsonb_build_object('status','not_needed');
  end if;
  -- Shared Auto followers inherit the lead ride's assignment.
  if ride.created_at>now()-interval '5 minutes' and ride.shared_auto_trip_id is not null and exists(
    select 1 from public.shared_auto_trips t
    where t.id=ride.shared_auto_trip_id and t.lead_ride_id is distinct from ride.id
  ) then
    return jsonb_build_object('status','not_needed');
  end if;
  if ride.created_at<=now()-interval '5 minutes' then
    update public.rides set status='no_driver_found' where id=ride.id;
    update public.ride_offers set status='withdrawn',responded_at=now()
      where ride_id=ride.id and status='pending';
    insert into public.ride_events(ride_id,event_type,previous_status,new_status,details)
    values(ride.id,'dispatch_timeout',ride.status,'no_driver_found',jsonb_build_object('search_limit_seconds',300));
    return jsonb_build_object('status','no_driver_found');
  end if;
  select * into last_attempt from public.ride_dispatch_attempts
  where ride_id=ride.id order by attempted_at desc limit 1;
  if last_attempt.attempted_at>now()-interval '8 seconds' and not exists(
    select 1 from public.driver_profiles d where d.active_pincode_id=ride.pincode_id
      and d.vehicle_category_id=ride.vehicle_category_id and d.availability_status='online'
      and d.last_manual_activity>last_attempt.attempted_at
  ) then
    return jsonb_build_object('status','waiting_for_dispatch');
  end if;
  config:=public.get_ride_dispatch_context(ride.id)->'dispatch';
  radius:=least(coalesce((config->>'max_radius_m')::integer,15000),
    coalesce(last_attempt.search_radius_m+coalesce((config->>'radius_step_m')::integer,2000),
      coalesce((config->>'initial_radius_m')::integer,2000)));
  return public.create_ride_offer_batch(ride.id,radius);
end;
$function$;

CREATE OR REPLACE FUNCTION public.accept_ride_offer(p_offer_id uuid, p_driver_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_offer public.ride_offers%rowtype;
  v_ride public.rides%rowtype;
  v_driver public.driver_profiles%rowtype;
  v_previous_status text;
  v_business_model text;
begin
  select * into v_offer from public.ride_offers where id=p_offer_id;
  if not found or v_offer.driver_id<>p_driver_id
     or v_offer.status<>'pending' or v_offer.expires_at<=clock_timestamp() then
    raise exception 'Ride offer is unavailable or expired' using errcode='P0001';
  end if;

  select * into v_ride from public.rides where id=v_offer.ride_id for update;
  if not found or v_ride.driver_id is not null
     or v_ride.status not in ('requested','searching','offered') then
    raise exception 'Ride has already been assigned or is no longer available' using errcode='P0001';
  end if;
  select * into v_offer from public.ride_offers where id=p_offer_id for update;
  if not found or v_offer.driver_id<>p_driver_id
     or v_offer.status<>'pending' or v_offer.expires_at<=clock_timestamp() then
    raise exception 'Ride offer is unavailable or expired' using errcode='P0001';
  end if;
  v_previous_status := v_ride.status;

  select * into v_driver from public.driver_profiles where user_id=p_driver_id for update;
  if not found or v_driver.verification_status<>'approved'
     or v_driver.availability_status not in ('online','offline')
     or v_driver.vehicle_category_id<>v_ride.vehicle_category_id
     or (v_driver.availability_status='online'
         and v_driver.active_pincode_id is distinct from v_ride.pincode_id)
     or not exists (
       select 1 from public.driver_service_pincodes dsp
       where dsp.driver_id=p_driver_id and dsp.pincode_id=v_ride.pincode_id
         and dsp.status='active'
     ) then
    raise exception 'Driver is not eligible for this ride' using errcode='P0001';
  end if;

  if exists (
    select 1 from public.rides r
    where r.driver_id=p_driver_id
      and r.status in ('accepted','driver_arriving','arrived','in_progress')
  ) then
    raise exception 'Driver already has an active ride' using errcode='P0001';
  end if;

  v_business_model := v_ride.commercial_model_snapshot;
  if v_business_model is null and v_ride.commercial_config_id is not null then
    select cc.business_model into v_business_model
    from public.service_area_commercial_configs cc
    where cc.id=v_ride.commercial_config_id;
  end if;

  if v_business_model in ('subscription','hybrid') and not exists (
    select 1 from public.driver_subscriptions ds
    where ds.driver_id=p_driver_id and ds.pincode_id=v_ride.pincode_id
      and ds.status='active' and ds.period_start<=now() and ds.period_end>now()
  ) then
    raise exception 'Driver subscription is not active for this service pincode' using errcode='P0001';
  end if;

  if not exists (
    select 1 from public.driver_locations l
    join public.service_area_pincodes p on p.id=v_ride.pincode_id and p.is_active
    join public.service_areas a on a.id=p.service_area_id and a.is_active
    join public.service_area_pincode_vehicles pv on pv.pincode_id=p.id and pv.is_enabled
      and pv.vehicle_category_id=v_ride.vehicle_category_id
    join public.vehicle_categories c on c.id=pv.vehicle_category_id and c.is_active
    left join public.service_area_dispatch_configs dc on dc.pincode_id=p.id
    where l.driver_id=p_driver_id and l.recorded_at>=now()-interval '15 minutes'
      and (v_driver.availability_status='online' or l.accuracy_m between 0 and 100)
      and extensions.st_dwithin(l.location,v_ride.pickup_location,coalesce(dc.max_radius_m,15000))
  ) then raise exception 'Driver or pickup area is no longer eligible'; end if;
  if v_ride.created_at+interval '5 minutes' <= clock_timestamp()
     or v_offer.expires_at<=clock_timestamp() then
    raise exception 'Ride search ended' using errcode='P0001';
  end if;

  update public.rides
  set driver_id=p_driver_id,status='accepted',accepted_at=now()
  where id=v_ride.id and driver_id is null
  returning * into v_ride;

  if v_ride.driver_id is distinct from p_driver_id then
    raise exception 'Ride assignment lost a concurrency race' using errcode='40001';
  end if;

  update public.ride_offers
  set status=case when id=p_offer_id then 'accepted' else 'withdrawn' end,
      responded_at=now()
  where ride_id=v_ride.id and status='pending';

  update public.driver_profiles
  set availability_status='busy',active_pincode_id=v_ride.pincode_id
  where user_id=p_driver_id;

  insert into public.ride_events(ride_id,actor_user_id,event_type,previous_status,new_status)
  values(v_ride.id,p_driver_id,'driver_accepted',v_previous_status,'accepted');

  return jsonb_build_object('ride_id',v_ride.id,'driver_id',p_driver_id,'status','accepted');
end;
$function$;

CREATE OR REPLACE FUNCTION public.create_ride_chain_offer_batch(p_next_ride_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_next public.rides%rowtype;
  v_dispatch public.service_area_dispatch_configs%rowtype;
  v_candidate record;
  v_created jsonb := '[]'::jsonb;
  v_count integer := 0;
  v_batch_size integer;
  v_ttl integer;
begin
  select * into v_next from public.rides where id=p_next_ride_id for update;
  if not found or v_next.created_at+interval '5 minutes'<=clock_timestamp() or v_next.driver_id is not null
     or v_next.status not in ('requested','searching','offered') then
    return jsonb_build_object('status','ride_unavailable','offers',v_created);
  end if;

  select * into v_dispatch from public.service_area_dispatch_configs where pincode_id=v_next.pincode_id;
  v_batch_size:=coalesce(v_dispatch.offer_batch_size,5);
  v_ttl:=ceil(extract(epoch from v_next.created_at+interval '5 minutes'-now()));

  for v_candidate in
    select candidates.* from public.find_ride_chain_candidates(p_next_ride_id) candidates
    where not exists (
      select 1 from public.ride_chain_offers previous
      where previous.next_ride_id=p_next_ride_id and previous.driver_id=candidates.driver_id
    )
    order by candidates.estimated_seconds_to_destination nulls last,
      candidates.distance_to_next_pickup_m
    limit v_batch_size
  loop
    insert into public.ride_chain_offers(
      next_ride_id,current_ride_id,driver_id,status,
      estimated_remaining_distance_m,distance_from_current_destination_m,
      estimated_seconds_to_destination,offered_at,expires_at
    )
    values(
      p_next_ride_id,v_candidate.current_ride_id,v_candidate.driver_id,'offered',
      v_candidate.remaining_distance_m,
      v_candidate.distance_to_next_pickup_m,
      v_candidate.estimated_seconds_to_destination,
      now(),v_next.created_at+interval '5 minutes'
    )
    on conflict(next_ride_id,driver_id) do nothing;
    if found then
      v_count:=v_count+1;
      v_created:=v_created || jsonb_build_array(jsonb_build_object(
        'driver_id',v_candidate.driver_id,
        'current_ride_id',v_candidate.current_ride_id,
        'distance_to_pickup_m',v_candidate.distance_to_next_pickup_m,
        'estimated_seconds_to_destination',v_candidate.estimated_seconds_to_destination,
        'expires_in_seconds',v_ttl
      ));
    end if;
  end loop;

  return jsonb_build_object('status',case when v_count>0 then 'offers_created' else 'no_candidates' end,'offers',v_created);
end;
$function$;

create function public.book_with_pin(p_customer_id uuid, p_pincode text, p_vehicle_category_id bigint, p_pickup_longitude double precision, p_pickup_latitude double precision, p_destination_longitude double precision, p_destination_latitude double precision, p_pickup_address text, p_destination_address text, p_distance_m integer, p_duration_s integer, p_estimated_fare numeric, p_fare_breakdown jsonb, p_booking_idempotency_key text, p_pin text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  result jsonb;
  saved text;
begin
  if p_pin is null or p_pin !~ '^[0-9]{4}$' then raise exception 'Invalid pickup PIN'; end if;
  result:=public.create_ride_booking(p_customer_id,
    p_pincode,
    p_vehicle_category_id,
    p_pickup_longitude,
    p_pickup_latitude,
    p_destination_longitude,
    p_destination_latitude,
    p_pickup_address,
    p_destination_address,
    p_distance_m,
    p_duration_s,
    p_estimated_fare,
    p_fare_breakdown,
    p_booking_idempotency_key,
    encode(extensions.digest(p_pin,'sha256'),'hex'));
  if (result->>'created')::boolean then
    insert into public.ride_pickup_pin_secrets(ride_id,customer_id,pickup_pin)
      values((result->'ride'->>'id')::uuid,p_customer_id,p_pin);
  end if;
  select pickup_pin into saved from public.ride_pickup_pin_secrets
    where ride_id=(result->'ride'->>'id')::uuid and customer_id=p_customer_id;
  return result || jsonb_build_object('pickup_pin',saved);
end;
$$;
revoke all on function public.book_with_pin from public,anon,authenticated;
grant execute on function public.book_with_pin to service_role;

-- Reserve each notification once, even when a booking and the worker race.
create table dispatch_private.sent_offers (
  offer_id uuid primary key,
  expires_at timestamptz not null
);
revoke all on dispatch_private.sent_offers from public,anon,authenticated;
create function public.claim_offer_pushes(p_ride_id uuid,p_chain boolean)
returns table(id uuid,driver_id uuid,expires_at timestamptz)
language sql security definer set search_path='' as $$
 with candidates as (
   select o.id,o.driver_id,o.expires_at from public.ride_offers o
   where not p_chain and o.ride_id=p_ride_id and o.status='pending' and o.expires_at>now()
   union all
   select c.id,c.driver_id,c.expires_at from public.ride_chain_offers c
   where p_chain and c.next_ride_id=p_ride_id and c.status='offered' and c.expires_at>now()
 ), claimed as (
   insert into dispatch_private.sent_offers select c.id,c.expires_at from candidates c
   on conflict do nothing returning offer_id
 )
 select c.* from candidates c join claimed s on s.offer_id=c.id;
$$;
revoke all on function public.claim_offer_pushes from public,anon,authenticated;
grant execute on function public.claim_offer_pushes to service_role;

create function dispatch_private.withdraw_closed() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  update public.ride_offers set status='withdrawn',responded_at=now()
    where ride_id=new.id and status='pending' and driver_id is distinct from new.driver_id;
  update public.ride_chain_offers set status='withdrawn'
    where next_ride_id=new.id and status in ('offered','preaccepted') and driver_id is distinct from new.driver_id;
  return new;
end;
$$;
create trigger withdraw_closed after update of status on public.rides for each row
when (old.status in ('requested','offered','searching') and new.status not in ('requested','offered','searching'))
execute function dispatch_private.withdraw_closed();

alter table public.driver_profiles add column last_manual_activity timestamptz not null default now();
create index online_driver_idle_idx on public.driver_profiles(last_manual_activity) where availability_status='online';
create function dispatch_private.online_change() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  new.last_manual_activity:=now();
  begin
    perform dispatch_private.enqueue();
  exception when others then
    raise warning 'Dispatch wakeup failed (%), retry on scheduled tick',sqlstate;
  end;
  return new;
end;
$$;
create trigger driver_online before update of availability_status on public.driver_profiles for each row
when (new.availability_status='online' and old.availability_status is distinct from new.availability_status)
execute function dispatch_private.online_change();

create function public.record_driver_interaction() returns void
language sql security definer set search_path='' as $$
 update public.driver_profiles set last_manual_activity=now()
 where user_id=auth.uid() and availability_status='online'
 and last_manual_activity between now()-interval '60 minutes' and now()-interval '10 seconds';
$$;
revoke all on function public.record_driver_interaction from public,anon;
grant execute on function public.record_driver_interaction to authenticated;

create function dispatch_private.tick() returns void language plpgsql security definer set search_path='' as $$
declare pending record;
begin
  delete from dispatch_private.sent_offers where expires_at<=now();
  update public.driver_profiles d set availability_status='offline',active_pincode_id=null
    where availability_status='online' and last_manual_activity<=now()-interval '60 minutes'
    and not exists(select 1 from public.rides r where r.driver_id=d.user_id
      and r.status in ('accepted','driver_arriving','arrived','in_progress'));
  for pending in select id from public.rides where driver_id is null and status in ('requested','searching','offered')
    and created_at<=now()-interval '5 minutes' for update skip locked
  loop
    perform public.advance_ride_search(pending.id);
  end loop;
  perform dispatch_private.enqueue();
end;
$$;
select cron.schedule('alvzyo-ride-search','10 seconds','select dispatch_private.tick();');

alter publication supabase_realtime add table public.ride_support_tickets, public.ride_support_messages;

-- Require the authenticated role even on older clients using upsert.
create function dispatch_private.validate_device() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if not exists(select 1 from public.user_roles r where r.user_id=new.user_id and r.role::text=new.app_role)
    then raise exception 'App role is not registered' using errcode='42501'; end if;
  new.last_seen_at:=now();
  new.updated_at:=now();
  return new;
end;
$$;
alter table public.device_push_tokens add column target_kind text not null default 'token'
  check (target_kind in ('token','fid'));
create trigger validate_device before insert or update of token,user_id,app_role,target_kind on public.device_push_tokens
for each row execute function dispatch_private.validate_device();

alter table public.service_area_pincodes add column archived_at timestamptz,
  add constraint archived_inactive check (archived_at is null or not is_active);

-- The caller verifies admin membership. Keep account lookup service-only.
create function public.resolve_push_recipients(p_identifiers text[],p_role text,p_availability text,p_pincodes text[])
returns table(user_id uuid) language sql stable security invoker set search_path='' as $$
  with selected as (
    select u.id from unnest(p_identifiers) i(value) join auth.users u on u.email=lower(i.value)
    union
    select p.id from unnest(p_identifiers) i(value) join public.profiles p on p.phone_e164=i.value
    union
    select p.id from public.profiles p where p.id=any(array(
      select value::uuid from unnest(p_identifiers) i(value)
      where value ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'))
  ), targets as (
    select s.id from selected s where p_identifiers is not null
    union all
    select distinct d.user_id from public.device_push_tokens d
    where p_identifiers is null and (p_role='all' or d.app_role=p_role)
  )
  select t.id from targets t join public.profiles p on p.id=t.id and p.account_status='active'
  where (p_role='all' or exists(select 1 from public.user_roles r where r.user_id=t.id and r.role::text=p_role))
    and (p_availability='any' or exists(select 1 from public.driver_profiles d where d.user_id=t.id and d.availability_status=p_availability))
    and (cardinality(p_pincodes)=0 or exists(
      select 1 from public.driver_service_pincodes ds join public.service_area_pincodes pin on pin.id=ds.pincode_id
      where ds.driver_id=t.id and ds.status='active' and pin.is_active and pin.pincode=any(p_pincodes)))
  order by t.id limit 101;
$$;
revoke all on function public.resolve_push_recipients from public,anon,authenticated;
grant execute on function public.resolve_push_recipients to service_role;

create function public.start_driver_session(p_driver_id uuid,p_longitude double precision,
  p_latitude double precision,p_accuracy_m numeric,p_postcode text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  result jsonb;
begin
  -- Record the manual fix in the transaction that wakes dispatch.
  perform public.record_offline_dispatch_location(p_driver_id,p_latitude,p_longitude,p_accuracy_m,now());
  result:=public.set_driver_availability_by_location(p_driver_id,p_longitude,p_latitude,p_accuracy_m,true);
  if result->>'serviceable'='false' and p_postcode ~ '^[1-9][0-9]{5}$' and exists(
    select 1 from public.service_area_pincodes p where p.pincode=p_postcode
    and p.is_active and p.boundary is null
  ) then
    -- This RPC requires an existing active driver/pincode approval.
    result:=public.set_driver_availability(p_driver_id,p_postcode,true)
      || '{"serviceable":true,"online":true}'::jsonb;
  end if;
  return result;
end;
$$;
revoke all on function public.start_driver_session from public,anon,authenticated;
grant execute on function public.start_driver_session to service_role;

-- Store only the last acknowledged announcement per installation.
alter table public.device_push_tokens add column last_receipt uuid;
create function public.acknowledge_announcement(p_device uuid,p_receipt uuid)
returns void language sql security invoker set search_path='' as $$
  update public.device_push_tokens set last_receipt=p_receipt
    where id=p_device and user_id=auth.uid() and last_receipt is distinct from p_receipt;
$$;
revoke all on function public.acknowledge_announcement from public,anon;
grant execute on function public.acknowledge_announcement to authenticated;
