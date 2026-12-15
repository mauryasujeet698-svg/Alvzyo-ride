-- Passenger consent is short-lived, ride-specific and independent of driver input.
create table dispatch_private.early_stops(
 ride_id uuid primary key references public.rides(id) on delete cascade,
 approved_at timestamptz not null, reason text not null
);
revoke all on dispatch_private.early_stops from public,anon,authenticated;
create function public.authorize_early_stop(p_ride uuid,p_reason text) returns void
language plpgsql security definer set search_path='' as $$
begin
 if p_reason is null or p_reason not in ('destination_changed','stop_here','safety') then raise exception 'Choose a reason'; end if;
 perform 1 from public.rides where id=p_ride and customer_id=auth.uid() and status='in_progress'
   and ride_mode='private' and parcel_description is null and coalesce(fare_breakdown->>'fare_policy','metered')='metered' for update;
 if not found then raise exception 'Active metered ride required'; end if;
 insert into dispatch_private.early_stops values(p_ride,now(),p_reason)
 on conflict(ride_id) do update set approved_at=now(),reason=excluded.reason;
end;
$$;
revoke all on function public.authorize_early_stop from public,anon;
grant execute on function public.authorize_early_stop to authenticated;

CREATE OR REPLACE FUNCTION public.record_driver_ride_location(p_driver_id uuid, p_longitude double precision, p_latitude double precision, p_accuracy_m numeric, p_speed_mps numeric, p_heading_degrees numeric, p_recorded_at timestamp with time zone DEFAULT now())
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_driver public.driver_profiles%rowtype;
  v_active_ride uuid;
  v_point extensions.geography;
  v_recorded_at timestamptz;
begin
  if p_longitude not between -180 and 180 or p_latitude not between -90 and 90 then
    raise exception 'Invalid GPS coordinate' using errcode='22023';
  end if;
  if p_accuracy_m is not null and (p_accuracy_m<0 or p_accuracy_m>1000) then
    raise exception 'Invalid GPS accuracy' using errcode='22023';
  end if;
  if p_speed_mps is not null and (p_speed_mps<0 or p_speed_mps>150) then
    raise exception 'Invalid GPS speed' using errcode='22023';
  end if;
  v_recorded_at:=coalesce(p_recorded_at,now());
  if v_recorded_at>now()+interval '30 seconds' or v_recorded_at<now()-interval '10 minutes' then
    raise exception 'GPS timestamp is outside the accepted time window' using errcode='22023';
  end if;

  select * into v_driver from public.driver_profiles where user_id=p_driver_id;
  if not found or v_driver.verification_status<>'approved'
     or v_driver.availability_status not in ('online','busy') then
    raise exception 'Approved online driver required' using errcode='42501';
  end if;

  -- Use server time for billing samples. Never accept replayed or stale fixes.
  if v_recorded_at < now()-interval '60 seconds' or p_accuracy_m is null then
    raise exception 'Fresh GPS and accuracy required';
  end if;
  v_point:=extensions.st_setsrid(extensions.st_makepoint(p_longitude,p_latitude),4326)::extensions.geography;

  insert into public.driver_locations(
    driver_id,location,accuracy_m,speed_mps,heading_degrees,recorded_at,updated_at
  )
  values(p_driver_id,v_point,p_accuracy_m,p_speed_mps,p_heading_degrees,v_recorded_at,now())
  on conflict(driver_id) do update set
    location=excluded.location,accuracy_m=excluded.accuracy_m,
    speed_mps=excluded.speed_mps,heading_degrees=excluded.heading_degrees,
    recorded_at=excluded.recorded_at,updated_at=now()
  where public.driver_locations.recorded_at<=excluded.recorded_at;

  if not found then return jsonb_build_object('recorded',false); end if;
  select r.id into v_active_ride from public.rides r
  where r.driver_id=p_driver_id and r.status='in_progress'
  order by r.started_at desc limit 1;

  if v_active_ride is not null and p_accuracy_m<=50 and not exists(
    select 1 from public.ride_location_points where ride_id=v_active_ride and recorded_at>now()-interval '3 seconds'
  ) then
    insert into public.ride_location_points(
      ride_id,driver_id,location,accuracy_m,speed_mps,heading_degrees,recorded_at
    )
    values(v_active_ride,p_driver_id,v_point,p_accuracy_m,p_speed_mps,p_heading_degrees,now());
  end if;

  return jsonb_build_object('recorded',true,'active_ride_id',v_active_ride,'recorded_at',v_recorded_at);
