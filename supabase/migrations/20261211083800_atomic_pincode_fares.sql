create or replace function public.publish_pincode_fares(p_pincode_id bigint,p_fares jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  pin public.service_area_pincodes%rowtype;
  entry record;
  active_from timestamptz:=clock_timestamp();
  item public.fare_configs%rowtype;
  published jsonb:='[]'::jsonb;
begin
  select * into pin from public.service_area_pincodes where id=p_pincode_id for update;
  if not found then raise exception 'Service pincode not found' using errcode='22023'; end if;
  if jsonb_typeof(p_fares) is distinct from 'array' or jsonb_array_length(p_fares) not between 1 and 100 then
    raise exception 'Enter fares for at least one enabled category' using errcode='22023';
  end if;
  if (select count(*) from jsonb_array_elements(p_fares)) <>
     (select count(distinct value->>'vehicle_category_id') from jsonb_array_elements(p_fares)) then
    raise exception 'Each vehicle category must appear once' using errcode='22023';
  end if;
  for entry in select * from jsonb_to_recordset(p_fares) as f(
      vehicle_category_id bigint, base_fare numeric, per_km_rate numeric,
      per_minute_rate numeric, minimum_fare numeric, booking_fee numeric, multiplier numeric
    ) order by vehicle_category_id
  loop
    if not exists(select 1 from public.service_area_pincode_vehicles pv
      join public.vehicle_categories vc on vc.id=pv.vehicle_category_id and vc.is_active
      where pv.pincode_id=pin.id and pv.vehicle_category_id=entry.vehicle_category_id and pv.is_enabled) then
      raise exception 'Enable the vehicle category before publishing its fare' using errcode='22023';
    end if;
    if entry.base_fare is null or entry.base_fare<0
       or entry.per_km_rate is null or entry.per_km_rate<0
       or entry.per_minute_rate is null or entry.per_minute_rate<0
       or entry.minimum_fare is null or entry.minimum_fare<0
       or entry.booking_fee is null or entry.booking_fee<0
       or entry.multiplier is null or entry.multiplier not between 0.1 and 10 then
      raise exception 'Fare values are invalid' using errcode='22023';
    end if;
    if exists(select 1 from public.fare_configs where pincode_id=pin.id
      and vehicle_category_id=entry.vehicle_category_id and is_active and valid_from>=active_from) then
      raise exception 'A future fare already exists for this pincode and vehicle' using errcode='22023';
    end if;
    update public.fare_configs set is_active=false,
      valid_until=least(coalesce(valid_until,active_from),active_from)
      where pincode_id=pin.id and vehicle_category_id=entry.vehicle_category_id and is_active;
    insert into public.fare_configs(service_area_id,pincode_id,vehicle_category_id,currency,
      base_fare,per_km_rate,per_minute_rate,minimum_fare,booking_fee,multiplier,valid_from,is_active)
    values(pin.service_area_id,pin.id,entry.vehicle_category_id,'INR',
      entry.base_fare,entry.per_km_rate,entry.per_minute_rate,entry.minimum_fare,
      entry.booking_fee,entry.multiplier,active_from,true)
    returning * into item;
    published:=published||jsonb_build_array(to_jsonb(item));
  end loop;
  return published;
end;
$$;
revoke all on function public.publish_pincode_fares(bigint,jsonb) from public,anon,authenticated;
grant execute on function public.publish_pincode_fares(bigint,jsonb) to service_role;
