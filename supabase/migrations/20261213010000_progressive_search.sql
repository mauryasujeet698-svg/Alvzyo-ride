-- Elapsed time, never the state of another offer, determines the search area.
create table dispatch_private.search_stages (
  after_seconds integer primary key check (after_seconds between 0 and 299),
  radius_m integer not null unique check (radius_m between 100 and 15000),
  long_only boolean not null,
  check (long_only or radius_m<=10000)
);
revoke all on dispatch_private.search_stages from public,anon,authenticated;
insert into dispatch_private.search_stages values
 (0,1000,false),(5,2000,false),(10,4000,false),(15,6000,false),
 (20,8000,false),(25,10000,false),(30,12000,true),(35,15000,true);

create function public.search_radius(p_age numeric,p_distance integer,p_parcel boolean)
returns integer language sql stable security definer set search_path='' as $$
 select coalesce(max(radius_m),0) from dispatch_private.search_stages
 where after_seconds<=p_age and (not long_only or (not p_parcel and p_distance>30000));
$$;
revoke all on function public.search_radius from public,anon,authenticated;
grant execute on function public.search_radius to service_role;

create index if not exists search_pending_age_idx on public.rides(created_at)
 where driver_id is null and status in ('requested','searching','offered');

-- Apply active service, vehicle and explicit Admin restrictions without requiring
-- a pre-existing home pincode. Commercial checks remain in the calling functions.
create function dispatch_private.can_serve(d uuid,p bigint,v bigint) returns boolean
language sql stable set search_path='' as $$
 select exists(select 1 from public.service_area_pincodes pin
 join public.service_areas area on area.id=pin.service_area_id and area.is_active
 join public.service_area_pincode_vehicles pv on pv.pincode_id=pin.id and pv.is_enabled
 join public.vehicle_categories vc on vc.id=pv.vehicle_category_id and vc.is_active
 where pin.id=p and pin.is_active and pin.archived_at is null and vc.id=v)
 and not exists(select 1 from public.driver_service_pincodes x
   where x.driver_id=d and x.pincode_id=p and x.status in ('suspended','rejected'));
