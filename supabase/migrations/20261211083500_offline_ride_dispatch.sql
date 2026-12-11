create or replace function public.find_nearby_drivers(
  p_ride_id uuid,
  p_pickup_ewkt text,
  p_pincode_id bigint,
  p_vehicle_category_id bigint,
  p_radius_m integer,
  p_limit integer default 25
)
returns table(driver_id uuid,distance_m numeric,geohash_7 text,location_recorded_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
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
      select 1 from public.ride_offers o where o.driver_id=dp.user_id
        and o.status in ('pending','accepted') and o.expires_at>now()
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
$$;
revoke all on function public.find_nearby_drivers(uuid,text,bigint,bigint,integer,integer) from public,anon,authenticated;
grant execute on function public.find_nearby_drivers(uuid,text,bigint,bigint,integer,integer) to service_role;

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
     or v_offer.status<>'pending' or v_offer.expires_at<=now() then
    raise exception 'Ride offer is unavailable or expired' using errcode='P0001';
  end if;

  select * into v_ride from public.rides where id=v_offer.ride_id for update;
  if not found or v_ride.driver_id is not null
     or v_ride.status not in ('requested','searching','offered') then
    raise exception 'Ride has already been assigned or is no longer available' using errcode='P0001';
  end if;
  select * into v_offer from public.ride_offers where id=p_offer_id for update;
  if not found or v_offer.driver_id<>p_driver_id
     or v_offer.status<>'pending' or v_offer.expires_at<=now() then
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

-- Store a single GPS fix for offline match eligibility without enabling availability.
create or replace function public.record_offline_dispatch_location(
  p_driver_id uuid,
  p_latitude double precision,
  p_longitude double precision,
  p_accuracy_m numeric,
  p_recorded_at timestamptz
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_latitude is null or p_latitude not between -90 and 90
     or p_longitude is null or p_longitude not between -180 and 180
     or p_accuracy_m is null or p_accuracy_m not between 0 and 100
     or p_recorded_at is null or p_recorded_at not between now()-interval '2 minutes' and now()+interval '15 seconds' then
    raise exception 'A fresh and accurate GPS fix is required' using errcode='22023';
  end if;
  perform 1 from public.driver_profiles
    where user_id=p_driver_id and verification_status='approved' and availability_status='offline'
    for update;
  if not found then return; end if;
  insert into public.driver_locations(driver_id,location,accuracy_m,recorded_at,updated_at)
  values(p_driver_id,extensions.st_setsrid(extensions.st_makepoint(p_longitude,p_latitude),4326)::extensions.geography,
    p_accuracy_m,p_recorded_at,now())
  on conflict(driver_id) do update
    set location=excluded.location,accuracy_m=excluded.accuracy_m,
        speed_mps=null,heading_degrees=null,recorded_at=excluded.recorded_at,updated_at=now()
    where public.driver_locations.recorded_at<excluded.recorded_at;
end;
$$;
revoke all on function public.record_offline_dispatch_location(uuid,double precision,double precision,numeric,timestamptz) from public,anon,authenticated;
grant execute on function public.record_offline_dispatch_location(uuid,double precision,double precision,numeric,timestamptz) to service_role;

-- Keep the live batch implementation and add a bounded response window for offline drivers.
do $$
declare definition text;
begin
  definition:=pg_get_functiondef('public.create_ride_offer_batch(uuid,integer)'::regprocedure);
  if position('make_interval(secs=>v_offer_ttl)' in definition)=0 then
    raise exception 'Ride offer batch implementation has changed';
  end if;
  definition:=replace(definition,'v_candidate record;', 'v_candidate record; v_candidate_ttl integer;');
  definition:=replace(definition,'    insert into public.ride_offers(ride_id,driver_id,status,offered_at,expires_at)',
    '    if not pg_try_advisory_xact_lock(hashtextextended(v_candidate.driver_id::text,9812)) then continue; end if;
    if exists(select 1 from public.ride_offers where driver_id=v_candidate.driver_id and status=''pending'' and expires_at>now()) then continue; end if;
    select case when availability_status=''offline'' then greatest(v_offer_ttl,60) else v_offer_ttl end
    into v_candidate_ttl from public.driver_profiles where user_id=v_candidate.driver_id;
    insert into public.ride_offers(ride_id,driver_id,status,offered_at,expires_at)');
  definition:=replace(definition,'make_interval(secs=>v_offer_ttl)','make_interval(secs=>v_candidate_ttl)');
  definition:=replace(definition,'''expires_in_seconds'',v_offer_ttl','''expires_in_seconds'',v_candidate_ttl');
  execute definition;
end $$;
