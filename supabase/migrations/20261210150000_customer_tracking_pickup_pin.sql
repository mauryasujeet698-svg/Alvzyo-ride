-- Keep the customer pickup PIN available on the authenticated Track Ride page
-- without exposing it through the rides table or driver-facing APIs.
create table if not exists public.ride_pickup_pin_secrets (
  ride_id uuid primary key references public.rides(id) on delete cascade,
  customer_id uuid not null references auth.users(id) on delete cascade,
  pickup_pin text not null check (pickup_pin ~ '^[0-9]{4}$'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.ride_pickup_pin_secrets enable row level security;
revoke all on public.ride_pickup_pin_secrets from public, anon, authenticated;
grant all on public.ride_pickup_pin_secrets to service_role;

create or replace function public.get_customer_ride_tracking(p_ride_id uuid)
returns jsonb
language plpgsql
security definer
stable
set search_path = public, extensions, pg_temp
as $function$
declare
  v_result jsonb;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;

  select jsonb_build_object(
    'ride', jsonb_build_object(
      'id', r.id,
      'status', r.status,
      'pickup_address', r.pickup_address,
      'destination_address', r.destination_address,
      'estimated_fare', r.estimated_fare,
      'final_fare', r.final_fare,
      'currency', r.currency,
      'requested_at', r.requested_at,
      'accepted_at', r.accepted_at,
      'started_at', r.started_at,
      'completed_at', r.completed_at,
      'pickup_pin', CASE WHEN r.status IN ('requested','searching','offered','accepted','driver_arriving','arrived')
        THEN (SELECT s.pickup_pin FROM public.ride_pickup_pin_secrets s
              WHERE s.ride_id = r.id AND s.customer_id = auth.uid())
        ELSE NULL END,
      'pickup', jsonb_build_object(
        'longitude', extensions.st_x(r.pickup_location::extensions.geometry),
        'latitude', extensions.st_y(r.pickup_location::extensions.geometry)
      ),
      'destination', jsonb_build_object(
        'longitude', extensions.st_x(r.destination_location::extensions.geometry),
        'latitude', extensions.st_y(r.destination_location::extensions.geometry)
      )
    ),
    'driver', CASE
      WHEN r.driver_id IS NULL OR dp.user_id IS NULL THEN NULL
      ELSE jsonb_build_object(
        'name', COALESCE(NULLIF(p.full_name, ''), 'Alvzyo driver'),
        'phone', p.phone_e164,
        'avatar_url', p.avatar_url,
        'vehicle_make', dp.vehicle_make,
        'vehicle_model', dp.vehicle_model,
        'vehicle_color', dp.vehicle_color,
        'vehicle_registration', dp.vehicle_registration,
        'vehicle_category', vc.name,
        'location', CASE
          WHEN r.status IN ('accepted', 'driver_arriving', 'arrived', 'in_progress')
            AND dl.recorded_at >= now() - interval '2 minutes'
          THEN jsonb_build_object(
            'longitude', extensions.st_x(dl.location::extensions.geometry),
            'latitude', extensions.st_y(dl.location::extensions.geometry),
            'recorded_at', dl.recorded_at
          )
          ELSE NULL
        END
      )
    END
  )
  into v_result
  from public.rides r
  left join public.driver_profiles dp on dp.user_id = r.driver_id
  left join public.profiles p on p.id = r.driver_id
  left join public.vehicle_categories vc on vc.id = dp.vehicle_category_id
  left join public.driver_locations dl on dl.driver_id = r.driver_id
  where r.id = p_ride_id and r.customer_id = auth.uid();

  if v_result is null then
    raise exception 'Ride not found or not accessible' using errcode = 'P0002';
  end if;
  return v_result;
end;
$function$;

revoke all on function public.get_customer_ride_tracking(uuid) from public, anon, service_role;
grant execute on function public.get_customer_ride_tracking(uuid) to authenticated;
