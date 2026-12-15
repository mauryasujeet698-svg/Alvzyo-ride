-- Minimal read-only projection. Only active admins can see cancelled, started trips.
create function public.admin_trip_stops() returns setof jsonb
language sql stable security definer set search_path='' as $$
 select jsonb_build_object('id',r.id,'cancellation_reason',r.cancellation_reason,
   'cancelled_at',r.cancelled_at,'actual_distance_m',r.actual_distance_m,
   'final_fare',r.final_fare,'currency',r.currency)
 from public.rides r
 where r.status='cancelled' and r.started_at is not null
   and exists (select 1 from public.user_roles u join public.profiles p on p.id=u.user_id
     where u.user_id=auth.uid() and u.role='admin' and p.account_status='active')
 order by r.cancelled_at desc limit 30;
$$;
revoke all on function public.admin_trip_stops from public,anon;
grant execute on function public.admin_trip_stops to authenticated;
