create index if not exists rides_customer_current_idx on public.rides(customer_id,created_at desc)
  where status in ('requested','searching','offered','accepted','driver_arriving','arrived','in_progress');

do $$
declare
  definition text;
  lookup text := '  select * into v_ride from public.rides
  where customer_id=p_customer_id and booking_idempotency_key=p_booking_idempotency_key;
  if found then return jsonb_build_object(''ride'',to_jsonb(v_ride),''created'',false); end if;';
begin
  definition:=pg_get_functiondef('public.create_ride_booking(uuid,text,bigint,double precision,double precision,double precision,double precision,text,text,integer,integer,numeric,jsonb,text,text)'::regprocedure);
  if position(lookup in definition)=0 then raise exception 'Booking lookup changed'; end if;
  definition:=replace(definition,lookup,
    '  perform pg_advisory_xact_lock(hashtextextended(p_customer_id::text,4217));
' || lookup || '

  select * into v_ride from public.rides
  where customer_id=p_customer_id
    and status in (''requested'',''searching'',''offered'',''accepted'',''driver_arriving'',''arrived'',''in_progress'')
  order by created_at desc limit 1;
  if found then return jsonb_build_object(''ride'',to_jsonb(v_ride),''created'',false); end if;');
  execute definition;
end $$;
