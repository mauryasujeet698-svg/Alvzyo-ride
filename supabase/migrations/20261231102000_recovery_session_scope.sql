-- The access token of another phone may outlive the request. Limit access
-- immediately, even where a definer function runs as the table owner.
do $migration$
declare rel regclass; f record;
begin
 foreach rel in array array[
  'public.driver_change_requests'::regclass,'public.driver_locations'::regclass,
  'public.driver_service_pincodes'::regclass,'public.driver_subscriptions'::regclass,
  'public.ledger_entries'::regclass,'public.payment_records'::regclass,
  'public.ride_chain_offers'::regclass,'public.ride_location_points'::regclass,
  'public.ride_offers'::regclass,'public.shared_auto_trip_bookings'::regclass,
  'public.shared_auto_trip_stops'::regclass,'public.shared_auto_trips'::regclass] loop
  execute format('create policy account_not_deleted on %s as restrictive for all to authenticated using ((select dispatch_private.session_not_deleted())) with check ((select dispatch_private.session_not_deleted()))',rel);
 end loop;
 for f in select pg_get_functiondef(oid) src from pg_proc
  where pronamespace='public'::regnamespace and prosecdef and prokind='f'
   and proname in ('get_customer_ride_tracking','get_driver_ride_navigation','my_driver_document_path',
    'my_driver_profile','driver_notification_history','reply_to_support_ticket','set_driver_contact',
    'customer_delivery_code','record_driver_interaction','request_driver_change','request_vehicle_change')
 loop
  if position('auth.uid()' in f.src)=0 then raise exception 'Unknown session check'; end if;
  execute replace(f.src,'auth.uid()','(case when dispatch_private.session_not_deleted() then auth.uid() end)');
 end loop;
end $migration$;
