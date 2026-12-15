-- The API role cannot read auth.users. Only the authenticated Admin function
-- uses this service-only resolver. Include accounts without push registrations.
create or replace function public.resolve_push_recipients(p_identifiers text[],p_role text,p_availability text,p_pincodes text[])
returns table(user_id uuid) language sql stable security definer set search_path='' as $$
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
    select a.id from public.profiles a where p_identifiers is null
  )
  select t.id from targets t join public.profiles p on p.id=t.id and p.account_status='active'
  where (p_role='all' or exists(select 1 from public.user_roles r where r.user_id=t.id and r.role::text=p_role))
    and (p_availability='any' or exists(select 1 from public.driver_profiles d where d.user_id=t.id and d.availability_status=p_availability))
    and (cardinality(p_pincodes)=0 or exists(
      select 1 from public.driver_service_pincodes ds join public.service_area_pincodes pin on pin.id=ds.pincode_id
      where ds.driver_id=t.id and ds.status='active' and pin.is_active and pin.pincode=any(p_pincodes)))
  order by exists(select 1 from public.device_push_tokens dt
    where dt.user_id=t.id and (p_role='all' or dt.app_role=p_role)) desc, t.id limit 101;
$$;
revoke all on function public.resolve_push_recipients from public,anon,authenticated;
grant execute on function public.resolve_push_recipients to service_role;


create function public.my_driver_profile()
returns table(full_name text, avatar_url text, phone_e164 text)
language sql stable security definer set search_path='' as $$
  select p.full_name::text,p.avatar_url::text,p.phone_e164::text
  from public.profiles p where p.id=(select auth.uid());
$$;
revoke all on function public.my_driver_profile() from public,anon;
grant execute on function public.my_driver_profile() to authenticated;

-- Store only driver announcements. Ride and support history stays in its source tables.
create table public.driver_announcements (
  announcement_id uuid not null,
  driver_id uuid not null references auth.users(id) on delete cascade,
  title text not null check (length(title) between 1 and 100),
  body text not null check (length(body) between 1 and 250),
  created_at timestamptz not null default now(),
  primary key (driver_id,announcement_id)
);
create index driver_announcements_recent on public.driver_announcements(driver_id,created_at desc);
alter table public.driver_announcements enable row level security;
revoke all on public.driver_announcements from public,anon,authenticated;
grant insert,select on public.driver_announcements to service_role;

-- No caller-supplied identity. Return only display fields for the current driver.
create function public.driver_notification_history()
returns table(kind text, ref text, title text, body text, occurred_at timestamptz, actionable boolean)
language sql stable security definer set search_path='' as $$
  with me as (
    select r.user_id as id from public.user_roles r
    where r.user_id=(select auth.uid()) and r.role::text='driver'
  ), entries as (
    (select 'announcement'::text,a.announcement_id::text,a.title,a.body,a.created_at,false
      from public.driver_announcements a join me on a.driver_id=me.id order by a.created_at desc limit 30)
    union all
    (select 'offer',o.id::text,'Ride offer',
      'Trip '||left(o.ride_id::text,8)||' · '||case when o.status='pending' and o.expires_at<=now() then 'expired' else o.status::text end,
      o.offered_at,o.status='pending' and o.expires_at>now()
      from public.ride_offers o join me on o.driver_id=me.id order by o.offered_at desc limit 25)
    union all
    (select 'ride',r.id::text,case when e.event_type='customer_cancelled' then 'Customer cancelled the ride'
        else 'Ride '||replace(coalesce(e.new_status::text,e.event_type::text),'_',' ') end,
      'Trip '||left(r.id::text,8),e.created_at,
      r.status in ('accepted','driver_arriving','arrived','in_progress') and e.new_status::text=r.status::text
      from public.rides r join me on r.driver_id=me.id join public.ride_events e on e.ride_id=r.id
      where e.event_type::text in ('customer_cancelled','driver_accepted','driver_cancelled','ride_status_changed','ride_completed')
      order by e.created_at desc limit 30)
    union all
    (select 'support',t.id::text,'Support · '||replace(t.status::text,'_',' '),t.subject::text,t.updated_at,true
      from public.ride_support_tickets t join me on t.submitted_by=me.id
      where t.app_role='driver' order by t.updated_at desc limit 15)
  ) select * from entries order by 5 desc limit 80;
$$;
revoke all on function public.driver_notification_history() from public,anon;
grant execute on function public.driver_notification_history() to authenticated;