end;
$function$;
CREATE OR REPLACE FUNCTION public.finish_ride_from_track(p_ride_id uuid, p_driver_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_ride public.rides%rowtype;
  v_point_count integer;
  v_track_distance_m integer;
  v_duration_s integer;
  v_distance_m integer;
  v_fare_config jsonb;
  v_base numeric;
  v_per_km numeric;
  v_per_minute numeric;
  v_minimum numeric;
  v_booking numeric;
  v_multiplier numeric;
  v_distance_charge numeric;
  v_time_charge numeric;
  v_before_minimum numeric;
  v_private_final_fare numeric;
  v_final_fare numeric;
  v_fare_share_percent numeric;
  v_mode text;
  v_result jsonb;
  v_fix public.driver_locations%rowtype;
  v_early boolean:=false;
  v_reason text;
  v_bad_track boolean;
  v_metered boolean;
begin
  select * into v_ride from public.rides
  where id=p_ride_id and driver_id=p_driver_id
  for update;
  if not found then raise exception 'Active ride assigned to this driver not found' using errcode='P0002'; end if;

  if v_ride.status='completed' then
    return jsonb_build_object('duplicate',true,'final_fare',v_ride.final_fare);
  end if;
  if v_ride.status<>'in_progress' then raise exception 'Ride is not in progress'; end if;
  v_metered:=v_ride.ride_mode='private' and v_ride.parcel_description is null
    and coalesce(v_ride.fare_breakdown->>'fare_policy','metered')='metered';
  if v_metered then
    select * into v_fix from public.driver_locations where driver_id=p_driver_id
      and recorded_at between greatest(v_ride.started_at,now()-interval '60 seconds') and now()+interval '30 seconds'
      and accuracy_m between 0 and 50;
    if not found then raise exception 'Wait for a recent accurate GPS fix and retry'; end if;
    v_early:=not extensions.st_dwithin(v_fix.location,v_ride.destination_location,200);
    if v_early then
      select reason into v_reason from dispatch_private.early_stops
        where ride_id=p_ride_id and approved_at>=now()-interval '2 minutes';
      if not found then raise exception 'Customer must confirm End here in tracking before early completion'; end if;
    end if;
  end if;

  with samples as (
    select location,recorded_at,
      lag(location,1,v_ride.pickup_location) over win as previous,
      extract(epoch from recorded_at-lag(recorded_at,1,v_ride.started_at) over win) as dt
    from public.ride_location_points
    where ride_id=p_ride_id and driver_id=p_driver_id
      and recorded_at between v_ride.started_at and now() and accuracy_m between 0 and 50
    window win as (order by recorded_at)
  ), legs as (
    select *,extensions.st_distance(location,previous) as meters from samples
  )
  select count(*),coalesce(round(sum(case when meters>=8 then meters else 0 end)),0),
    coalesce(bool_or(meters>dt*50+75 or dt>150),true)
      or max(recorded_at)<now()-interval '75 seconds'
      or (v_metered and not extensions.st_dwithin((array_agg(location order by recorded_at desc))[1],v_fix.location,125))
  into v_point_count,v_track_distance_m,v_bad_track from legs;

  if v_early and (v_point_count<2 or v_bad_track) then
    raise exception 'Insufficient reliable trip GPS for early billing. Contact support';
  end if;
  if v_point_count>=2 and not v_bad_track then
    v_distance_m:=v_track_distance_m;
    v_duration_s:=greatest(1,ceil(extract(epoch from (now()-v_ride.started_at)))::integer);
    v_mode:=case when v_early then 'early_gps_track' else 'gps_track' end;
  else
    v_distance_m:=coalesce(v_ride.estimated_distance_m,1);
    v_duration_s:=coalesce(v_ride.estimated_duration_s,1);
    v_mode:='route_estimate_fallback';
  end if;
  v_fare_config:=v_ride.fare_config_snapshot;
  v_base:=coalesce((v_fare_config->>'base_fare')::numeric,0);
  v_per_km:=coalesce((v_fare_config->>'per_km_rate')::numeric,0);
  v_per_minute:=coalesce((v_fare_config->>'per_minute_rate')::numeric,0);
  v_minimum:=coalesce((v_fare_config->>'minimum_fare')::numeric,0);
  v_booking:=coalesce((v_fare_config->>'booking_fee')::numeric,0);
  v_multiplier:=coalesce((v_fare_config->>'multiplier')::numeric,1);

  v_distance_charge:=round((v_distance_m/1000.0*v_per_km)::numeric,2);
  v_time_charge:=round((v_duration_s/60.0*v_per_minute)::numeric,2);
  v_before_minimum:=(v_base+v_distance_charge+v_time_charge+v_booking)*v_multiplier;
  v_private_final_fare:=round(greatest(v_minimum,v_before_minimum),2);
  v_final_fare:=case when not v_metered then v_ride.estimated_fare
    when v_early then least(v_ride.estimated_fare,v_private_final_fare)
    else v_private_final_fare end;

  if v_ride.ride_mode='shared_auto' then
    v_fare_share_percent:=coalesce(
      (v_ride.fare_breakdown->>'fare_share_percent_per_seat')::numeric,
      35
    );
    if v_fare_share_percent not between 10 and 100
       or v_ride.passenger_count not between 1 and 3 then
      raise exception 'Shared Auto fare snapshot is invalid' using errcode='22023';
    end if;
    -- Shared Auto is a quote-locked fare: a later passenger or route detour
    -- must not increase this customer's confirmed price.
    v_final_fare:=coalesce(
      v_ride.estimated_fare,
      round(v_private_final_fare * v_fare_share_percent / 100.0 * v_ride.passenger_count, 2)
    );
  end if;

  if v_ride.shared_auto_trip_id is not null then
    -- A shared Auto driver must finish the whole group before a preaccepted
    -- sequential ride can be activated.
    update public.ride_chain_offers
    set status='withdrawn',responded_at=now()
    where current_ride_id=p_ride_id and driver_id=p_driver_id
      and status='preaccepted';
  end if;

  v_result:=public.finish_ride(p_ride_id,p_driver_id,v_final_fare);

  update public.rides
  set actual_distance_m=v_distance_m,
      actual_duration_s=v_duration_s,
      final_fare_breakdown=jsonb_build_object(
        'calculation_source',v_mode,'early_stop_reason',v_reason,
        'gps_points_count',v_point_count,
        'distance_m',v_distance_m,
        'duration_s',v_duration_s,
        'base_fare',v_base,
        'distance_charge',v_distance_charge,
        'time_charge',v_time_charge,
        'booking_fee',v_booking,
        'multiplier',v_multiplier,
        'minimum_fare_applied',v_before_minimum<v_minimum,
        'private_actual_route_fare',v_private_final_fare,
        'quoted_shared_fare_locked',case
          when v_ride.ride_mode='shared_auto' then v_ride.estimated_fare
          else null end,
        'ride_mode',v_ride.ride_mode,
        'passenger_count',v_ride.passenger_count,
        'fare_share_percent_per_seat',case
          when v_ride.ride_mode='shared_auto' then v_fare_share_percent
          else null end,
        'final_fare',v_final_fare,
        'currency',coalesce(v_fare_config->>'currency','INR')
      )
  where id=p_ride_id;

  return v_result || jsonb_build_object(
    'actual_distance_m',v_distance_m,
    'actual_duration_s',v_duration_s,
    'fare_calculation_source',v_mode,
    'gps_points_count',v_point_count
  );
end;
$function$;

create function public.can_end_early(p_ride uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.rides where id=p_ride and customer_id=auth.uid()
    and status='in_progress' and ride_mode='private' and parcel_description is null
    and coalesce(fare_breakdown->>'fare_policy','metered')='metered');
$$;
revoke all on function public.can_end_early from public,anon;
grant execute on function public.can_end_early to authenticated;
