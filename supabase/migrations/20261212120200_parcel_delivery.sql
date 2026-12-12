-- Parcel uses the normal ride lifecycle, with an independent delivery check.
create table public.parcel_settings (
  singleton boolean primary key default true check(singleton),
  enabled boolean not null default false
);
insert into public.parcel_settings default values;
alter table public.parcel_settings enable row level security;
revoke all on public.parcel_settings from public,anon,authenticated;
grant select,update on public.parcel_settings to service_role;
alter table public.service_area_pincode_vehicles
  add column parcel_enabled boolean not null default false,
  add column parcel_fare numeric(12,2) check(parcel_fare>0),
  add constraint parcel_price_required check(not parcel_enabled or parcel_fare is not null);
alter table public.rides add column parcel_description text
  check (length(parcel_description) between 2 and 160);
create table dispatch_private.delivery (
  ride_id uuid primary key references public.rides(id),
  code text not null,
  attempts integer not null default 0,
  locked_until timestamptz,
  confirmed_at timestamptz
);
revoke all on dispatch_private.delivery from public,anon,authenticated;

create function public.parcel_price(p_pin_id bigint,p_category bigint) returns numeric
language sql stable security invoker set search_path='' as $$
  select pv.parcel_fare from public.parcel_settings g
    join public.service_area_pincode_vehicles pv on pv.parcel_enabled and pv.is_enabled
    join public.service_area_pincodes p on p.id=pv.pincode_id and p.is_active
    join public.vehicle_categories c on c.id=pv.vehicle_category_id and c.is_active
    where g.enabled and pv.pincode_id=p_pin_id and pv.vehicle_category_id=p_category;
$$;
revoke all on function public.parcel_price from public,anon,authenticated;
grant execute on function public.parcel_price to service_role;

create function dispatch_private.prepare_parcel() returns trigger
language plpgsql security definer set search_path='' as $$
declare amount numeric;
begin
  if new.fare_breakdown->>'ride_mode'='parcel' then
    select pv.parcel_fare into amount from public.service_area_pincode_vehicles pv
    join public.parcel_settings g on g.enabled
    where pv.pincode_id=new.pincode_id and pv.vehicle_category_id=new.vehicle_category_id
      and pv.parcel_enabled and pv.is_enabled for share of pv,g;
    if amount is null or amount is distinct from new.estimated_fare then
      raise exception 'Parcel service or price changed. Refresh your quote.';
    end if;
    new.parcel_description:=nullif(btrim(new.fare_breakdown->>'parcel_description'),'');
    if new.parcel_description is null then raise exception 'Parcel details required'; end if;
    new.fare_config_snapshot:=jsonb_build_object('base_fare',amount,'minimum_fare',amount,
      'multiplier',1,'per_km_rate',0,'per_minute_rate',0,'booking_fee',0,'currency','INR');
  end if;
  return new;
end;
$$;
create trigger parcel_prepare before insert on public.rides
for each row execute function dispatch_private.prepare_parcel();

create function dispatch_private.delivery_code() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  insert into dispatch_private.delivery(ride_id,code)
  values(new.id,lpad((('x'||encode(extensions.gen_random_bytes(4),'hex'))::bit(32)::bigint%1000000)::text,6,'0'));
  return new;
end;
$$;
create trigger parcel_code after insert on public.rides for each row
when(new.parcel_description is not null) execute function dispatch_private.delivery_code();

create function public.customer_delivery_code(p_ride_id uuid) returns text
language sql security definer stable set search_path='' as $$
  select d.code from dispatch_private.delivery d join public.rides r on r.id=d.ride_id
  where r.customer_id=auth.uid() and r.id=p_ride_id and r.status='in_progress' and d.confirmed_at is null;
$$;
revoke all on function public.customer_delivery_code from public,anon;
grant execute on function public.customer_delivery_code to authenticated;

create function dispatch_private.require_delivery() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if not exists(select 1 from dispatch_private.delivery d where d.ride_id=new.id and d.confirmed_at is not null)
    then raise exception 'Delivery confirmation required'; end if;
  return new;
end;
$$;
create trigger parcel_confirm before update of status on public.rides for each row
when(new.status='completed' and old.parcel_description is not null)
execute function dispatch_private.require_delivery();

create function public.finish_delivery(p_ride_id uuid,p_driver_id uuid,p_code text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare d dispatch_private.delivery%rowtype;
begin
  perform 1 from public.rides where id=p_ride_id and driver_id=p_driver_id
    and status='in_progress' and parcel_description is not null for update;
  if not found then raise exception 'Delivery unavailable'; end if;
  select * into strict d from dispatch_private.delivery where ride_id=p_ride_id for update;
  if d.locked_until>now() then return '{"error":"locked"}'::jsonb; end if;
  if d.code is distinct from p_code then
    update dispatch_private.delivery set attempts=(attempts+1)%5,
      locked_until=case when attempts>=4 then now()+interval '10 minutes' end
      where ride_id=p_ride_id;
    return '{"error":"invalid"}'::jsonb;
  end if;
  update dispatch_private.delivery set confirmed_at=now(),code='' where ride_id=p_ride_id;
  return public.finish_ride_from_track(p_ride_id,p_driver_id);
end;
$$;
revoke all on function public.finish_delivery from public,anon,authenticated;
grant execute on function public.finish_delivery to service_role;
