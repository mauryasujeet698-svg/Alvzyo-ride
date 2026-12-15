CREATE OR REPLACE FUNCTION dispatch_private.settle_journey(p_ride_id uuid, p_driver_id uuid,p_reason text,p_cancel boolean)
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
  v_config public.service_area_commercial_configs%rowtype;
  v_commission numeric(12,2);
  needs_review boolean:=false;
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
    if not found and not p_cancel then raise exception 'Wait for a recent accurate GPS fix and retry'; end if;
    v_early:=p_cancel or not extensions.st_dwithin(v_fix.location,v_ride.destination_location,200);
    if v_early and not p_cancel then
      if p_reason is null or p_reason not in ('Passenger requested stop','Route blocked','Safety or emergency','Vehicle issue') then
        raise exception 'EARLY_CONFIRMATION_REQUIRED';
      end if;
      v_reason:=p_reason;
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

  if p_cancel and (v_point_count<2 or v_bad_track or (v_metered and v_fix.location is null)) then
    needs_review:=v_metered;
    v_bad_track:=true;
  elsif v_early and (v_point_count<2 or v_bad_track) then
    raise exception 'Insufficient reliable trip GPS for early billing. Contact support';
  end if;
  if v_point_count>=2 and not v_bad_track then
    v_distance_m:=v_track_distance_m;
    v_duration_s:=greatest(1,ceil(extract(epoch from (now()-v_ride.started_at)))::integer);
    v_mode:=case when v_early then 'early_gps_track' else 'gps_track' end;
  elsif p_cancel then
    -- An emergency stop must still succeed if GPS fails. Never bill the untravelled route.
    v_distance_m:=null;
    v_duration_s:=greatest(1,ceil(extract(epoch from now()-v_ride.started_at))::integer);
    v_mode:=case when needs_review then 'pending_fare_review' else 'locked_quote' end;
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
  v_final_fare:=case when needs_review then null when not v_metered then v_ride.estimated_fare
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

  if p_cancel then
    update public.rides set status='cancelled',cancelled_at=now(),
      cancellation_reason='Customer during trip: '||p_reason||case when needs_review then ' (fare review required)' else '' end,
      final_fare=v_final_fare where id=p_ride_id;
    update public.ride_chain_offers set status='withdrawn',responded_at=now()
      where current_ride_id=p_ride_id and status in ('offered','preaccepted');
    update public.driver_profiles set availability_status='online'
      where user_id=p_driver_id and availability_status='busy' and not exists(
        select 1 from public.rides where driver_id=p_driver_id and id<>p_ride_id
        and status in ('accepted','driver_arriving','arrived','in_progress'));
    insert into public.ride_events(ride_id,actor_user_id,event_type,previous_status,new_status,details)
      values(p_ride_id,v_ride.customer_id,'customer_cancelled','in_progress','cancelled',
        jsonb_build_object('reason',p_reason,'actor','customer','at',now(),'distance_m',v_distance_m,
          'duration_s',v_duration_s,'fare',v_final_fare,'source',v_mode));
    if v_final_fare is not null then
      select * into v_config from public.service_area_commercial_configs
      where id = v_ride.commercial_config_id;

      if found and v_config.commission_percent is not null then
        v_commission := round((v_final_fare * v_config.commission_percent / 100.0)::numeric, 2);

        insert into public.ride_commissions(
          ride_id, driver_id, pincode_id, commercial_config_id,
          business_model_snapshot, commission_percent_snapshot,
          fare_amount, commission_amount, currency
        )
        values (
          v_ride.id, p_driver_id, v_ride.pincode_id, v_config.id,
          v_ride.commercial_model_snapshot, v_config.commission_percent,
          v_final_fare, v_commission, v_ride.currency
        )
        on conflict (ride_id) do nothing;

        if v_commission > 0 then
          insert into public.ledger_entries(
            owner_user_id, ride_id, entry_type, direction, amount, currency,
            status, idempotency_key, description
          )
          values (
            p_driver_id, v_ride.id, 'commission', 'debit', v_commission, v_ride.currency,
            'posted', 'ride-commission:' || v_ride.id::text,
            'Commission for travelled portion of cancelled trip'
          )
          on conflict (idempotency_key) do nothing;
        end if;
      end if;
    end if;
    v_result:=jsonb_build_object('ride_id',p_ride_id,'status','cancelled','final_fare',v_final_fare,'needs_review',needs_review);
  else
    v_result:=public.finish_ride(p_ride_id,p_driver_id,v_final_fare);
  end if;

  update public.rides
  set actual_distance_m=v_distance_m,
      actual_duration_s=v_duration_s,
      final_fare_breakdown=jsonb_build_object(
        'calculation_source',v_mode,'cancelled_by',case when p_cancel then 'customer' end,'early_stop_reason',v_reason,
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
revoke all on function dispatch_private.settle_journey from public,anon,authenticated;
create or replace function public.finish_ride_from_track(p_ride_id uuid,p_driver_id uuid)
returns jsonb language sql security definer set search_path='' as $$
 select dispatch_private.settle_journey(p_ride_id,p_driver_id,null,false);
$$;
create function public.confirm_short_trip(p_ride_id uuid,p_driver_id uuid,p_reason text)
returns jsonb language sql security definer set search_path='' as $$
 select dispatch_private.settle_journey(p_ride_id,p_driver_id,p_reason,false);
$$;
revoke all on function public.confirm_short_trip,public.finish_ride_from_track from public,anon,authenticated;
grant execute on function public.confirm_short_trip,public.finish_ride_from_track to service_role;

CREATE OR REPLACE FUNCTION public.customer_cancel_ride(p_customer_id uuid, p_ride_id uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_ride public.rides%rowtype;
begin
  select * into v_ride from public.rides
  where id=p_ride_id and customer_id=p_customer_id
  for update;
  if not found then raise exception 'Ride not found' using errcode='P0002'; end if;
  if v_ride.status='in_progress' then
    if p_reason is null or p_reason not in ('Safety concern','Emergency','Serious driver issue','Wrong route or serious trip issue','I need to stop the trip') then
      raise exception 'Select an active trip reason';
    end if;
    return dispatch_private.settle_journey(p_ride_id,v_ride.driver_id,p_reason,true);
  end if;
  if v_ride.status not in ('requested','searching','offered','accepted','driver_arriving','arrived') then
    raise exception 'Ride can no longer be cancelled' using errcode='P0001';
  end if;

  update public.rides
  set status='cancelled',
      cancelled_at=now(),
      cancellation_reason=left(coalesce(nullif(btrim(p_reason),''),'customer_cancelled'),250)
  where id=p_ride_id;

  update public.ride_offers
  set status='withdrawn',responded_at=now()
  where ride_id=p_ride_id and status='pending';

  update public.ride_chain_offers
  set status='withdrawn',responded_at=now()
  where next_ride_id=p_ride_id and status in ('offered','preaccepted');

  if v_ride.driver_id is not null then
    update public.driver_profiles
    set availability_status='online'
    where user_id=v_ride.driver_id and availability_status='busy';
  end if;

  insert into public.ride_events(ride_id,actor_user_id,event_type,previous_status,new_status,details)
  values(p_ride_id,p_customer_id,'customer_cancelled',v_ride.status,'cancelled',
    jsonb_build_object('reason',left(coalesce(p_reason,''),250)));

  return jsonb_build_object('ride_id',p_ride_id,'status','cancelled','cancellation_fee',0);
end;
$function$;
revoke all on function public.customer_cancel_ride from public,anon,authenticated;
grant execute on function public.customer_cancel_ride to service_role;
drop function public.authorize_early_stop(uuid,text);
-- Older tracking clients still query this visibility flag.
create or replace function public.can_end_early(p_ride uuid) returns boolean
language sql stable set search_path='' as $$ select false; $$;
