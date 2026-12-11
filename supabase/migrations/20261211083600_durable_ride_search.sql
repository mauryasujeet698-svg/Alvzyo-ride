create extension if not exists pg_cron;
create extension if not exists pg_net;

create schema if not exists dispatch_private;
revoke all on schema dispatch_private from public, anon, authenticated;
create table dispatch_private.worker (
  singleton boolean primary key default true check (singleton),
  hash text not null,
  token text not null
);
revoke all on dispatch_private.worker from public, anon, authenticated;
insert into dispatch_private.worker(hash, token)
select encode(extensions.digest(token,'sha256'),'hex'), token
from (select replace(gen_random_uuid()::text || gen_random_uuid()::text,'-','') as token) secret;

create or replace function public.is_dispatch_worker(p_hash text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists(select 1 from dispatch_private.worker where hash=p_hash);
$$;
revoke all on function public.is_dispatch_worker(text) from public, anon, authenticated;
grant execute on function public.is_dispatch_worker(text) to service_role;

create index if not exists rides_dispatch_queue_idx on public.rides(created_at, id)
where driver_id is null and status in ('requested','searching','offered');

-- Claim and advance one ride in the same transaction as the offer batch.
create or replace function public.advance_ride_search(p_ride_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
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
  if ride.shared_auto_trip_id is not null and exists(
    select 1 from public.shared_auto_trips t
    where t.id=ride.shared_auto_trip_id and t.lead_ride_id is distinct from ride.id
  ) then
    return jsonb_build_object('status','not_needed');
  end if;
  if ride.created_at<=now()-interval '30 minutes' then
    update public.rides set status='no_driver_found' where id=ride.id;
    update public.ride_offers set status='withdrawn',responded_at=now()
      where ride_id=ride.id and status='pending';
    insert into public.ride_events(ride_id,event_type,previous_status,new_status,details)
    values(ride.id,'dispatch_timeout',ride.status,'no_driver_found',jsonb_build_object('search_limit_seconds',1800));
    return jsonb_build_object('status','no_driver_found');
  end if;
  if exists(select 1 from public.ride_offers where ride_id=ride.id and status='pending' and expires_at>now()) then
    return jsonb_build_object('status','waiting_for_responses');
  end if;
  if exists(select 1 from public.ride_chain_offers where next_ride_id=ride.id and status in ('offered','preaccepted') and expires_at>now()) then
    return jsonb_build_object('status','waiting_for_responses');
  end if;
  select * into last_attempt from public.ride_dispatch_attempts
  where ride_id=ride.id order by attempted_at desc limit 1;
  if last_attempt.attempted_at>now()-interval '45 seconds' then
    return jsonb_build_object('status','waiting_for_dispatch');
  end if;
  config:=public.get_ride_dispatch_context(ride.id)->'dispatch';
  radius:=least(coalesce((config->>'max_radius_m')::integer,15000),
    coalesce(last_attempt.search_radius_m+coalesce((config->>'radius_step_m')::integer,2000),
      coalesce((config->>'initial_radius_m')::integer,2000)));
  return public.create_ride_offer_batch(ride.id,radius);
end;
$$;
revoke all on function public.advance_ride_search(uuid) from public, anon, authenticated;
grant execute on function public.advance_ride_search(uuid) to service_role;

-- Read the private worker credential only inside the scheduled job.
create or replace function dispatch_private.enqueue()
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not exists (select 1 from public.rides where driver_id is null and status in ('requested','searching','offered')) then
    return;
  end if;
  perform net.http_post(
    url:='https://czbelhtemzklcmssumpc.supabase.co/functions/v1/ride-booking',
    headers:=jsonb_build_object('Content-Type','application/json','X-Dispatch-Worker',worker.token),
    body:='{"action":"advance_search_queue"}'::jsonb,
    timeout_milliseconds:=55000
  ) from dispatch_private.worker;
end;
$$;
revoke all on function dispatch_private.enqueue() from public, anon, authenticated;
select cron.schedule('alvzyo-ride-search','* * * * *','select dispatch_private.enqueue();');