$$;
revoke all on function dispatch_private.can_serve from public,anon,authenticated;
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
  where dispatch_private.can_serve(dp.user_id,p_pincode_id,dp.vehicle_category_id)
    and dp.verification_status='approved'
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
CREATE OR REPLACE FUNCTION public.find_ride_chain_candidates(p_next_ride_id uuid)
 RETURNS TABLE(driver_id uuid, current_ride_id uuid, distance_to_next_pickup_m numeric, remaining_distance_m numeric, estimated_seconds_to_destination integer, expires_in_seconds integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_next public.rides%rowtype;
  v_max_pickup_distance integer;
  v_location_max_age integer;
  v_offer_ttl integer;
  v_business_model text;
begin
  select * into v_next from public.rides where id=p_next_ride_id for share;
  if not found or v_next.driver_id is not null
     or v_next.status not in ('requested','searching','offered') then
    raise exception 'Next ride is not available for chaining' using errcode='P0001';
  end if;

  select coalesce(dc.chain_pickup_distance_m,1500),
         coalesce(dc.location_max_age_seconds,45),
         coalesce(dc.chain_offer_ttl_seconds,90),
         cc.business_model
  into v_max_pickup_distance,v_location_max_age,v_offer_ttl,v_business_model
  from public.service_area_pincodes p
  join public.service_areas a on a.id=p.service_area_id and a.is_active
  join lateral (
    select c.business_model from public.service_area_commercial_configs c
    where c.pincode_id=p.id and c.is_active and c.valid_from<=now()
      and (c.valid_until is null or c.valid_until>now())
    order by c.valid_from desc limit 1
  ) cc on true
  left join public.service_area_dispatch_configs dc on dc.pincode_id=p.id
  where p.id=v_next.pincode_id and p.is_active;

  if v_business_model is null then
    raise exception 'Next ride pincode has no active commercial configuration' using errcode='P0001';
  end if;

  v_max_pickup_distance:=least(v_max_pickup_distance,public.search_radius(
    extract(epoch from now()-v_next.created_at),v_next.estimated_distance_m,v_next.parcel_description is not null));
  return query
  select dp.user_id,current_trip.id,
    extensions.st_distance(current_trip.destination_location,v_next.pickup_location)::numeric,
    extensions.st_distance(dl.location,current_trip.destination_location)::numeric,
    case when dl.speed_mps is not null and dl.speed_mps>0.5
      then ceil(extensions.st_distance(dl.location,current_trip.destination_location)/dl.speed_mps)::integer
      else null end,
    v_offer_ttl
  from public.rides current_trip
  join public.driver_profiles dp on dp.user_id=current_trip.driver_id
  join public.driver_locations dl on dl.driver_id=dp.user_id
  where dispatch_private.can_serve(dp.user_id,v_next.pincode_id,dp.vehicle_category_id)
    and current_trip.status='in_progress'
    and current_trip.driver_id is not null
    and current_trip.vehicle_category_id=v_next.vehicle_category_id
    and dp.verification_status='approved'
    and dp.availability_status='busy' and dp.active_pincode_id=v_next.pincode_id
    and dl.recorded_at>=now()-make_interval(secs=>v_location_max_age)
    and extensions.st_dwithin(current_trip.destination_location,v_next.pickup_location,v_max_pickup_distance)
    and not exists (
      select 1 from public.ride_chain_offers existing
      where existing.next_ride_id=v_next.id and existing.driver_id=dp.user_id
        and existing.status in ('offered','preaccepted') and existing.expires_at>now()
    )
    and (
      v_business_model='commission'
      or exists (
        select 1 from public.driver_subscriptions ds
        where ds.driver_id=dp.user_id and ds.pincode_id=v_next.pincode_id
          and ds.status='active' and ds.period_start<=now() and ds.period_end>now()
      )
    )
  order by
    case when dl.speed_mps is not null and dl.speed_mps>0.5
      then extensions.st_distance(dl.location,current_trip.destination_location)/dl.speed_mps
      else null end nulls last,
    extensions.st_distance(current_trip.destination_location,v_next.pickup_location);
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
  p_radius_m:=least(p_radius_m,public.search_radius(extract(epoch from now()-v_ride.created_at),
    v_ride.estimated_distance_m,v_ride.parcel_description is not null));
  if p_radius_m<100 then return jsonb_build_object('status','waiting_for_dispatch'); end if;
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
  radius:=public.search_radius(extract(epoch from now()-ride.created_at),
    ride.estimated_distance_m,ride.parcel_description is not null);
  if last_attempt.search_radius_m=radius and last_attempt.attempted_at>now()-interval '8 seconds' and not exists(
    select 1 from public.driver_profiles d where d.active_pincode_id=ride.pincode_id
      and d.vehicle_category_id=ride.vehicle_category_id and d.availability_status='online'
      and d.last_manual_activity>last_attempt.attempted_at
  ) then
    return jsonb_build_object('status','waiting_for_dispatch');
  end if;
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
     or not dispatch_private.can_serve(p_driver_id,v_ride.pincode_id,v_driver.vehicle_category_id) then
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
    where l.driver_id=p_driver_id and l.recorded_at>=now()-interval '15 minutes'
      and (v_driver.availability_status='online' or l.accuracy_m between 0 and 100)
      and extensions.st_dwithin(l.location,v_ride.pickup_location,public.search_radius(299,v_ride.estimated_distance_m,v_ride.parcel_description is not null))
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
CREATE OR REPLACE FUNCTION public.set_driver_availability(p_driver_id uuid, p_pincode text, p_online boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_driver public.driver_profiles%rowtype;
  v_pincode public.service_area_pincodes%rowtype;
  v_commercial public.service_area_commercial_configs%rowtype;
begin
  select * into v_driver from public.driver_profiles where user_id=p_driver_id for update;
  if not found or v_driver.verification_status<>'approved' then
    raise exception 'An approved driver account is required' using errcode='42501';
  end if;

  if not p_online then
    if exists(select 1 from public.rides r where r.driver_id=p_driver_id
      and r.status in ('accepted','driver_arriving','arrived','in_progress')) then
      raise exception 'Complete or cancel the active ride before going offline' using errcode='P0001';
    end if;
    update public.driver_profiles set availability_status='offline',active_pincode_id=null
    where user_id=p_driver_id;
    return jsonb_build_object('availability_status','offline');
  end if;

  if p_pincode !~ '^[1-9][0-9]{5}$' then raise exception 'Invalid Indian pincode' using errcode='22023'; end if;

  select p.* into v_pincode
  from public.service_area_pincodes p
  join public.service_areas a on a.id=p.service_area_id and a.is_active
  where p.pincode=p_pincode and p.is_active and p.boundary is null
    and dispatch_private.can_serve(p_driver_id,p.id,v_driver.vehicle_category_id);
  if not found then raise exception 'This driver is not approved to operate in the selected pincode' using errcode='42501'; end if;

  select * into v_commercial from public.service_area_commercial_configs c
  where c.pincode_id=v_pincode.id and c.is_active and c.valid_from<=now()
    and (c.valid_until is null or c.valid_until>now())
  order by c.valid_from desc limit 1;
  if not found then raise exception 'No current business model is configured for this pincode' using errcode='P0001'; end if;

  if v_commercial.business_model in ('subscription','hybrid') and not exists(
    select 1 from public.driver_subscriptions ds
    where ds.driver_id=p_driver_id and ds.pincode_id=v_pincode.id
      and ds.status='active' and ds.period_start<=now() and ds.period_end>now()
  ) then
    raise exception 'An active driver subscription is required for this pincode' using errcode='P0001';
  end if;

  if v_driver.availability_status='busy' then
    raise exception 'Driver is currently completing another ride' using errcode='P0001';
  end if;

  update public.driver_profiles
  set availability_status='online',active_pincode_id=v_pincode.id
  where user_id=p_driver_id;

  return jsonb_build_object('online',true,'availability_status','online','pincode',v_pincode.pincode);
end;
$function$;
CREATE OR REPLACE FUNCTION public.set_driver_availability_by_location(p_driver_id uuid, p_longitude double precision, p_latitude double precision, p_accuracy_m numeric, p_online boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_driver public.driver_profiles%rowtype;
  v_pincode public.service_area_pincodes%rowtype;
  v_commercial public.service_area_commercial_configs%rowtype;
  v_point extensions.geography;
begin
  select * into v_driver
  from public.driver_profiles
  where user_id = p_driver_id
  for update;

  if not found or v_driver.verification_status <> 'approved' then
    raise exception 'An approved driver account is required' using errcode = '42501';
  end if;

  if not p_online then
    if exists (
      select 1 from public.rides r
      where r.driver_id = p_driver_id
        and r.status in ('accepted', 'driver_arriving', 'arrived', 'in_progress')
    ) then
      raise exception 'Complete or cancel the active ride before going offline' using errcode = 'P0001';
    end if;
    update public.driver_profiles
    set availability_status = 'offline', active_pincode_id = null
    where user_id = p_driver_id;
    return jsonb_build_object('online', false, 'availability_status', 'offline');
  end if;

  if p_longitude is null or p_latitude is null
     or p_longitude not between -180 and 180
     or p_latitude not between -90 and 90 then
    raise exception 'A valid GPS location is required to go online' using errcode = '22023';
  end if;
  if p_accuracy_m is null or p_accuracy_m < 0 or p_accuracy_m > 100 then
    raise exception 'GPS accuracy is too low. Move to an open area and try again' using errcode = '22023';
  end if;
  if v_driver.availability_status = 'busy' then
    raise exception 'Driver is currently completing another ride' using errcode = 'P0001';
  end if;

  v_point := extensions.st_setsrid(
    extensions.st_makepoint(p_longitude, p_latitude), 4326
  )::extensions.geography;

  select p.* into v_pincode
  from public.service_area_pincodes p
  join public.service_areas a
    on a.id = p.service_area_id
   and a.is_active = true
  where p.is_active = true
    and p.boundary is not null
    and extensions.st_covers(
      p.boundary::extensions.geometry,
      v_point::extensions.geometry
    )
  order by extensions.st_area(p.boundary::extensions.geometry) asc
  limit 1;

  if not found then
    return jsonb_build_object(
      'serviceable', false,
      'online', false,
      'availability_status', 'offline',
      'message', 'Alvzyo rides are not available at your current location yet.'
    );
  end if;

  if not dispatch_private.can_serve(p_driver_id,v_pincode.id,v_driver.vehicle_category_id) or exists (
    select 1
    from public.driver_service_pincodes dsp
    where dsp.driver_id = p_driver_id
      and dsp.pincode_id = v_pincode.id
      and dsp.status in ('rejected', 'suspended')
  ) then
    return jsonb_build_object(
      'serviceable', true,
      'online', false,
      'availability_status', 'offline',
      'pincode', v_pincode.pincode,
      'message', 'Your access to this service area is restricted. Contact Alvzyo support.'
    );
  end if;

  select * into v_commercial
  from public.service_area_commercial_configs c
  where c.pincode_id = v_pincode.id
    and c.is_active = true
    and c.valid_from <= now()
    and (c.valid_until is null or c.valid_until > now())
  order by c.valid_from desc
  limit 1;

  if not found then
    return jsonb_build_object(
      'serviceable', true,
      'online', false,
      'availability_status', 'offline',
      'pincode', v_pincode.pincode,
      'message', 'This area is serviceable, but ride operations are not enabled here yet.'
    );
  end if;

  if v_commercial.business_model in ('subscription', 'hybrid') and not exists (
    select 1
    from public.driver_subscriptions ds
    where ds.driver_id = p_driver_id
      and ds.pincode_id = v_pincode.id
      and ds.status = 'active'
      and ds.period_start <= now()
      and ds.period_end > now()
  ) then
    return jsonb_build_object(
      'serviceable', true,
      'online', false,
      'availability_status', 'offline',
      'pincode', v_pincode.pincode,
      'message', 'Your driver subscription for this service area is not active.'
    );
  end if;

  update public.driver_service_pincodes
  set is_primary = false
  where driver_id = p_driver_id
    and pincode_id <> v_pincode.id
    and is_primary = true;

  insert into public.driver_service_pincodes (
    driver_id, pincode_id, status, is_primary, reviewed_by, reviewed_at, review_note
  )
  values (
    p_driver_id, v_pincode.id, 'active', true, null, null, null
  )
  on conflict (driver_id, pincode_id) do update
    set status = 'active',
        is_primary = true,
        reviewed_by = null,
        reviewed_at = null,
        review_note = null;

  update public.driver_profiles
  set availability_status = 'online',
      active_pincode_id = v_pincode.id
  where user_id = p_driver_id;

  return jsonb_build_object(
    'serviceable', true,
    'online', true,
    'availability_status', 'online',
    'pincode_id', v_pincode.id,
    'pincode', v_pincode.pincode,
    'message', 'You are online and ready to receive rides.'
  );
end;
$function$;

-- A lightweight indexed wakeup for newly due stages. The existing ten-second
-- recovery/expiry worker and immediate booking dispatch stay in place.
create function dispatch_private.stage_tick() returns void
language plpgsql security definer set search_path='' as $$
declare item record; outcome jsonb; wake boolean:=false;
begin
 for item in
  select r.id from public.rides r
  left join lateral (select search_radius_m from public.ride_dispatch_attempts
    where ride_id=r.id order by attempted_at desc limit 1) last_stage on true
  where r.driver_id is null and r.status in ('requested','searching','offered')
    and r.created_at>now()-interval '5 minutes'
    and (r.shared_auto_trip_id is null or exists(select 1 from public.shared_auto_trips t
         where t.id=r.shared_auto_trip_id and t.lead_ride_id=r.id))
    and coalesce(last_stage.search_radius_m,0)<public.search_radius(
         extract(epoch from now()-r.created_at),r.estimated_distance_m,r.parcel_description is not null)
  order by r.created_at limit 200 for update of r skip locked
 loop
  begin
    outcome:=public.advance_ride_search(item.id);
    if outcome->>'status'='offers_created' then wake:=true; end if;
  exception when others then
    raise warning 'Stage dispatch failed (%)',sqlstate;
  end;
 end loop;
 if wake then perform dispatch_private.enqueue(); end if;
end;
$$;
revoke all on function dispatch_private.stage_tick from public,anon,authenticated;
select cron.schedule('alvzyo-progressive-stages','1 second','select dispatch_private.stage_tick();');

create function public.offer_pickup(p_offer uuid,p_driver uuid) returns jsonb
language sql stable security definer set search_path='' as $$
 select jsonb_build_object('latitude',extensions.st_y(r.pickup_location::extensions.geometry),
  'longitude',extensions.st_x(r.pickup_location::extensions.geometry),
  'driver_latitude',extensions.st_y(l.location::extensions.geometry),
  'driver_longitude',extensions.st_x(l.location::extensions.geometry),
  'meters',round(extensions.st_distance(l.location,r.pickup_location)))
 from public.ride_offers o join public.rides r on r.id=o.ride_id
 join public.driver_locations l on l.driver_id=o.driver_id
 where o.id=p_offer and o.driver_id=p_driver and o.status='pending' and o.expires_at>now()
 and r.driver_id is null and r.status in ('requested','searching','offered');
$$;
revoke all on function public.offer_pickup from public,anon,authenticated;
grant execute on function public.offer_pickup to service_role;
